// RimeAlgebra — 把 Rime speller algebra 的「策略 + 数据」搬进 Durn 内核。
//
// 规则清单逐条来自本机 rime-ice 的 rime_ice.schema.yaml / rime_ice.custom.yaml
// 中未被注释的 derive 规则（截至 2026-12-02）。abbrev 规则由 Durn 内核既有的
// 简拼索引（initialsOf）等价覆盖；erase/xlit 对小写 ASCII 输入无作用。
//
// 关键性质：
//   1. 不链接 librime，不 dlopen，不创建任何 Rime 实例；
//   2. 派生方向与 Rime 一致：从词典标准读音 → 用户可能键入的拼写；
//   3. 等价规则（ü/v、平翘舌、n/l、f/h）与纠错规则分开标记，计分不同层；
//   4. 规则是数据字符串，算法是受限正则求值器，以后加规则不必改引擎结构。

#include "RimeAlgebra.h"

#include <algorithm>
#include <cstddef>
#include <string>
#include <utility>
#include <vector>

namespace durn {
namespace rime_algebra {
namespace {

struct Atom;
using Sequence = std::vector<Atom>;

struct Atom {
    enum class Kind { Literal, Any, Class, Group };
    Kind kind = Kind::Literal;
    char literal = 0;
    std::string chars;
    bool negated = false;
    bool plus = false;     // 只用于 .+（Rime 规则里唯一的重复算子）
    int groupID = -1;      // 1-based，对应 $1/$2
    std::vector<Sequence> alternatives;
};

struct Pattern {
    bool anchorStart = false;
    bool anchorEnd = false;
    Sequence atoms;
    int groupCount = 0;
};

using Capture = std::pair<std::size_t, std::size_t>;

// ---------------------------------------------------------------- 规则解析

class Parser {
public:
    explicit Parser(const std::string &text) : text_(text) {}

    Pattern parse() {
        Pattern pattern;
        std::size_t cursor = 0;
        if (cursor < text_.size() && text_[cursor] == '^') {
            pattern.anchorStart = true;
            ++cursor;
        }
        pos_ = cursor;
        pattern.atoms = parseSequence(false);
        if (pos_ < text_.size() && text_[pos_] == '$') {
            pattern.anchorEnd = true;
            ++pos_;
        }
        pattern.groupCount = groupCount_;
        return pattern;
    }

private:
    // inGroup=true 时遇到 ')' 或 '|' 停止；否则遇到 '$' 或结尾停止。
    Sequence parseSequence(bool inGroup) {
        Sequence sequence;
        while (pos_ < text_.size()) {
            const char c = text_[pos_];
            if (inGroup && (c == ')' || c == '|')) break;
            if (!inGroup && c == '$') break;

            Atom atom;
            if (c == '(') {
                ++pos_;
                atom.kind = Atom::Kind::Group;
                atom.groupID = ++groupCount_;
                while (true) {
                    atom.alternatives.push_back(parseSequence(true));
                    if (pos_ < text_.size() && text_[pos_] == '|') {
                        ++pos_;
                        continue;
                    }
                    if (pos_ < text_.size() && text_[pos_] == ')') ++pos_;
                    break;
                }
            } else if (c == '[') {
                ++pos_;
                atom.kind = Atom::Kind::Class;
                if (pos_ < text_.size() && text_[pos_] == '^') {
                    atom.negated = true;
                    ++pos_;
                }
                while (pos_ < text_.size() && text_[pos_] != ']') {
                    atom.chars.push_back(text_[pos_++]);
                }
                if (pos_ < text_.size() && text_[pos_] == ']') ++pos_;
            } else if (c == '.') {
                atom.kind = Atom::Kind::Any;
                ++pos_;
            } else {
                atom.kind = Atom::Kind::Literal;
                atom.literal = c;
                ++pos_;
            }
            if (pos_ < text_.size() && text_[pos_] == '+') {
                atom.plus = true;
                ++pos_;
            }
            sequence.push_back(std::move(atom));
        }
        return sequence;
    }

    const std::string &text_;
    std::size_t pos_ = 0;
    int groupCount_ = 0;
};

// ---------------------------------------------------------------- 规则求值

bool matchSequence(const Sequence &atoms, std::size_t index, const std::string &value,
                   std::size_t position, std::vector<Capture> &captures,
                   std::size_t &endPosition) {
    if (index == atoms.size()) {
        endPosition = position;
        return true;
    }
    const Atom &atom = atoms[index];
    if (atom.plus) {
        // Rime algebra 里只有 .+；贪婪地从最长回退，保证 (.+)ong 命中 zong。
        if (atom.kind != Atom::Kind::Any) return false;
        const std::size_t maxRun = value.size() - std::min(position, value.size());
        for (std::size_t length = maxRun; length >= 1; --length) {
            std::size_t end = 0;
            if (matchSequence(atoms, index + 1, value, position + length, captures, end)) {
                endPosition = end;
                return true;
            }
        }
        return false;
    }

    switch (atom.kind) {
        case Atom::Kind::Literal:
            if (position < value.size() && value[position] == atom.literal) {
                return matchSequence(atoms, index + 1, value, position + 1,
                                     captures, endPosition);
            }
            return false;
        case Atom::Kind::Any:
            if (position < value.size()) {
                return matchSequence(atoms, index + 1, value, position + 1,
                                     captures, endPosition);
            }
            return false;
        case Atom::Kind::Class: {
            if (position >= value.size()) return false;
            const bool contained = atom.chars.find(value[position]) != std::string::npos;
            if (contained == atom.negated) return false;
            return matchSequence(atoms, index + 1, value, position + 1,
                                 captures, endPosition);
        }
        case Atom::Kind::Group: {
            for (const auto &alternative : atom.alternatives) {
                auto trial = captures;
                std::size_t groupEnd = 0;
                if (!matchSequence(alternative, 0, value, position, trial, groupEnd)) continue;
                if (atom.groupID > 0 && static_cast<std::size_t>(atom.groupID) <= trial.size()) {
                    trial[static_cast<std::size_t>(atom.groupID - 1)] = {position, groupEnd};
                }
                std::size_t finalEnd = 0;
                if (matchSequence(atoms, index + 1, value, groupEnd, trial, finalEnd)) {
                    captures = trial;
                    endPosition = finalEnd;
                    return true;
                }
            }
            return false;
        }
    }
    return false;
}

bool matchPattern(const Pattern &pattern, const std::string &value,
                  std::vector<Capture> &captures) {
    const std::size_t starts = pattern.anchorStart ? 1 : value.size() + 1;
    for (std::size_t start = 0; start < starts; ++start) {
        auto trial = captures;
        std::size_t end = 0;
        if (!matchSequence(pattern.atoms, 0, value, start, trial, end)) continue;
        if (pattern.anchorEnd && end != value.size()) continue;
        captures = trial;
        return true;
    }
    return false;
}

std::string expand(const std::string &replacement, const std::string &value,
                   const std::vector<Capture> &captures) {
    std::string result;
    result.reserve(replacement.size() + value.size());
    for (std::size_t i = 0; i < replacement.size(); ++i) {
        if (replacement[i] == '$' && i + 1 < replacement.size() &&
            replacement[i + 1] >= '1' && replacement[i + 1] <= '9') {
            const std::size_t group = static_cast<std::size_t>(replacement[i + 1] - '1');
            if (group < captures.size()) {
                const auto &span = captures[group];
                const std::size_t length = span.second > span.first ? span.second - span.first : 0;
                result.append(value, span.first, length);
            }
            ++i;
        } else {
            result.push_back(replacement[i]);
        }
    }
    return result;
}

// ---------------------------------------------------------------- 策略数据

struct Rule {
    const char *id;
    const char *pattern;
    const char *replacement;
    bool equivalent;
};

// equivalent=true：同音替代（Rime 的 ü/v 与模糊音组，用户实际输入法习惯）。
// equivalent=false：自动纠错（相邻/换位误触），只应在候选不足时兜底。
//
// 注：rime_ice.schema.yaml 里的模糊音 derive 全部被注释，实际启用的是
//     rime_ice.custom.yaml 的同名规则；这里按「本机生效配置」取并集。
static const Rule kRules[] = {
    // --- 同音替代（与 Rime 的 v/u 双向派生、声母模糊音一致） ---
    {"rime_umlaut_nl_ve_ue", "^([nl])ve$", "$1ue", true},
    {"rime_umlaut_jqxy_u_v", "^([jqxy])u", "$1v", true},
    {"rime_umlaut_nl_ue_ve", "^([nl])ue$", "$1ve", true},
    {"rime_umlaut_jqxy_v_u", "^([jqxy])v", "$1u", true},
    {"rime_retroflex_drop_h", "^([zcs])h", "$1", true},
    {"rime_retroflex_add_h", "^([zcs])([^h])", "$1h$2", true},
    {"rime_l_to_n", "^l", "n", true},
    {"rime_n_to_l", "^n", "l", true},
    {"rime_f_to_h", "^f", "h", true},
    {"rime_h_to_f", "^h", "f", true},

    // --- 自动纠错：zh/ch/sh 顺序误触 ---
    {"rime_swap_retroflex_long", "([zcs])h(a|e|i|u|ai|ei|an|en|ou|uo|ua|un|ui|uan|uai|uang|ang|eng|ong)$", "h$1$2", false},
    {"rime_swap_retroflex_short", "([zcs])h([aeiu])$", "$1$2h", false},

    // --- 自动纠错：韵母元音换位 / 鼻韵尾换位 ---
    {"rime_ai_to_ia", "^([wghk])ai$", "$1ia", false},
    {"rime_ia_to_ai", "([qjx])ia$", "$1ai", false},
    {"rime_ei_to_ie", "([wtfghkz])ei$", "$1ie", false},
    {"rime_ie_to_ei", "([jqx])ie$", "$1ei", false},
    {"rime_ao_to_oa", "([rtypsdghklzcbnm])ao$", "$1oa", false},
    {"rime_ou_to_uo", "([ypfm])ou$", "$1uo", false},
    {"rime_an_to_na", "([wrtypsdfghklzcbnm])an$", "$1na", false},
    {"rime_en_to_ne", "([wrpsdfghklzcbnm])en$", "$1ne", false},
    {"rime_in_to_ni", "([qypjlxbnm])in$", "$1ni", false},
    {"rime_un_to_nu", "([qrtysdghjklzxc])un$", "$1nu", false},
    {"rime_ian_to_ain", "([qtpdjlxbnm])ian$", "$1ain", false},
    {"rime_ang_to_nag", "([wrtypsdfghklzcbnm])ang$", "$1nag", false},
    {"rime_ang_to_agn", "([wrtypsdfghklzcbnm])ang$", "$1agn", false},
    {"rime_eng_to_neg", "([wrtpsdfghklzcbnm])eng$", "$1neg", false},
    {"rime_eng_to_egn", "([wrtpsdfghklzcbnm])eng$", "$1egn", false},
    {"rime_ing_to_nig", "([qtypdjlxbnm])ing$", "$1nig", false},
    {"rime_ing_to_ign", "([qtypdjlxbnm])ing$", "$1ign", false},
    {"rime_ong_to_nog", "([rtysdghklzcn])ong$", "$1nog", false},
    {"rime_ong_to_ogn", "([rtysdghklzcn])ong$", "$1ogn", false},
    {"rime_iao_to_ioa", "([qtpdjlxbnm])iao$", "$1ioa", false},
    {"rime_iao_to_oia", "([qtpdjlxbnm])iao$", "$1oia", false},
    {"rime_ui_to_iu", "([rtsghkzc])ui$", "$1iu", false},
    {"rime_iu_to_ui", "([qjlxnm])iu$", "$1ui", false},
    {"rime_iang_to_aing", "([qjlxn])iang$", "$1aing", false},
    {"rime_iang_to_inag", "([qjlxn])iang$", "$1inag", false},
    {"rime_ua_to_au", "([g|k|h|zh|sh])ua$", "$1au", false},
    {"rime_uai_to_aui", "([g|h|k|zh|ch|sh])uai$", "$1aui", false},
    {"rime_uai_to_uia", "([g|h|k|zh|ch|sh])uai$", "$1uia", false},
    {"rime_uan_to_aun", "([qrtysdghjklzxcn])uan$", "$1aun", false},
    {"rime_ue_to_eu", "([nlyjqx])ue$", "$1eu", false},
    {"rime_uang_to_aung", "([g|h|k|zh|ch|sh])uang$", "$1aung", false},
    {"rime_uang_to_uagn", "([g|h|k|zh|ch|sh])uang$", "$1uagn", false},
    {"rime_uang_to_unag", "([g|h|k|zh|ch|sh])uang$", "$1unag", false},
    {"rime_uang_to_augn", "([g|h|k|zh|ch|sh])uang$", "$1augn", false},
    {"rime_iong_to_inog", "([jqx])iong$", "$1inog", false},
    {"rime_iong_to_oing", "([jqx])iong$", "$1oing", false},
    {"rime_iong_to_iogn", "([jqx])iong$", "$1iogn", false},
    {"rime_iong_to_oign", "([jqx])iong$", "$1oign", false},
    {"rime_o_uong_to_o", "([rtsdghkzc])o(u|ng)$", "$1o", false},
    {"rime_ong_to_on", "(.+)ong$", "$1on", false},
    {"rime_eng_to_en", "([tl])eng$", "$1en", false},
    {"rime_vowel_ng_drop", "([qwrtypsdfghjklzxcbnm])([aeio])ng$", "$1ng", false},
};

struct CompiledRule {
    Pattern pattern;
    std::string replacement;
    bool equivalent = false;
};

const std::vector<CompiledRule> &compiledRules() {
    static const std::vector<CompiledRule> rules = [] {
        std::vector<CompiledRule> result;
        result.reserve(sizeof(kRules) / sizeof(kRules[0]));
        for (const auto &rule : kRules) {
            result.push_back({Parser(rule.pattern).parse(), rule.replacement, rule.equivalent});
        }
        return result;
    }();
    return rules;
}

constexpr std::size_t kMaxVariantsPerSyllable = 12;

}  // namespace

int ruleCount() { return static_cast<int>(sizeof(kRules) / sizeof(kRules[0])); }

std::vector<Variant> variants(const std::string &syllable) {
    std::vector<Variant> result;
    result.push_back({syllable, true});
    for (const auto &rule : compiledRules()) {
        const std::size_t existing = result.size();
        for (std::size_t i = 0; i < existing; ++i) {
            std::vector<Capture> captures(static_cast<std::size_t>(rule.pattern.groupCount));
            if (!matchPattern(rule.pattern, result[i].spelling, captures)) continue;
            const std::string derived = expand(rule.replacement, result[i].spelling, captures);
            if (derived.empty() || derived == result[i].spelling) continue;
            if (std::any_of(result.begin(), result.end(),
                            [&](const Variant &variant) { return variant.spelling == derived; })) {
                continue;
            }
            result.push_back({derived, result[i].equivalent && rule.equivalent});
            if (result.size() >= kMaxVariantsPerSyllable) return result;
        }
    }
    return result;
}

}  // namespace rime_algebra
}  // namespace durn
