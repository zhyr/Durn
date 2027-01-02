// DurnEngineC — 启椟 Durn 自有中文输入引擎（C++17 运行时核心）
//
// 参考 rime/librime 与 hallelujahIM 的公开设计思路（音节切分、词频排序、
// 自定义快捷码、自绘候选面板），但不链接、不复制其代码或词典数据。
// 引擎只读 Rust 编译器预生成的 DDB 二进制，运行期零文本解析、零网络、零外部进程。

#include "DurnEngineC.h"
#include "RimeAlgebra.h"

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <fcntl.h>
#include <fstream>
#include <future>
#include <locale>
#include <sstream>
#include <string>
#include <string_view>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace {

thread_local std::string g_lastError;

void setError(const std::string &message) { g_lastError = message; }

// ---------------------------------------------------------------- 音节表 / 切分

// 普通话标准音节（不含声调）。用于：判断输入是否为合法拼音、生成简拼首字母、
// 短语与句子组合时的合法切分点。与 Rust 编译器解耦：编译器只写词条，
// 缩写由本引擎在加载时用同一张表统一生成，避免两份表不一致。
const char *kSyllableText =
    "a ai an ang ao "
    "ba bai ban bang bao bei ben beng bi bian biao bie bin bing bo bu "
    "ca cai can cang cao ce cen ceng cha chai chan chang chao che chen cheng chi chong chou chu "
    "chuai chuan chuang chui chun chuo ci cong cou cu cuan cui cun cuo "
    "da dai dan dang dao de dei den deng di dia dian diao die ding diu dong dou du duan dui dun duo "
    "e ei en eng er "
    "fa fan fang fei fen feng fo fou fu "
    "ga gai gan gang gao ge gei gen geng gong gou gu gua guai guan guang gui gun guo "
    "ha hai han hang hao he hei hen heng hong hou hu hua huai huan huang hui hun huo "
    "ji jia jian jiang jiao jie jin jing jiong jiu ju juan jue jun "
    "ka kai kan kang kao ke kei ken keng kong kou ku kua kuai kuan kuang kui kun kuo "
    "la lai lan lang lao le lei leng li lia lian liang liao lie lin ling liu long lou lu luan lun luo lv lve "
    "ma mai man mang mao me mei men meng mi mian miao mie min ming miu mo mou mu "
    "na nai nan nang nao ne nei nen neng ni nian niang niao nie nin ning niu nong nou nu nuan nuo nv nve "
    "o ou "
    "pa pai pan pang pao pei pen peng pi pian piao pie pin ping po pou pu "
    "qi qia qian qiang qiao qie qin qing qiong qiu qu quan que qun "
    "ran rang rao re ren reng ri rong rou ru ruan rui run ruo "
    "sa sai san sang sao se sen seng sha shai shan shang shao she shei shen sheng shi shou shu "
    "shua shuai shuan shuang shui shun shuo si song sou su suan sui sun suo "
    "ta tai tan tang tao te teng ti tian tiao tie ting tong tou tu tuan tui tun tuo "
    "wa wai wan wang wei wen weng wo wu "
    "xi xia xian xiang xiao xie xin xing xiong xiu xu xuan xue xun "
    "ya yan yang yao ye yi yin ying yo yong you yu yuan yue yun "
    "za zai zan zang zao ze zei zen zeng zha zhai zhan zhang zhao zhe zhei zhen zheng zhi zhong zhou zhu "
    "zhua zhuai zhuan zhuang zhui zhun zhuo zi zong zou zu zuan zui zun zuo";

std::unordered_set<std::string> &syllables() {
    static std::unordered_set<std::string> table = [] {
        std::unordered_set<std::string> set;
        std::istringstream stream(kSyllableText);
        std::string item;
        while (stream >> item) set.insert(item);
        return set;
    }();
    return table;
}

/// 音节表的 string_view 版本：直接指向 kSyllableText 字面量，热路径判音节
/// 不再为每个前缀 / 每条读音构造 std::string。
const std::unordered_set<std::string_view> &syllableViews() {
    static const std::unordered_set<std::string_view> table = [] {
        std::unordered_set<std::string_view> set;
        const char *cursor = kSyllableText;
        while (*cursor != '\0') {
            while (*cursor == ' ') ++cursor;
            const char *start = cursor;
            while (*cursor != '\0' && *cursor != ' ') ++cursor;
            if (cursor > start) set.insert(std::string_view(start, cursor - start));
        }
        return set;
    }();
    return table;
}

// ---------------------------------------------------------------- 正字法等价
//
// 汉语拼音同一个音有多种合法/输入写法。DDB 只存 v 拼写（celve/lve/nv），
// 用户敲 celue/lue、jv/jve、liou/guei/luen、ve 时内核查不到标准词条。
// 这里按 Swift 侧 PinyinOrthography.phonemicKey 的同一口径做归一化，
// 建立独立的等价索引：不改合法音节表、不改 DDB、不依赖任何外部运行时。
//
// 严格只折叠「同一个音的不同写法」，绝不合并音韵差异：
//   - an/ang、zi/zhi、ong/iong 原样保留；
//   - n/l 后的 ue 才是 üe（lue≡lve），但 luen 是 uen 缩写（luen≡lun）。
// 快速判定：绝大多数读音不包含任何需要正字法归一化的片段。
// 只在可能触发下列规则时才走完整转换，避免对 97 万词条、每个位置都扫 30 条
// 零声母表（剖析显示这一步占冷启动约 40%）。
bool needsOrthographicNormalization(std::string_view value) {
    for (size_t i = 0; i < value.size(); ++i) {
        const char ch = value[i];
        // 非小写字母（大写、数字、空格、连字符等）交给完整路径过滤/降写。
        if (ch < 'a' || ch > 'z') return true;
        if (ch == 'y' || ch == 'w') return true;
        if ((ch == 'j' || ch == 'q' || ch == 'x') &&
            i + 1 < value.size() && value[i + 1] == 'u') {
            return true;
        }
        if ((ch == 'l' || ch == 'n') && i + 2 < value.size() &&
            value[i + 1] == 'u' && value[i + 2] == 'e' &&
            (i + 3 >= value.size() || value[i + 3] != 'n')) {
            return true;
        }
        if (ch == 'i' && i + 1 < value.size() && value[i + 1] == 'u') return true;
        if (ch == 'u' && i + 1 < value.size() &&
            (value[i + 1] == 'i' || value[i + 1] == 'n')) {
            return true;
        }
    }
    return false;
}

std::string orthographicKey(std::string_view value) {
    // 无触发片段时，归一化结果就是原读音本身（读音已是小写标准拼音）。
    if (!needsOrthographicNormalization(value)) return std::string(value);
    std::string input;
    input.reserve(value.size());
    for (char ch : value) {
        if (ch >= 'A' && ch <= 'Z') input.push_back(static_cast<char>(ch + 32));
        else if (ch >= 'a' && ch <= 'z') input.push_back(ch);
    }
    // 零声母还原表（最长优先）：y/w 补写拆回裸韵母，ü 内部统一记为 v。
    static const std::vector<std::pair<std::string, std::string>> kZeroInitial = {
        {"ueng", "ueng"}, {"iang", "iang"}, {"uang", "uang"}, {"iong", "iong"},
        {"ying", "ing"}, {"yang", "iang"}, {"wang", "uang"},
        {"iao", "iao"}, {"ian", "ian"}, {"uai", "uai"}, {"wan", "uan"},
        {"you", "iou"}, {"wei", "uei"}, {"wen", "uen"}, {"weng", "ueng"},
        {"yvan", "van"}, {"yve", "ve"}, {"yvn", "vn"},
        {"yuan", "van"}, {"yue", "ve"}, {"yun", "vn"},
        {"yao", "iao"}, {"yan", "ian"}, {"wai", "uai"},
        {"yin", "in"}, {"yi", "i"}, {"ya", "ia"}, {"ye", "ie"}, {"yu", "v"},
        {"wu", "u"}, {"wo", "uo"}, {"wa", "ua"}
    };
    std::string out;
    out.reserve(input.size() + 4);
    size_t i = 0;
    while (i < input.size()) {
        // 零声母表的所有 key 都以 u/i/y/w 开头；其余字符直接跳过 30 次比较。
        const char head = input[i];
        if (head == 'u' || head == 'i' || head == 'y' || head == 'w') {
            const std::string_view rest(input.data() + i, input.size() - i);
            bool matched = false;
            for (const auto &pair : kZeroInitial) {
                if (rest.substr(0, pair.first.size()) == pair.first) {
                    out += pair.second;
                    i += pair.first.size();
                    matched = true;
                    break;
                }
            }
            if (matched) continue;
        }
        const char ch = input[i];
        if (ch == 'j' || ch == 'q' || ch == 'x') {
            if (i + 3 < input.size() && input.compare(i + 1, 3, "uen") == 0) {
                out.push_back(ch); out += "vn"; i += 4; continue;
            }
            if (i + 1 < input.size() && input[i + 1] == 'u') {
                out.push_back(ch); out.push_back('v'); i += 2; continue;
            }
        }
        if ((ch == 'l' || ch == 'n') && i + 2 < input.size() &&
            input.compare(i + 1, 2, "ue") == 0 &&
            (i + 3 >= input.size() || input[i + 3] != 'n')) {
            out.push_back(ch); out += "ve"; i += 3; continue;
        }
        if (ch == 'i' && i + 1 < input.size() && input[i + 1] == 'u') {
            out += "iou"; i += 2; continue;
        }
        if (ch == 'u' && i + 1 < input.size() && input[i + 1] == 'i') {
            out += "uei"; i += 2; continue;
        }
        if (ch == 'u' && i + 1 < input.size() && input[i + 1] == 'n') {
            out += "uen"; i += 2; continue;
        }
        out.push_back(ch);
        ++i;
    }
    return out;
}

constexpr size_t kMaxSyllableLength = 6;  // zhuang / chuang
constexpr size_t kMaxSplitResults = 24;
// 前缀召回索引覆盖 1~5 字母前缀；完整音节（zhong/zhuang/shuang）额外覆盖到
// 6 字母。短前缀的字典序区间可达数万条，按词频预选 top-K 才能既快又不漏常用词。
constexpr size_t kPrefixIndexMaxLength = 5;
constexpr size_t kPrefixIndexTopK = 48;
// 召回 / 显示拆开：显示上限仍由调用方 limit 决定，召回上限保证低频正确词
// 有机会进入排序。精确同音词只保留前 128 条（原实现 16 条）。
constexpr size_t kExactRecallLimit = 128;
// 6 字母以上、且不是完整音节的前缀仍按字典序扫区间，但用有界 top-K 选择，
// 只为最终候选构造 Scored，避免对数万条命中重复打分。
constexpr size_t kPrefixScanBudget = 8192;
constexpr size_t kPrefixScanTopK = 48;
// 组合串长度上限：必须与 Swift `ContinuousInputParameters.sharedMaxInputLength`
// 以及 C ABI `DURN_MAX_READING` 保持同源。旧值 96 且散落在 Swift 侧的 16/64/96
// 三档，长串输入时音节切分、模糊音、typo 纠错会「半截生效」（K-025）。
constexpr size_t kMaxCompositionLength = 128;
constexpr size_t kShortPrefixReservedSlots = 2;  // 为高频多字词保留的候选席位

/// 当前输入是否走频率前缀索引：1~5 字母任意前缀，或 6 字母完整音节。
bool shouldUsePrefixIndex(std::string_view input) {
    if (input.empty()) return false;
    if (input.size() <= kPrefixIndexMaxLength) return true;
    if (input.size() > kMaxSyllableLength) return false;
    return syllableViews().count(input) != 0;
}

void splitDFS(const std::unordered_set<std::string> &table,
              const std::string &input,
              size_t position,
              std::vector<std::string> &current,
              std::vector<std::vector<std::string>> &results) {
    if (results.size() >= kMaxSplitResults) return;
    if (position == input.size()) {
        results.push_back(current);
        return;
    }
    const size_t upper = std::min(kMaxSyllableLength, input.size() - position);
    // 长音节优先：xian 先按 xian 切，再考虑 xi/an，符合用户直觉。
    for (size_t length = upper; length >= 1; --length) {
        std::string syllable = input.substr(position, length);
        if (table.count(syllable) == 0) continue;
        current.push_back(syllable);
        splitDFS(table, input, position + length, current, results);
        current.pop_back();
        if (results.size() >= kMaxSplitResults) return;
    }
}

std::vector<std::vector<std::string>> splitWithTable(
    const std::unordered_set<std::string> &table, const std::string &input) {
    std::vector<std::vector<std::string>> results;
    if (input.empty() || input.size() > kMaxCompositionLength) return results;
    std::vector<std::string> current;
    splitDFS(table, input, 0, current, results);
    return results;
}

std::vector<std::vector<std::string>> splitAll(const std::string &input) {
    return splitWithTable(syllables(), input);
}

// ---------------------------------------------------------------- 显式音节边界
// 用户敲 `xi'an` 时用隔音符明确划出音节边界。输入串在引擎内部仍按扁平串
// `xian` 召回（前缀索引、缩写、模糊音都不需要感知 '），但候选必须满足
// 「读音能切分成与用户划出的音节段逐段对齐」才能保留：
// 这样 xi+an 只召回「西安 / 西岸」这类双音节词，整音节的「先 / 县 / 现」
// 不会因为读音同样是 xian 而混进首屏；`xian`（不带 '）的行为完全不变。

/// 显式音节段超过候选汉字数时不可能成立（单字「先」不能冒充 xi+an），
/// 这里只约束段数与读音长度，不做额外的语音学猜测。
constexpr size_t kExplicitExactScanBudget = 4096;

struct ExplicitSyllables {
    std::string flat;
    std::vector<std::string> segments;
    bool active = false;
};

ExplicitSyllables parseExplicitSyllables(const std::string &input) {
    ExplicitSyllables result;
    result.flat = input;
    if (input.find('\'') == std::string::npos) return result;
    result.flat.clear();
    result.flat.reserve(input.size());
    std::string current;
    for (char ch : input) {
        if (ch == '\'') {
            if (!current.empty()) result.segments.push_back(current);
            current.clear();
            continue;
        }
        if (!((ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9'))) continue;
        result.flat.push_back(ch);
        current.push_back(ch);
    }
    if (!current.empty()) result.segments.push_back(current);
    // 退化情形（首尾 ' / 连续 '' / 段内出现数字缩写）退回普通扁平召回。
    if (result.segments.size() < 2 || result.flat.empty()) {
        result.segments.clear();
        return result;
    }
    for (const auto &segment : result.segments) {
        for (char ch : segment) {
            if (!(ch >= 'a' && ch <= 'z')) {
                result.segments.clear();
                return result;
            }
        }
    }
    result.active = true;
    return result;
}

size_t hanziCount(std::string_view word) {
    size_t count = 0;
    for (size_t i = 0; i < word.size();) {
        const unsigned char lead = static_cast<unsigned char>(word[i]);
        uint32_t code = 0;
        size_t length = 0;
        if (lead < 0x80) {
            code = lead;
            length = 1;
        } else if ((lead & 0xE0) == 0xC0) {
            code = lead & 0x1F;
            length = 2;
        } else if ((lead & 0xF0) == 0xE0) {
            code = lead & 0x0F;
            length = 3;
        } else if ((lead & 0xF8) == 0xF0) {
            code = lead & 0x07;
            length = 4;
        } else {
            ++i;
            continue;
        }
        if (i + length > word.size()) break;
        for (size_t k = 1; k < length; ++k) {
            code = (code << 6) | (static_cast<unsigned char>(word[i + k]) & 0x3F);
        }
        i += length;
        if ((code >= 0x4E00 && code <= 0x9FFF) || (code >= 0x3400 && code <= 0x4DBF)) {
            ++count;
        }
    }
    return count;
}

/// 读音能否按 `segments` 逐段对齐（只看一种音节切法）。
/// 最后一段允许是正在输入的半个音节（xi'anz 的 anz 还横跨 an+zhi），
/// 其余段必须是完整音节。
bool syllableSegmentsAligned(const std::vector<std::string> &syllables,
                             const std::vector<std::string> &segments) {
    if (syllables.size() < segments.size()) return false;
    size_t index = 0;
    for (size_t position = 0; position < segments.size(); ++position) {
        const std::string &segment = segments[position];
        const bool last = position + 1 == segments.size();
        if (!last) {
            std::string accumulated;
            size_t consumed = 0;
            while (index + consumed < syllables.size() && accumulated.size() < segment.size()) {
                accumulated += syllables[index + consumed];
                ++consumed;
            }
            if (accumulated != segment) return false;
            index += consumed;
            continue;
        }
        if (index >= syllables.size()) return false;
        // 最后一段：剩余音节按顺序拼接后，段本身必须是它的前缀（用户还在输入）。
        std::string remainder;
        for (size_t i = index; i < syllables.size(); ++i) remainder += syllables[i];
        if (remainder.size() < segment.size() ||
            remainder.compare(0, segment.size(), segment) != 0) {
            return false;
        }
        // 段本身是完整音节时，边界必须恰好落在音节边界上：
        // xi'an 的 an 不能匹配 xiang 里的 ang（香 / 西昂）。
        if (syllableViews().count(segment) != 0) {
            std::string boundary;
            for (size_t i = index; i < syllables.size() && boundary.size() < segment.size(); ++i) {
                boundary += syllables[i];
            }
            return boundary == segment;
        }
        return true;
    }
    return true;
}

bool explicitSegmentsMatch(std::string_view reading,
                           const std::vector<std::string> &segments,
                           size_t wordHanziCount) {
    if (segments.size() < 2 || segments.size() > wordHanziCount) return false;
    size_t required = 0;
    for (const auto &segment : segments) required += segment.size();
    if (reading.size() < required) return false;
    if (reading.compare(0, segments.front().size(), segments.front()) != 0) return false;
    const auto splits = splitWithTable(syllables(), std::string(reading));
    for (const auto &syllables : splits) {
        // 音节数与汉字数一一对应：县委（xian+wei，2 个音节）不能满足
        // xi'an 划出的「xi | an」边界，即使扁平串整体是 xianwei。
        if (syllables.size() != wordHanziCount) continue;
        if (syllableSegmentsAligned(syllables, segments)) return true;
    }
    return false;
}

// 正字法切分表：标准音节 + 每个音节的正字法变体（jue→jve、liu→liou、
// gui→guei、lun→luen、yue→ve……）。用户可能直接敲变体拼法（celue/lue/jve/
// liou），只靠标准音节表会把 celue 切成 ce/lu/e，与词条读音 celve 的音节数
// 对不上，合法等价会被误判为跨音节。扩展表让变体拼法按单个音节对齐。
const std::unordered_set<std::string> &orthographicSyllableTable() {
    static const std::unordered_set<std::string> table = [] {
        std::unordered_set<std::string> set = syllables();
        std::vector<std::string> variants;
        variants.reserve(set.size());
        for (const auto &syllable : set) {
            std::string key = orthographicKey(syllable);
            if (key != syllable) variants.push_back(std::move(key));
        }
        set.insert(variants.begin(), variants.end());
        return set;
    }();
    return table;
}

// 回滚开关：DURN_ENGINE_ORTHO_FLAT=1 退回旧的扁平音韵键行为（不校验音节边界），
// 仅用于线上排查等价召回异常，默认开启边界校验。
bool orthographicBoundaryEnabled() {
    static const bool enabled = getenv("DURN_ENGINE_ORTHO_FLAT") == nullptr;
    return enabled;
}

// 正字法等价必须在音节边界上对齐：输入与词条读音各自按扩展音节表切分，
// 只要存在一对切分满足「音节数相同且逐音节音韵键相等」即视为等价。
// 跨音节近似（zhangwei: zhang+wei vs zhangui: zhan+gui）会被拒绝；
// 任一侧无法切分时退回扁平 key 行为，避免误伤无法标准切分的合法写法。
bool orthographicSyllablesEquivalent(const std::vector<std::vector<std::string>> &inputSplits,
                                     std::string_view reading) {
    if (!orthographicBoundaryEnabled()) return true;
    if (inputSplits.empty()) return true;
    const auto readingSplits = splitWithTable(orthographicSyllableTable(), std::string(reading));
    if (readingSplits.empty()) return true;
    for (const auto &input : inputSplits) {
        for (const auto &candidate : readingSplits) {
            if (input.size() != candidate.size()) continue;
            bool same = true;
            for (size_t i = 0; i < input.size(); ++i) {
                if (orthographicKey(input[i]) != orthographicKey(candidate[i])) {
                    same = false;
                    break;
                }
            }
            if (same) return true;
        }
    }
    return false;
}

std::string initialsOf(const std::string &reading) {
    auto cuts = splitAll(reading);
    if (cuts.empty()) return "";
    std::string result;
    for (const auto &syllable : cuts.front()) result.push_back(syllable.front());
    return result;
}

std::string normalizeLower(const char *raw) {
    std::string result;
    if (raw == nullptr) return result;
    for (const char *p = raw; *p != '\0'; ++p) {
        unsigned char ch = static_cast<unsigned char>(*p);
        if (ch >= 'A' && ch <= 'Z') result.push_back(static_cast<char>(ch + 32));
        else if ((ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9')) result.push_back(static_cast<char>(ch));
    }
    return result;
}

/// 查询串归一化：与 normalizeLower 的唯一区别是保留隔音符 `'`。
/// 只用于查询入口——用户词条 / 学习接口的读音不能被带上分隔符。
std::string normalizeQueryInput(const char *raw) {
    std::string result;
    if (raw == nullptr) return result;
    for (const char *p = raw; *p != '\0'; ++p) {
        unsigned char ch = static_cast<unsigned char>(*p);
        if (ch >= 'A' && ch <= 'Z') result.push_back(static_cast<char>(ch + 32));
        else if ((ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '\'') {
            result.push_back(static_cast<char>(ch));
        }
    }
    return result;
}

// 平翘舌 + 前后鼻音归一化，提供轻量的模糊音召回（不引入编辑距离，避免误召回）。
std::string fuzzyKey(std::string_view value) {
    std::string out;
    for (size_t i = 0; i < value.size(); ++i) {
        char ch = value[i];
        if ((ch == 'z' || ch == 'c' || ch == 's') && i + 1 < value.size() && value[i + 1] == 'h') {
            out.push_back(ch);
            ++i;
        } else {
            out.push_back(ch);
        }
    }
    if (!out.empty() && out.back() == 'g') out.pop_back();
    return out;
}

// fuzzyKey 只做两件事：zh/ch/sh → z/c/s、删末尾 g。绝大多数读音不含这些片段，
// 可以直接复用原串（string_view）当 key，避免为 35 万条各复制一份字符串。
bool needsFuzzyNormalization(std::string_view value) {
    if (value.empty()) return false;
    if (value.back() == 'g') return true;
    for (size_t i = 0; i + 1 < value.size(); ++i) {
        const char ch = value[i];
        if ((ch == 'z' || ch == 'c' || ch == 's') && value[i + 1] == 'h') return true;
    }
    return false;
}

// 排序索引统一比较器：先按 key 字典序，同 key 保持词条下标升序（与旧
// unordered_map 的插入顺序一致，查询语义不变）。
bool keyPairLess(const std::pair<std::string_view, uint32_t> &a,
                 const std::pair<std::string_view, uint32_t> &b) {
    if (a.first != b.first) return a.first < b.first;
    return a.second < b.second;
}

void copyBounded(char *destination, size_t capacity, std::string_view source) {
    if (capacity == 0) return;
    const size_t length = std::min(capacity - 1, source.size());
    if (length > 0) std::memcpy(destination, source.data(), length);
    destination[length] = '\0';
}

// ---------------------------------------------------------------- 词典结构

struct EntryView {
    std::string_view word;
    std::string_view reading;
    std::string_view abbrev;
    uint32_t frequency = 0;
    uint8_t type = DURN_TYPE_TEXT;
    uint8_t tier = 0;  // DDB flags 低两位：0=Durn 自有，1=核心，2=扩展，3=超大词库
    bool exactOnly = false;  // flags 高位：歇后语 / 名言只允许整串全拼精确召回
    bool lowConfidence = false;  // flags 0x40：无真实词频，只保留召回不下放权重
    uint8_t script = DURN_SCRIPT_NEUTRAL;  // flags bit4-5：0=中性 1=简 2=繁 3=混排
    bool userSupplied = false;
};

struct Scored {
    std::string word;
    std::string reading;
    std::string abbrev;
    double score = 0.0;
    /// 不含个人学习加成的静态分（词频 + tier + 简繁）。静态词频主导校验
    /// 只允许撤销学习加成，不能让候选跌到静态基线之下——先加再减会因
    /// scoreFor 的 [0,1] 截断而多扣一截（事实/实施 被学习记录压到 24 位的根因）。
    double staticScore = 0.0;
    /// 本次打分中加入的个人学习加成。静态词频主导校验需要把它单独扣除，
    /// 否则无法区分「分数差来自词频」还是「来自学习」。
    double personalBonus = 0.0;
    uint32_t frequency = 0;
    int type = DURN_TYPE_TEXT;
    int strategy = DURN_STRATEGY_EXACT;
    bool lowConfidence = false;
    /// 组合句里用到了运行期注入的个人词条：整串组合按个人术语切分。
    bool personalWord = false;
    /// 候选本身来自运行期注入的用户词条（个人词典 / 显式快捷码）。
    bool userSupplied = false;
    uint8_t script = DURN_SCRIPT_NEUTRAL;
};

uint32_t readU32(const uint8_t *p) {
    return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) | (static_cast<uint32_t>(p[3]) << 24);
}

uint16_t readU16(const uint8_t *p) {
    return static_cast<uint16_t>(static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8));
}

constexpr size_t kHeaderSize = 24;
constexpr size_t kEntrySize = 32;

}  // namespace

// 个人词频：weight 是「衰减到 lastUpdated 时刻」的使用强度，每次上屏 +1。
// 查询/学习时按半衰期折算到当前时刻，久不使用的词自然回落，不产生永久偏置。
struct UserFrequencyRecord {
    double weight = 0.0;
    double lastUpdated = 0.0;
};

struct durn_engine {
    int fd = -1;
    void *mapping = nullptr;
    size_t mappingSize = 0;
    const uint8_t *base = nullptr;
    const char *pool = nullptr;
    uint32_t poolSize = 0;
    std::string dictPath;

    std::vector<EntryView> entries;
    // deque 保证插入不会让已有元素地址失效，EntryView 的 string_view 可长期指向它。
    // 两者必须分开：清理用户词条时只能释放 ownedUser，否则静态词典自动生成的
    // 简拼缩写会悬空（rebuildIndexes 会读到已释放内存）。
    std::deque<std::string> staticOwned;  // 加载期自动生成的简拼
    std::deque<std::string> ownedUser;    // 运行期注入的个人词条
    // 简拼索引必须是「按 key 排序的连续数组」：早期用 unordered_map + 全表遍历，
    // 957k 条词库下每次按键要扫近百万个 key（几十 ms）。现在二分到前缀区间，
    // 复杂度 O(logN + K)，且只存 string_view，不复制 90 万个字符串。
    std::vector<std::pair<std::string_view, uint32_t>> abbrevKeys;
    // 模糊音 / 正字法等价索引：与简拼索引同样用「按 key 排序的连续数组」。
    // 早期用 unordered_map<string, vector>：35 万 / 25 万个 key 各分配一个
    // vector，真机冷启动建索引约 400~520ms；排序数组 + 二分只需几十毫秒。
    // key 与 reading 相同时直接指向 mmap / 用户词条存储，只有归一化后的
    // 新串才复制到 own 容器（deque 保证 string_view 长期有效）。
    std::vector<std::pair<std::string_view, uint32_t>> fuzzyIndex;
    std::deque<std::string> fuzzyOwned;
    std::vector<std::pair<std::string_view, uint32_t>> orthographicIndex;
    std::deque<std::string> orthographicOwned;
    // Rime algebra 兼容索引：key 是「从标准读音派生出的用户拼写」，
    // 与 Rime derive 方向一致。等价拼写（ü/v、zh/z、l/n、f/h）与
    // 自动纠错拼写（dna→dan、wia→wai）分开，分别落在 EXACT / FUZZY 分数带。
    std::unordered_map<std::string, std::vector<uint32_t>> algebraEquivalentIndex;
    std::unordered_map<std::string, std::vector<uint32_t>> algebraTypoIndex;
    // 短前缀 / 完整音节的「全库高频 top-K」补全索引。按 reading 字典序做
    // 前缀范围扫描时，ni 的预算会全耗在 nia* 组里，zhong 会耗在 zhongguo*
    // 组里，漏掉 nihao→你好、zhongwen→中文。加载期预选高频词消除该偏差。
    // key 是 reading 的 string_view，指向 mmap 字符串池；不为每个前缀复制字符串。
    std::unordered_map<std::string_view, std::vector<uint32_t>> shortPrefixIndex;
    std::unordered_map<std::string, UserFrequencyRecord> userFrequency;
    // 单次查询共享同一个时间基准，避免每个候选都取一次系统时钟。
    double userFrequencyClock = 0.0;
    // 全局词频学习的缩放系数。条件化选词策略（input|word）是主要排序修正，
    // C++ 的全局 learn 只作为弱先验，默认 0.382；设为 0 等于关闭。
    double learnScale = 0.382;
    // 运行期输出脚本（0=简体，2=繁体）。只用于词条简繁降权，不改变召回。
    int scriptMode = DURN_SCRIPT_SIMPLIFIED;
    std::string status;
    bool sorted = false;
    bool needsSort = false;  // DDB 自带有序，只有注入个人词条后才需要重排
    // 已按 (reading, freq desc) 排好序的前缀长度：静态词典天然有序，注入的
    // 用户词条总是追加在末尾，重排时只需排序 [sortedPrefix, end) 再与静态
    // 前缀 inplace_merge，避免对 59 万条做全量排序。
    size_t sortedPrefix = 0;
    // 从 APK 内部 asset 直接 mmap 时，映射起点可能早于 DDB 数据起点（页对齐），
    // base 需要加上这段偏移；munmap 仍用 mapping + mappingLength。
    size_t mappingBaseOffset = 0;
    size_t mappingLength = 0;

    ~durn_engine() {
        if (mapping != nullptr && mapping != MAP_FAILED) munmap(mapping, mappingLength);
        if (fd >= 0) close(fd);
    }
};

namespace {

// 解析已映射的词典数据：base 指向 DDB magic，mappingSize 是数据区长度。
bool parseDictionary(durn_engine *engine) {
    if (std::memcmp(engine->base, DURN_DB_MAGIC, 8) != 0) {
        setError("bad DDB magic");
        return false;
    }
    const uint32_t version = readU32(engine->base + 8);
    const uint32_t count = readU32(engine->base + 12);
    engine->poolSize = readU32(engine->base + 16);
    if (version != DURN_DB_VERSION) {
        setError("unsupported DDB version");
        return false;
    }
    const size_t expected = kHeaderSize + static_cast<size_t>(count) * kEntrySize + engine->poolSize;
    if (expected > engine->mappingSize) {
        setError("truncated DDB payload");
        return false;
    }
    engine->pool = reinterpret_cast<const char *>(engine->base + kHeaderSize +
                                                  static_cast<size_t>(count) * kEntrySize);
    engine->entries.reserve(count);
    for (uint32_t i = 0; i < count; ++i) {
        const uint8_t *p = engine->base + kHeaderSize + static_cast<size_t>(i) * kEntrySize;
        EntryView view;
        const uint32_t wordOff = readU32(p);
        const uint16_t wordLen = readU16(p + 4);
        const uint32_t readingOff = readU32(p + 8);
        const uint16_t readingLen = readU16(p + 12);
        const uint32_t abbrevOff = readU32(p + 16);
        const uint16_t abbrevLen = readU16(p + 20);
        view.frequency = readU32(p + 24);
        view.type = p[28];
        view.exactOnly = (p[29] & 0x80) != 0;
        view.lowConfidence = (p[29] & 0x40) != 0;
        view.script = static_cast<uint8_t>((p[29] >> 4) & 0x03);
        view.tier = p[29] & 0x03;  // 低两位是语料层级，高位是召回约束
        if (wordOff + wordLen > engine->poolSize ||
            readingOff + readingLen > engine->poolSize ||
            abbrevOff + abbrevLen > engine->poolSize) {
            setError("DDB string pool offset out of range");
            return false;
        }
        view.word = std::string_view(engine->pool + wordOff, wordLen);
        view.reading = std::string_view(engine->pool + readingOff, readingLen);
        view.abbrev = std::string_view(engine->pool + abbrevOff, abbrevLen);
        engine->entries.push_back(view);
    }
    // DDB 契约：条目按 (reading, freq desc) 有序，整个静态区都是有序前缀。
    engine->sortedPrefix = engine->entries.size();
    return true;
}

bool loadDictionary(durn_engine *engine, const char *path) {
    engine->fd = open(path, O_RDONLY);
    if (engine->fd < 0) {
        setError(std::string("cannot open dictionary: ") + path);
        return false;
    }
    struct stat info {};
    if (fstat(engine->fd, &info) != 0 || info.st_size < static_cast<off_t>(kHeaderSize)) {
        setError("dictionary is too small or stat failed");
        return false;
    }
    engine->mappingSize = static_cast<size_t>(info.st_size);
    engine->mappingLength = engine->mappingSize;
    engine->mapping = mmap(nullptr, engine->mappingSize, PROT_READ, MAP_PRIVATE, engine->fd, 0);
    if (engine->mapping == MAP_FAILED) {
        setError("mmap failed");
        return false;
    }
    engine->mappingBaseOffset = 0;
    engine->base = static_cast<const uint8_t *>(engine->mapping);
    return parseDictionary(engine);
}

// 直接映射已打开 fd 的 [offset, offset+length) 区段（Android AssetManager.openFd）。
// fd 仍归调用方所有：mmap 建立后与 fd 生命周期无关，引擎不 close 它。
bool loadDictionaryFd(durn_engine *engine, int fd, int64_t offset, int64_t length) {
    if (fd < 0 || offset < 0 || length < static_cast<int64_t>(kHeaderSize)) {
        setError("invalid dictionary fd range");
        return false;
    }
    const int64_t pageSize = sysconf(_SC_PAGESIZE);
    if (pageSize <= 0) {
        setError("cannot determine page size");
        return false;
    }
    // mmap 要求文件偏移页对齐：从对齐点映射，base 再加回段内偏移。
    const int64_t aligned = offset - offset % pageSize;
    const size_t delta = static_cast<size_t>(offset - aligned);
    const size_t mapLength = delta + static_cast<size_t>(length);
    void *mapped = mmap(nullptr, mapLength, PROT_READ, MAP_PRIVATE, fd, static_cast<off_t>(aligned));
    if (mapped == MAP_FAILED) {
        setError("mmap(fd) failed");
        return false;
    }
    engine->mapping = mapped;
    engine->mappingLength = mapLength;
    engine->mappingSize = static_cast<size_t>(length);
    engine->mappingBaseOffset = delta;
    engine->base = static_cast<const uint8_t *>(mapped) + delta;
    return parseDictionary(engine);
}

void rebuildIndexes(durn_engine *engine) {
    // DDB 契约：Rust 编译器已按 (reading, freq desc) 排好序，启动时不再对
    // 957k 条做 stable_sort（省下 1~2 秒冷启动）。只有注入个人词条后才重排。
    if (engine->needsSort) {
        // 用户词条总是 push_back 在末尾：静态区仍有序，只需排序用户区后
        // 与静态区做一次 inplace_merge，避免对 95 万条做全量 stable_sort。
        const auto readingLess = [](const EntryView &a, const EntryView &b) {
            if (a.reading != b.reading) return a.reading < b.reading;
            return a.frequency > b.frequency;
        };
        const size_t prefix = std::min(engine->sortedPrefix, engine->entries.size());
        auto firstUser = engine->entries.begin() + static_cast<std::ptrdiff_t>(prefix);
        if (firstUser != engine->entries.end()) {
            std::stable_sort(firstUser, engine->entries.end(), readingLess);
            std::inplace_merge(engine->entries.begin(), firstUser,
                               engine->entries.end(), readingLess);
        }
        engine->sortedPrefix = engine->entries.size();
        engine->needsSort = false;
    }
    // 五类索引互不依赖，且都只读 entries。冷启动时各用一个线程构建，
    // 总耗时从「五段求和」降到「最慢的一段」；全部 get() 完成后才返回，
    // 查询侧永远看不到半成品，不需要锁或降级路径。
    auto buildAbbrevKeys = [engine]() {
        std::vector<std::pair<std::string_view, uint32_t>> keys;
        keys.reserve(engine->entries.size());
        for (uint32_t i = 0; i < engine->entries.size(); ++i) {
            const auto &entry = engine->entries[i];
            // 只存 string_view，指向 mmap 字符串池或 staticOwned/ownedUser，不复制。
            if (!entry.abbrev.empty()) keys.emplace_back(entry.abbrev, i);
        }
        std::sort(keys.begin(), keys.end(), keyPairLess);
        return keys;
    };

    auto buildFuzzyIndex = [engine]() {
        using KeyPair = std::pair<std::string_view, uint32_t>;
        std::vector<KeyPair> keys;
        std::deque<std::string> owned;
        // 模糊音只覆盖核心高频语料：给 95 万条全建索引会吃掉上百 MB 与
        // 数百毫秒启动时间，而模糊音只在候选不足时兜底，长尾词条无召回价值。
        for (uint32_t i = 0; i < engine->entries.size(); ++i) {
            const auto &entry = engine->entries[i];
            if (entry.tier > 1 || entry.frequency < 300000 || entry.reading.empty()) continue;
            if (!needsFuzzyNormalization(entry.reading)) {
                keys.emplace_back(entry.reading, i);
                continue;
            }
            std::string key = fuzzyKey(entry.reading);
            if (key.empty()) continue;
            owned.push_back(std::move(key));
            keys.emplace_back(std::string_view(owned.back()), i);
        }
        std::sort(keys.begin(), keys.end(), keyPairLess);
        return std::make_pair(std::move(keys), std::move(owned));
    };

    const bool fullOrthographicIndex = getenv("DURN_ENGINE_FULL_ORTHO") != nullptr;
    auto buildOrthographicIndex = [engine, fullOrthographicIndex]() {
        using KeyPair = std::pair<std::string_view, uint32_t>;
        std::vector<KeyPair> keys;
        std::deque<std::string> owned;
        // 正字法等价只召回核心高频词条：覆盖 celue/lue/jv/liou/ve 等
        // 常见拼写的等价词，长尾词条进候选也没有价值。
        const auto alternateTarget = [](std::string_view reading) {
            return reading.find('v') != std::string_view::npos ||
                   reading.find("iou") != std::string_view::npos ||
                   reading.find("uei") != std::string_view::npos ||
                   reading.find("uen") != std::string_view::npos;
        };
        for (uint32_t i = 0; i < engine->entries.size(); ++i) {
            const auto &entry = engine->entries[i];
            if (entry.tier > 1 || entry.frequency < 100000 || entry.reading.empty()) continue;
            // 无需归一化的读音，key 就是 reading 本身，直接引用 mmap，零复制。
            if (!needsOrthographicNormalization(entry.reading)) {
                if (!fullOrthographicIndex && !alternateTarget(entry.reading)) continue;
                keys.emplace_back(entry.reading, i);
                continue;
            }
            std::string key = orthographicKey(entry.reading);
            if (key.empty()) continue;
            // key != reading：词条自身的标准拼写需要归一化（ju→jv、liu→liou、
            // ying→ing 等），必须进索引。
            // key == reading：只有 celve/lve 这类含 v 的写法，或 liou/uei/uen
            // 这类长拼写，才可能被另一种输入（celue/lue/liou）归一化命中；
            // nihao/zhongguo 这类无歧义读音不需要索引，跳过可省大量构建时间。
            // DURN_ENGINE_FULL_ORTHO=1 可退回全量索引，作为召回问题的回滚开关。
            if (key == entry.reading) {
                if (!fullOrthographicIndex && !alternateTarget(entry.reading)) continue;
                keys.emplace_back(entry.reading, i);
                continue;
            }
            owned.push_back(std::move(key));
            keys.emplace_back(std::string_view(owned.back()), i);
        }
        std::sort(keys.begin(), keys.end(), keyPairLess);
        return std::make_pair(std::move(keys), std::move(owned));
    };

    auto buildAlgebraIndexes = [engine]() {
        std::unordered_map<std::string, std::vector<uint32_t>> equivalent;
        std::unordered_map<std::string, std::vector<uint32_t>> typo;
        // Rime algebra 派生结果按 reading 缓存：同一个读音在 95 万条语料里会重复很多次，
        // 音节级 variants() 又按音节缓存逻辑相同，重复调用会拖慢冷启动。
        std::unordered_map<std::string, std::vector<std::vector<durn::rime_algebra::Variant>>>
            readingVariants;
        for (uint32_t i = 0; i < engine->entries.size(); ++i) {
            const auto &entry = engine->entries[i];
            // Rime algebra：按音节应用规则链，再把每个音节的派生拼写做有限组合。
            // 只对「单音节词条 + Durn 自建词条」建索引：95 万条语料里多音节读音
            // 几乎各不相同，全量派生会产生 390 万个索引 key、冷启动 55 秒（实测）。
            // 单音节只有约 3.3 万条、派生 key 仅数千个；误拼本身也发生在音节内，
            // 多音节输入仍可经内核既有的 DP 组合通道逐音节召回。
            // 用音节集合直接判定，不能在这里调 splitAll：它会为几十万个短词条
            // 做 DFS 与字符串分配，实测冷启动凭空多 100ms。
            const bool algebraWorthy =
                entry.tier == 0 ||
                (entry.tier <= 1 && entry.reading.size() <= kMaxSyllableLength &&
                 syllableViews().count(entry.reading) != 0);
            if (!algebraWorthy || entry.tier > 1 || entry.frequency < 100000) continue;
            const std::string reading(entry.reading);
            auto cached = readingVariants.find(reading);
            if (cached == readingVariants.end()) {
                std::vector<std::vector<durn::rime_algebra::Variant>> perSyllable;
                const auto cuts = splitAll(reading);
                if (!cuts.empty()) {
                    for (const auto &syllable : cuts.front()) {
                        perSyllable.push_back(durn::rime_algebra::variants(syllable));
                    }
                }
                cached = readingVariants.emplace(reading, std::move(perSyllable)).first;
            }
            if (cached->second.empty()) continue;
            constexpr std::size_t kMaxCombos = 12;
            std::vector<std::pair<std::string, bool>> combos = {{"", true}};
            for (const auto &syllableVariants : cached->second) {
                std::vector<std::pair<std::string, bool>> next;
                for (const auto &combo : combos) {
                    for (const auto &variant : syllableVariants) {
                        if (next.size() >= kMaxCombos) break;
                        next.push_back({combo.first + variant.spelling,
                                        combo.second && variant.equivalent});
                    }
                    if (next.size() >= kMaxCombos) break;
                }
                combos = std::move(next);
                if (combos.empty()) break;
            }
            for (const auto &combo : combos) {
                if (combo.first.empty() || combo.first == reading) continue;
                auto &target = combo.second ? equivalent : typo;
                target[combo.first].push_back(i);
            }
        }
        return std::make_pair(std::move(equivalent), std::move(typo));
    };

    auto buildShortPrefixIndex = [engine]() {
        std::unordered_map<std::string_view, std::vector<uint32_t>> index;
        index.reserve(1 << 17);
        // 按词频预选每个前缀的 top-K：覆盖任意 1~5 字母前缀，以及 zhong/zhuang
        // 这类完整音节（最长 6 字母）。包含全部 tier 而不是只含 tier<=1：
        // 词频排序会让高频词自然占满 bucket，只有该前缀缺少高频词时才轮到
        // 扩展层低频词——这正是「低频但正确」需要的召回，同时不增加显示层噪声。
        // bucket 始终按 frequency 降序，避免字典序扫描时 zhongguo* 的长区间
        // 耗尽预算，导致 zhongwen→中文 这类常用词不可见。
        for (uint32_t i = 0; i < engine->entries.size(); ++i) {
            const auto &entry = engine->entries[i];
            if (entry.exactOnly || entry.reading.empty()) continue;
            const size_t maxLength = std::min(kMaxSyllableLength, entry.reading.size());
            for (size_t length = 1; length <= maxLength; ++length) {
                const std::string_view key = entry.reading.substr(0, length);
                if (length > kPrefixIndexMaxLength && !syllableViews().count(key)) continue;
                auto &bucket = index[key];
                const uint32_t frequency = entry.frequency;
                if (bucket.size() < kPrefixIndexTopK) {
                    bucket.push_back(i);
                } else if (frequency <= engine->entries[bucket.back()].frequency) {
                    continue;
                } else {
                    bucket.back() = i;
                }
                size_t position = bucket.size() - 1;
                while (position > 0 &&
                       engine->entries[bucket[position - 1]].frequency <
                           engine->entries[bucket[position]].frequency) {
                    std::swap(bucket[position - 1], bucket[position]);
                    --position;
                }
            }
        }
        return index;
    };

    // 诊断开关：DURN_ENGINE_PROFILE=1 时把每类索引的构建耗时打到 stderr，
    // 便于确认并行后的真正短板；默认关闭，不影响生产。
    const bool profileIndexes = getenv("DURN_ENGINE_PROFILE") != nullptr;
    auto timedBuild = [profileIndexes](const char *name, auto build) {
        const auto started = std::chrono::steady_clock::now();
        auto result = build();
        if (profileIndexes) {
            const auto elapsed = std::chrono::duration<double, std::milli>(
                std::chrono::steady_clock::now() - started).count();
            std::fprintf(stderr, "[engine-index] %s %.1fms\n", name, elapsed);
        }
        return result;
    };
    // DURN_ENGINE_SEQUENTIAL_INDEX=1 退回单线程构建，作为并行路径的运行时回滚开关。
    if (getenv("DURN_ENGINE_SEQUENTIAL_INDEX") != nullptr) {
        engine->abbrevKeys = timedBuild("abbrev", buildAbbrevKeys);
        auto fuzzy = timedBuild("fuzzy", buildFuzzyIndex);
        engine->fuzzyIndex = std::move(fuzzy.first);
        engine->fuzzyOwned = std::move(fuzzy.second);
        auto ortho = timedBuild("ortho", buildOrthographicIndex);
        engine->orthographicIndex = std::move(ortho.first);
        engine->orthographicOwned = std::move(ortho.second);
        auto algebra = timedBuild("algebra", buildAlgebraIndexes);
        engine->algebraEquivalentIndex = std::move(algebra.first);
        engine->algebraTypoIndex = std::move(algebra.second);
        engine->shortPrefixIndex = timedBuild("shortPrefix", buildShortPrefixIndex);
    } else {
        auto abbrevFuture = std::async(std::launch::async, [&] {
            return timedBuild("abbrev", buildAbbrevKeys);
        });
        auto fuzzyFuture = std::async(std::launch::async, [&] {
            return timedBuild("fuzzy", buildFuzzyIndex);
        });
        auto orthoFuture = std::async(std::launch::async, [&] {
            return timedBuild("ortho", buildOrthographicIndex);
        });
        auto algebraFuture = std::async(std::launch::async, [&] {
            return timedBuild("algebra", buildAlgebraIndexes);
        });
        auto prefixFuture = std::async(std::launch::async, [&] {
            return timedBuild("shortPrefix", buildShortPrefixIndex);
        });

        engine->abbrevKeys = abbrevFuture.get();
        auto fuzzy = fuzzyFuture.get();
        engine->fuzzyIndex = std::move(fuzzy.first);
        engine->fuzzyOwned = std::move(fuzzy.second);
        auto ortho = orthoFuture.get();
        engine->orthographicIndex = std::move(ortho.first);
        engine->orthographicOwned = std::move(ortho.second);
        auto algebra = algebraFuture.get();
        engine->algebraEquivalentIndex = std::move(algebra.first);
        engine->algebraTypoIndex = std::move(algebra.second);
        engine->shortPrefixIndex = prefixFuture.get();
    }
    engine->sorted = true;
}

std::string_view ownString(std::deque<std::string> &store, std::string value) {
    store.push_back(std::move(value));
    const std::string &stored = store.back();
    return std::string_view(stored.data(), stored.size());
}

void ensureAbbreviations(durn_engine *engine) {
    // 编译器未显式给出缩写时，用音节首字母生成简拼（rgzn ← rengongzhineng）。
    // Rust 编译器已从 Rime 的空格分隔拼音直接生成了 93 万条简拼，这里只补
    // Durn 自有 / 个人词条；对大词库里的英文与自动注音词条跳过音节切分。
    for (auto &entry : engine->entries) {
        if (entry.userSupplied || !entry.abbrev.empty() || entry.reading.empty()) continue;
        if (entry.tier > 1) continue;
        std::string initials = initialsOf(std::string(entry.reading));
        if (initials.empty() || initials == entry.reading) continue;
        entry.abbrev = ownString(engine->staticOwned, std::move(initials));
    }
}

void refreshStatus(durn_engine *engine, double loadMicros) {
    std::ostringstream stream;
    stream << "DurnNative/1.0 · C++17 · entries=" << engine->entries.size()
           << " · abbrev=" << engine->abbrevKeys.size()
           << " · fuzzy=" << engine->fuzzyIndex.size()
           << " · dict=" << (engine->dictPath.empty() ? "memory" : engine->dictPath)
           << " · mmap=yes · load=" << static_cast<uint64_t>(loadMicros) << "us";
    engine->status = stream.str();
}

double scoreFor(int strategy,
                size_t inputLength,
                size_t readingLength,
                                  uint32_t frequency,
                                  uint8_t tier,
                                  double userCount,
                                  int segments,
                                  std::string_view word = {},
                                  int scriptMode = DURN_SCRIPT_NEUTRAL,
                                  uint8_t entryScript = DURN_SCRIPT_NEUTRAL,
                                  bool userEntry = false) {
    // 分层评分：各策略占据不重叠的分数带，避免全部被 clamp 到 1.0 后
    // Candidate.match.score 失去置信度语义（Swift 侧 RankingEngine 还会用它排序）。
    double base = 0.0;
    switch (strategy) {
        case DURN_STRATEGY_EXACT:
            base = 0.90;
            break;
        case DURN_STRATEGY_PREFIX: {
            // 同前缀候选完全由词频决定顺序。早期版本加了「前缀长度比例」修正，
            // 实际效果是让 nin/nian 这类短词条压过 nihao→「你好」，与注释
            // 意图相反；合并大词库后该副作用会被放大，故移除。
            base = 0.70;
            // 合并 95 万条语料后，单个音节会命中几十个生僻同音字（兒/擬/膩…），
            // 它们的 EXACT 分数高于所有前缀候选。给 Durn 自有高频词一个附加权，
            // 让「你好 / 你们」这类常用词能进入候选列表，而不是被生僻字淹没。
            if (tier == 0) base += 0.12;
            break;
        }
        case DURN_STRATEGY_ABBREVIATION:
            // Durn 自有的自定义缩写 / Prompt 快捷码（code / aif / rgzn）以及
            // 运行期注入的个人词条，优先级高于普通简拼与英文原词上屏。
            base = (tier == 0) ? 0.90 : 0.80;
            break;
        case DURN_STRATEGY_FUZZY:
            base = 0.48;
            break;
        case DURN_STRATEGY_COMPOSITION:
            base = 0.55 + 0.03 * static_cast<double>(std::max(0, 3 - segments));
            break;
        default:
            base = 0.50;
            break;
    }
    // 合并 95 万条语料后词频跨越 1k~10M：原来的 log10*0.024 + clamp(0.10)
    // 会让几乎所有候选撞到 0.10 上限，tier 分层与高频词排序都失去语义。
    // 降低系数保留区分度，再按 DDB flags 的 tier 给 Durn 自有语料显式加分。
    const double frequencyBonus = std::min(0.06, std::log10(static_cast<double>(frequency) + 1.0) * 0.0085);
    const double tierBonus = static_cast<double>(3 - std::min<int>(tier, 3)) * 0.006;
    const double personalBonus = std::min(0.10, userCount * 0.025);
    // 简繁模式降权：简体模式压繁体/混排词条，繁体模式压简体/混排词条。
    // 只作用于 tier1+ 词典词条的完全匹配/前缀补全；tier0 是 Durn 自有
    // 基础词与自定义词，缩写快捷码/用户注入词同样不参与，保证用户置顶
    // 与个人学习记录不回退。单字由 ScriptNormalizer 负责输出字形。
    double scriptPenalty = 0.0;
    if (!userEntry && tier >= 1 &&
        (strategy == DURN_STRATEGY_EXACT || strategy == DURN_STRATEGY_PREFIX)) {
        const bool mismatched =
            (scriptMode == DURN_SCRIPT_SIMPLIFIED &&
             (entryScript == DURN_SCRIPT_TRADITIONAL || entryScript == DURN_SCRIPT_MIXED)) ||
            (scriptMode == DURN_SCRIPT_TRADITIONAL &&
             (entryScript == DURN_SCRIPT_SIMPLIFIED || entryScript == DURN_SCRIPT_MIXED));
        if (mismatched) scriptPenalty = 0.05;
    }
    return std::max(0.0, std::min(1.0, base + frequencyBonus + tierBonus + personalBonus -
                                             scriptPenalty));
}

void appendCandidate(std::vector<Scored> &out,
                     const durn_engine *engine,
                     const EntryView &entry,
                     const std::string &input,
                     int strategy,
                     double userCount,
                     int segments,
                     const std::string &overrideWord = "") {
    Scored scored;
    scored.word = overrideWord.empty() ? std::string(entry.word) : overrideWord;
    scored.reading = std::string(entry.reading);
    scored.abbrev = std::string(entry.abbrev);
    scored.frequency = entry.frequency;
    scored.type = entry.type;
    scored.strategy = strategy;
    scored.lowConfidence = entry.lowConfidence;
    scored.userSupplied = entry.userSupplied;
    scored.script = entry.script;
    scored.personalBonus = std::min(0.10, userCount * 0.025);
    // 先算不含学习加成的静态分：静态词频主导校验只能撤销学习加成，
    // 不能把候选压到静态基线以下。scoreFor 会把 [0,1] 截断，先加后减
    // 会让「加 0.10 后被截到 1.0」的高分词多扣一截（事实 0.962→0.900）。
    scored.staticScore = scoreFor(strategy, input.size(), entry.reading.size(),
                                  entry.frequency, entry.tier, 0.0, segments, scored.word,
                                  engine->scriptMode, entry.script, entry.userSupplied);
    scored.score = userCount > 0.0
        ? scoreFor(strategy, input.size(), entry.reading.size(),
                   entry.frequency, entry.tier, userCount, segments, scored.word,
                   engine->scriptMode, entry.script, entry.userSupplied)
        : scored.staticScore;
    (void)engine;
    out.push_back(std::move(scored));
}

// 个人词频策略：30 天半衰期（常用词持续使用则维持高位，久不用自然回落）、
// 5000 条上限（超出按有效权重淘汰最低的 10%）、单条权重封顶避免溢出。
constexpr double kUserFrequencyHalfLifeSeconds = 30.0 * 24.0 * 3600.0;
constexpr size_t kMaxUserFrequencyEntries = 5000;
constexpr double kMinUserFrequencyWeight = 0.05;
constexpr double kMaxUserFrequencyWeight = 1000.0;
// 隐式负反馈：一次「删掉刚上屏的词」抵消约 0.75 次选择。宁可弱一点：
// 误判最多让用户再多选一次就恢复，不会把常用词直接打到冷门。
constexpr double kUserFrequencyPenalty = 0.75;
// 静态词频主导阈值（百分比）：候选静态词频低于同串最高频 exact 候选的
// 100/140 ≈ 71% 时，视为被高频常用词支配，个人学习加成不得把它翻到前面。
// 140 覆盖「1.4 倍以上算量级差」的口径：谢谢/泄泻 1.60x、渲染/泫然 1.63x、
// 转换/转圜 1.50x 都受保护，而词频相近（<1.4x）的词仍可被个人偏好微调。
constexpr uint32_t kStaticFrequencyDominancePercent = 140;

double nowSeconds() {
    return std::chrono::duration<double>(
               std::chrono::system_clock::now().time_since_epoch()).count();
}

double decayedUserFrequencyWeight(const UserFrequencyRecord &record, double now) {
    if (record.weight <= 0.0) return 0.0;
    const double elapsed = std::max(0.0, now - record.lastUpdated);
    return record.weight * std::exp2(-elapsed / kUserFrequencyHalfLifeSeconds);
}

double userCountFor(const durn_engine *engine, const std::string &word) {
    // 绝大多数会话没有学习记录，短路掉 512 次 string 构造 + 哈希查找。
    if (engine->userFrequency.empty()) return 0;
    auto found = engine->userFrequency.find(word);
    if (found == engine->userFrequency.end()) return 0;
    const double now = engine->userFrequencyClock > 0.0
                           ? engine->userFrequencyClock
                           : nowSeconds();
    // 全局词频只作为弱先验：同一词在所有输入串下都加分，容易让生僻词乱窜。
    // 缩放系数由 Swift 侧的条件化选词策略统一下发（默认 0.382）。
    return decayedUserFrequencyWeight(found->second, now) * engine->learnScale;
}

// 条目上限与衰减清理：先丢掉已经衰减到可忽略的条目，再按有效权重保留高频部分。
// 只在越过上限时触发，稳态下是 O(1) 的规模判断。
void pruneUserFrequency(durn_engine *engine, double now) {
    auto &records = engine->userFrequency;
    if (records.size() <= kMaxUserFrequencyEntries) return;
    for (auto it = records.begin(); it != records.end();) {
        if (decayedUserFrequencyWeight(it->second, now) < kMinUserFrequencyWeight) {
            it = records.erase(it);
        } else {
            ++it;
        }
    }
    if (records.size() <= kMaxUserFrequencyEntries) return;
    std::vector<std::pair<double, const std::string *>> ranked;
    ranked.reserve(records.size());
    for (const auto &pair : records) {
        ranked.emplace_back(decayedUserFrequencyWeight(pair.second, now), &pair.first);
    }
    const size_t target = kMaxUserFrequencyEntries * 9 / 10;
    if (ranked.size() <= target) return;
    const size_t remove = ranked.size() - target;
    std::partial_sort(ranked.begin(), ranked.begin() + static_cast<std::ptrdiff_t>(remove),
                      ranked.end());
    for (size_t i = 0; i < remove; ++i) records.erase(*ranked[i].second);
}

// 短语 / 句子组合：把整串输入按词典词条做多段 DP 切分，拼成更长的表达。
// 例如 rengongzhinengzhuanxing → 人工智能 + 转型。
// 质量门槛：每个词段必须是有词频支撑的多字词。否则 DP 会拼出
// 「今天提案气恨好」这类语法上通顺、实际毫无价值的低质组句，挤满首屏。
constexpr size_t kMinCompositionSegmentBytes = 6;  // UTF-8 两个汉字

// DDB 采用「每个源独立归一化到 tier 频段」：tier0 1M~10M、tier1 100k~800k、
// tier2 10k~80k。这里按 tier 内的中位频段过滤低质段，避免把 tier2 的低频词
// 与 tier0 的常用词等价看待。
bool isQualityCompositionSegment(const EntryView &entry) {
    switch (entry.tier) {
        case 0: return true;
        case 1: return entry.frequency >= 250000;
        case 2: return entry.frequency >= 30000;
        default: return false;
    }
}

void compose(durn_engine *engine,
             const std::string &input,
             size_t position,
             int depth,
             std::vector<std::string> &words,
             double accumulated,
             std::vector<Scored> &out,
             int &budget,
             int userSegments = 0) {
    if (budget <= 0 || depth > 4) return;
    if (position == input.size()) {
        if (depth < 2 || words.size() < 2) return;
        std::string joined;
        for (const auto &part : words) joined += part;
        if (joined.empty()) return;
        Scored scored;
        scored.word = std::move(joined);
        scored.reading = input;
        scored.strategy = DURN_STRATEGY_COMPOSITION;
        scored.type = joined.size() >= 24 ? DURN_TYPE_SENTENCE : DURN_TYPE_PHRASE;
        scored.frequency = static_cast<uint32_t>(std::max(1.0, accumulated));
        const double compositionUserCount = userCountFor(engine, scored.word);
        scored.personalBonus = std::min(0.10, compositionUserCount * 0.025);
        // 个人词段加成：用用户自己的术语切出来的整句比通用 DP 更可信，
        // 同分时（例如同为两段）必须优先。幅度控制在组合分数带内。
        const double personalBonus = userSegments > 0
            ? std::min(0.06, 0.03 * static_cast<double>(userSegments)) : 0.0;
        scored.personalWord = userSegments > 0;
        scored.staticScore = std::min(0.86, personalBonus + scoreFor(
                                                DURN_STRATEGY_COMPOSITION, input.size(),
                                                input.size(), scored.frequency, 2, 0.0,
                                                static_cast<int>(words.size()), scored.word,
                                                DURN_SCRIPT_NEUTRAL, DURN_SCRIPT_NEUTRAL,
                                                false));
        scored.score = std::min(0.86, personalBonus + scoreFor(
                                                DURN_STRATEGY_COMPOSITION, input.size(),
                                                input.size(), scored.frequency, 2,
                                                compositionUserCount,
                                                static_cast<int>(words.size()), scored.word,
                                                DURN_SCRIPT_NEUTRAL, DURN_SCRIPT_NEUTRAL,
                                                false));
        out.push_back(std::move(scored));
        --budget;
        return;
    }
    const size_t remaining = input.size() - position;
    const size_t upper = std::min<size_t>(remaining, 24);
    for (size_t length = upper; length >= 2; --length) {
        const std::string segment = input.substr(position, length);
        // 在按 reading 排序的数组中二分定位精确段。
        auto low = std::lower_bound(engine->entries.begin(), engine->entries.end(), segment,
                                    [](const EntryView &entry, const std::string &value) {
                                        return entry.reading < value;
                                    });
        int taken = 0;
        for (auto it = low; it != engine->entries.end() &&
                            it->reading == std::string_view(segment) && taken < 2; ++it) {
            // 组合段优先取双字以上的词。允许单字会拼出「输入发」「人工智能专型」
            // 这类看似合法、实际毫无价值的短语，挤占竖向候选列表。
            // 质量门槛在递归前就剪枝：低质词段 / 单字段一旦进入就永远过不了叶子检查，
            // 提前跳过避免 DP 把整棵无效子树都展开（长串查询的主要耗时来源）。
            if (it->exactOnly || it->word.size() < kMinCompositionSegmentBytes) continue;
            if (!isQualityCompositionSegment(*it)) continue;
            ++taken;
            words.push_back(std::string(it->word));
            compose(engine, input, position + length, depth + 1, words,
                    accumulated + std::log10(static_cast<double>(it->frequency) + 1.0), out, budget,
                    userSegments + (it->userSupplied ? 1 : 0));
            words.pop_back();
            if (budget <= 0) return;
        }
    }
    // 单字兜底已删除：质量门槛要求每个词段都 ≥2 个汉字，任何含单字段的组合
    // 在叶子都会被拒绝；继续递归只会白白消耗长串查询时间。
}

// 收集 input 的基础候选：全拼精确/前缀、短前缀索引、缩写、短语组合、模糊音。
// 不含「前导音节段递归」与「拼音原样兜底」，供主查询与前导段探测复用，避免递归发散。
static void queryPlain(durn_engine *engine, const std::string &input,
                       std::vector<Scored> &out, int limit) {
    // 1) 全拼精确 + 前缀：二分定位下界后只扫前缀区间。
    auto lower = std::lower_bound(engine->entries.begin(), engine->entries.end(), input,
                                  [](const EntryView &entry, const std::string &value) {
                                      return entry.reading < value;
                                  });
    size_t exactScanned = 0;
    bool hasExactMatch = false;
    // 1a) 精确同音：entries 已按 (reading, frequency 降序) 排列，因此前缀区间
    // 的首段就是最高频的精确候选。召回上限与显示上限拆开：低同音字的前 128 条
    // 都会进入候选池，之后由统一排序决定前 N 条；不再在 16 条处把候选池截断。
    for (auto it = lower; it != engine->entries.end() && it->reading == input; ++it) {
        hasExactMatch = true;
        // entries 在 same reading 内按 frequency 降序；达到召回上限后只继续
        // 捞取 tier0 / 用户注入词条，保证个人词库与自定义词不会因上限被截掉。
        if (it->tier != 0 && exactScanned >= kExactRecallLimit) {
            if (!it->userSupplied) continue;
        } else if (it->tier != 0) {
            ++exactScanned;
        }
        appendCandidate(out, engine, *it, input, DURN_STRATEGY_EXACT,
                        userCountFor(engine, std::string(it->word)), 1);
    }

    // 1b) 前缀召回：1~5 字母前缀与完整音节走词频索引，直接取 top-K，
    // 不再扫描字典序区间。前缀索引已按 frequency 降序，且只补入 reading
    // 严格长于 input 的词条（精确词条由 1a 负责），避免同一词条重复打分。
    const auto prefixBegin = std::lower_bound(
        engine->entries.begin(), engine->entries.end(), input,
        [](const EntryView &entry, const std::string &value) {
            return entry.reading < value;
        });
    bool usedPrefixIndex = false;
    if (shouldUsePrefixIndex(input)) {
        auto found = engine->shortPrefixIndex.find(input);
        if (found != engine->shortPrefixIndex.end()) {
            usedPrefixIndex = true;
            for (uint32_t index : found->second) {
                if (index >= engine->entries.size()) continue;
                const auto &entry = engine->entries[index];
                if (entry.exactOnly || entry.reading.size() <= input.size()) continue;
                appendCandidate(out, engine, entry, input, DURN_STRATEGY_PREFIX,
                                userCountFor(engine, std::string(entry.word)), 1);
            }
        }
    }

    // 1c) 6 字母以上、非完整音节的前缀仍按字典序滑窗，但先用轻量分数做有界
    // top-K，只为最终 ≤48 条命中构造 Scored。这样 zhongguo* 这类长区间不会
    // 在召回阶段为成千上万条候选分配 word/reading/abbrev 字符串。
    if (!usedPrefixIndex) {
        std::vector<std::pair<double, uint32_t>> top;
        top.reserve(kPrefixScanTopK + 1);
        size_t scanned = 0;
        for (auto it = prefixBegin;
             it != engine->entries.end(); ++it) {
            const std::string_view reading = it->reading;
            if (reading.size() < input.size() ||
                reading.substr(0, input.size()) != input) {
                break;
            }
            if (reading.size() == input.size() || it->exactOnly) continue;
            if (++scanned > kPrefixScanBudget) break;
            const double preScore = scoreFor(
                DURN_STRATEGY_PREFIX, input.size(), reading.size(),
                it->frequency, it->tier, 0.0, 1, {}, engine->scriptMode,
                it->script, it->userSupplied);
            if (top.size() < kPrefixScanTopK) {
                top.emplace_back(preScore, static_cast<uint32_t>(it - engine->entries.begin()));
                std::push_heap(top.begin(), top.end(),
                               [](const auto &a, const auto &b) { return a.first > b.first; });
            } else if (preScore > top.front().first) {
                std::pop_heap(top.begin(), top.end(),
                              [](const auto &a, const auto &b) { return a.first > b.first; });
                top.back() = {preScore, static_cast<uint32_t>(it - engine->entries.begin())};
                std::push_heap(top.begin(), top.end(),
                               [](const auto &a, const auto &b) { return a.first > b.first; });
            }
        }
        std::sort(top.begin(), top.end(),
                  [](const auto &a, const auto &b) { return a.first > b.first; });
        for (const auto &[score, index] : top) {
            (void)score;
            const auto &entry = engine->entries[index];
            appendCandidate(out, engine, entry, input, DURN_STRATEGY_PREFIX,
                            userCountFor(engine, std::string(entry.word)), 1);
        }
    }

    // 2) 自定义缩写 / 简拼：排序数组上二分定位前缀区间。
    const std::string_view inputView(input);
    auto abbrevLow = std::lower_bound(
        engine->abbrevKeys.begin(), engine->abbrevKeys.end(), inputView,
        [](const std::pair<std::string_view, uint32_t> &pair, const std::string_view &value) {
            return pair.first < value;
        });
    // 2a) 精确缩写（key == input）
    for (auto it = abbrevLow; it != engine->abbrevKeys.end() && it->first == inputView; ++it) {
        if (it->second >= engine->entries.size()) continue;
        const auto &entry = engine->entries[it->second];
        appendCandidate(out, engine, entry, input, DURN_STRATEGY_ABBREVIATION,
                        userCountFor(engine, std::string(entry.word)), 1);
    }
    // 2b) 缩写前缀（严格长于输入）。
    size_t abbrevHits = 0;
    for (auto it = abbrevLow; it != engine->abbrevKeys.end(); ++it) {
        const std::string_view key = it->first;
        if (key.size() <= input.size()) continue;
        if (key.substr(0, input.size()) != inputView) break;
        if (++abbrevHits > 64) break;
        if (it->second >= engine->entries.size()) continue;
        const auto &entry = engine->entries[it->second];
        appendCandidate(out, engine, entry, input, DURN_STRATEGY_ABBREVIATION,
                        userCountFor(engine, std::string(entry.word)), 1);
    }

    // 3) 短语 / 句子组合：只在整串没有精确词条时做 DP。
    if (input.size() >= 6 && !hasExactMatch) {
        int budget = 12;
        std::vector<std::string> words;
        words.reserve(3);
        compose(engine, input, 0, 0, words, 0.0, out, budget);
    }

    // 3c) 正字法等价：lue/jv/liou/ve 这类写法在 DDB 里没有词条，
    //     用音韵键直接命中标准读音（lve/ju/liu/yue）。
    //     注意门禁不能用 hasExactMatch：celue 在词库里恰好有「测」（celue），
    //     但它不是用户想打的「策略」（celve）。只要输入的音韵键与标准写法
    //     不同，就补入等价候选；分数落在 FUZZY 带，不抢正常前缀候选。
    const std::string orthoKey = orthographicKey(input);
    if (!orthoKey.empty()) {
        const std::string_view orthoView(orthoKey);
        auto ortho = std::lower_bound(engine->orthographicIndex.begin(),
                                      engine->orthographicIndex.end(), orthoView,
                                      [](const std::pair<std::string_view, uint32_t> &pair,
                                         const std::string_view &value) {
                                          return pair.first < value;
                                      });
        int added = 0;
        if (ortho != engine->orthographicIndex.end() && ortho->first == orthoView) {
            // 音节边界校验只需计算一次：所有命中的词条读音都对照同一份输入切分。
            const auto inputSplits = splitWithTable(orthographicSyllableTable(), input);
            for (auto it = ortho;
                 it != engine->orthographicIndex.end() && it->first == orthoView; ++it) {
                const uint32_t index = it->second;
                if (index >= engine->entries.size() || added >= 6) break;
                const auto &entry = engine->entries[index];
                if (entry.reading == input) continue;
                // 扁平音韵键相同不代表等价：zhangwei 与 zhangui 都归一为
                // zhanguei，但前者是 zhang+wei、后者是 zhan+gui，不能互相召回。
                if (!orthographicSyllablesEquivalent(inputSplits, entry.reading)) continue;
                const double userCount = userCountFor(engine, std::string(entry.word));
                appendCandidate(out, engine, entry, input, DURN_STRATEGY_FUZZY,
                                userCount, 1);
                // 正字法等价是同一个音的另一种写法，与完全匹配同层
                // （对齐 Swift 侧 CandidatePolicy 的 pinyin-equivalent → .exact）。
                // strategy 仍保留 FUZZY 供诊断区分，但分数按 EXACT 计算。
                out.back().score = scoreFor(DURN_STRATEGY_EXACT, input.size(),
                                            entry.reading.size(), entry.frequency,
                                            entry.tier, userCount, 1,
                                            std::string(entry.word), engine->scriptMode,
                                            entry.script, entry.userSupplied);
                ++added;
            }
        }
    }

    // 3d) Rime algebra 兼容策略。
    //     Rime 的 derive 拼写与原拼写是同一召回层：用户键入 zih/dna/wia 时，
    //     由 zhi/dan/wai 派生出的词应与直接命中的词同权竞争，否则低分会被
    //     EXACT 候选挤满 limit 而永远看不到（实测 zih/dna/lng 全部消失）。
    //     因此分数统一按 EXACT 计算；strategy 仍标 FUZZY，供诊断区分来源。
    auto appendAlgebra = [&](const std::unordered_map<std::string, std::vector<uint32_t>> &index,
                             int cap) {
        auto found = index.find(input);
        if (found == index.end()) return;
        int added = 0;
        for (uint32_t indexValue : found->second) {
            if (added >= cap) break;
            if (indexValue >= engine->entries.size()) continue;
            const auto &entry = engine->entries[indexValue];
            if (entry.reading == input) continue;
            const double userCount = userCountFor(engine, std::string(entry.word));
            appendCandidate(out, engine, entry, input, DURN_STRATEGY_FUZZY,
                            userCount, 1);
            out.back().score = scoreFor(DURN_STRATEGY_EXACT, input.size(),
                                        entry.reading.size(), entry.frequency,
                                        entry.tier, userCount, 1,
                                        std::string(entry.word), engine->scriptMode,
                                        entry.script, entry.userSupplied);
            ++added;
        }
    };
    appendAlgebra(engine->algebraEquivalentIndex, 6);
    appendAlgebra(engine->algebraTypoIndex, 4);

    // 4) 模糊音兜底：结果不足时补充，避免抢占正常候选。
    if (static_cast<int>(out.size()) < limit) {
        const std::string fuzzy = fuzzyKey(input);
        const std::string_view fuzzyView(fuzzy);
        auto low = std::lower_bound(engine->fuzzyIndex.begin(), engine->fuzzyIndex.end(),
                                    fuzzyView,
                                    [](const std::pair<std::string_view, uint32_t> &pair,
                                       const std::string_view &value) {
                                        return pair.first < value;
                                    });
        int added = 0;
        for (auto it = low; it != engine->fuzzyIndex.end() && it->first == fuzzyView; ++it) {
            const uint32_t index = it->second;
            if (index >= engine->entries.size() || added >= 4) break;
            const auto &entry = engine->entries[index];
            if (entry.reading == input) continue;
            appendCandidate(out, engine, entry, input, DURN_STRATEGY_FUZZY,
                            userCountFor(engine, std::string(entry.word)), 1);
            ++added;
        }
    }
}

/// 只查 reading == prefix 的精确词条，供前导音节段探测使用。
/// 旧实现复用 queryPlain，会为每个前导段额外跑前缀/缩写/模糊/组句，
/// 长串输入时把同一次查询的成本放大 10 倍以上。
static size_t appendLeadingExact(durn_engine *engine, const std::string &prefix,
                                 std::vector<Scored> &out, const std::string &input,
                                 size_t cap) {
    auto it = std::lower_bound(
        engine->entries.begin(), engine->entries.end(), prefix,
        [](const EntryView &entry, const std::string &value) {
            return entry.reading < value;
        });
    size_t added = 0;
    for (; it != engine->entries.end() && it->reading == prefix; ++it) {
        if (added >= cap) break;
        if (it->exactOnly || it->word.empty()) continue;
        appendCandidate(out, engine, *it, input, DURN_STRATEGY_EXACT,
                        userCountFor(engine, std::string(it->word)), 1);
        ++added;
    }
    return added;
}

int queryCandidates(durn_engine *engine,
                    const std::string &rawInput,
                    durn_candidate_t *out,
                    int limit) {
    if (engine == nullptr || out == nullptr || limit <= 0 || rawInput.empty()) return 0;
    // 显式隔音符：查询内部仍用扁平串（前缀索引 / 缩写 / 模糊音不需要感知 '），
    // 但候选必须按用户划出的音节边界对齐，见 explicitSegmentsMatch。
    const ExplicitSyllables explicitInput = parseExplicitSyllables(rawInput);
    const std::string &input = explicitInput.active ? explicitInput.flat : rawInput;
    if (input.empty()) return 0;
    if (!engine->sorted) rebuildIndexes(engine);
    // 个人词频衰减的时间基准：整次查询只取一次时钟，候选打分共享。
    engine->userFrequencyClock = nowSeconds();
    const auto started = std::chrono::steady_clock::now();
    std::vector<Scored> collected;
    collected.reserve(8192);

    queryPlain(engine, input, collected, limit);

    if (explicitInput.active) {
        // 精确读音补扫：西安在 xian 的同音池里按词频排序可能掉出通用召回
        // 上限（kExactRecallLimit），但它才是 xi'an 明确指定的那条。
        // 扫描量由 kExplicitExactScanBudget 约束，只在带 ' 的查询上发生。
        size_t scanned = 0;
        auto exact = std::lower_bound(
            engine->entries.begin(), engine->entries.end(), input,
            [](const EntryView &entry, const std::string &value) {
                return entry.reading < value;
            });
        for (; exact != engine->entries.end() && exact->reading == input; ++exact) {
            if (++scanned > kExplicitExactScanBudget) break;
            if (!explicitSegmentsMatch(exact->reading, explicitInput.segments,
                                       hanziCount(exact->word))) {
                continue;
            }
            appendCandidate(collected, engine, *exact, input,
                            DURN_STRATEGY_EXACT,
                            userCountFor(engine, std::string(exact->word)), 1);
        }
    }

    // 3b) 前导音节段候选：整串没有「真实词典命中」（精确/前缀/缩写/模糊）时，
    //     取最长可召回的前导音节段前缀并入，让用户能逐词（第一候选）连续上屏。
    //     只要整串本身有真实命中（如用户词 qiduceshi、纠错 celue→策略），就绝
    //     不并入前导候选——前导单字是 EXACT 分数带(~0.90)，会把整串真实命中
    //     （甚至 0.48 的模糊纠错）挤出 limit 窗口，破坏用户词与纠错召回。
    bool hasGenuineFullMatch = false;
    for (const auto &c : collected) {
        if (c.strategy == DURN_STRATEGY_EXACT || c.strategy == DURN_STRATEGY_PREFIX ||
            c.strategy == DURN_STRATEGY_ABBREVIATION || c.strategy == DURN_STRATEGY_FUZZY) {
            hasGenuineFullMatch = true;
            break;
        }
    }
    if (!hasGenuineFullMatch && input.size() >= 4) {
        const auto splits = splitAll(input);
        std::unordered_set<std::string> tried;
        // 前导候选只取少量席位：它们是 EXACT 分数带(~0.96)，若不限量会灌满
        // limit 窗口，把会话层纠错（celue→策略）、DP 组合等候选挤掉。4 条足够
        // 让「第一候选连续上屏」成立，同时给其它解释留出位置。
        const size_t kLeadingCap = 4;
        size_t leadingMerged = 0;
        for (const auto &syls : splits) {
            if (syls.size() < 2) continue;
            std::string acc;
            bool merged = false;
            for (size_t i = 0; i + 1 < syls.size(); ++i) {
                acc += syls[i];
                if (acc.size() >= input.size()) break;
                if (!tried.insert(acc).second) continue;
                // 只并入前导段精确命中（reading == acc），reading 短于整串，
                // 会话层据此只消费该前缀、保留残余继续输入。
                const size_t added = appendLeadingExact(
                    engine, acc, collected, input,
                    std::min(kLeadingCap - leadingMerged, kLeadingCap));
                if (added == 0) continue;
                leadingMerged += added;
                merged = true;
                if (leadingMerged >= kLeadingCap) break;
                if (merged) break;  // 该切法取最长有结果的前导段即可
            }
            if (leadingMerged >= kLeadingCap) break;
            if (merged) break;  // 优先采用最长音节优先的自然切法
        }
    }

    // 显式音节边界：只保留能在用户划出的音节边界上对齐的候选。
    // 单字「先」（读音 xian、1 个汉字）与双音节词「西安」（2 个汉字）读音相同，
    // 只有「段数 ≤ 汉字数 + 逐段对齐」才能区分，具体判定见 explicitSegmentsMatch。
    if (explicitInput.active) {
        collected.erase(
            std::remove_if(collected.begin(), collected.end(),
                           [&](const Scored &item) {
                               return !explicitSegmentsMatch(
                                   item.reading, explicitInput.segments, hanziCount(item.word));
                           }),
            collected.end());
    }

    // 5) 拼音原样上屏位（参考 hallelujahIM 的 raw pinyin candidate）：
    //    自建精简词库下同音词较少，若候选不足且整串是合法拼音，追加一个低分候选，
    //    让用户能把 nihao 这类串原样上屏，而不是被迫选择中文词。
    //    非拼音串（如 code / aif 这类快捷码）不追加，避免污染意图入口。
    //    显式隔音符的输入不追加：用户明确要的是多音节词，扁平拼音原样上屏
    //    会把 xi'an 变回 xian，等于否定他刚刚做出的边界声明。
    if (!explicitInput.active && collected.size() < 3 && !splitAll(input).empty()) {
        Scored raw;
        raw.word = input;
        raw.reading = input;
        raw.strategy = DURN_STRATEGY_ENGINE;
        raw.type = DURN_TYPE_TEXT;
        raw.frequency = 1;
        raw.score = 0.35;
        collected.push_back(std::move(raw));
    }

    // 6) 按词去重 → 稳定排序 → 截断。
    // 5b) 静态词频主导不变量：完全匹配层的先后由词典静态词频决定，
    //     学习/点击加成只允许在「同一量级」的词之间微调。当某候选的静态
    //     词频低于本输入串最高频 exact 候选的 1/1.4 时，扣除它的个人学习
    //     加成，防止 native-user-freq 把「泄泻 / 转圜」这类词抬到高频常用
    //     词之上（xiexie / zhuanhuan 的首候选被学习记录翻转的根因）。
    uint32_t bestExactFrequency = 0;
    for (const auto &item : collected) {
        // 主导校验只针对多字词：单字同音（wei→为/未）本质是个人偏好，
        // 不能因为词典词频差就压掉学习结果。
        if (item.strategy == DURN_STRATEGY_EXACT && !item.lowConfidence &&
            item.word.size() > 3) {
            bestExactFrequency = std::max(bestExactFrequency, item.frequency);
        }
    }
    if (bestExactFrequency > 0) {
        for (auto &item : collected) {
            if (item.strategy != DURN_STRATEGY_EXACT || item.personalBonus <= 0.0 ||
                item.word.size() <= 3) continue;
            if (static_cast<uint64_t>(item.frequency) * kStaticFrequencyDominancePercent >=
                static_cast<uint64_t>(bestExactFrequency) * 100u) continue;
            // 撤销学习加成 = 回到静态基线，而不是从截断后的分数里再扣一次。
            item.score = item.staticScore;
        }
    }
    std::stable_sort(collected.begin(), collected.end(),
                     [](const Scored &a, const Scored &b) { return a.score > b.score; });

    // 6a) 前缀保底席位（K-025）：`ni` 这类短前缀及 `zhong` 这类完整音节
    //     会命中大量同音单字，EXACT 分数 0.96 全部高于 PREFIX 的 0.78，纯分数
    //     排序下 `nihao→你好` 永远进不了 limit=9。这里从高频前缀索引补入的
    //     多字词里取分数最高的 2 条，强制占住列表尾部席位。
    //     只影响短前缀和完整音节，长串仍是纯分数排序；Durn 自有 tier0 前缀词优先。
    if (shouldUsePrefixIndex(input) && limit >= 4) {
        std::vector<Scored> reserved;
        std::unordered_set<std::string> reservedWords;
        bool hasSingleCharacterAnchor = false;
        for (const auto &item : collected) {
            if (item.strategy != DURN_STRATEGY_PREFIX) continue;
            if (item.reading.size() <= input.size()) continue;
            if (!reservedWords.insert(item.word).second) continue;
            hasSingleCharacterAnchor = hasSingleCharacterAnchor || item.word.size() == 3;
            reserved.push_back(item);
            if (reserved.size() >= kShortPrefixReservedSlots) break;
        }
        // sh / zh 这类两字母未完成音节还要保留一个高频单字锚点；多字词分数
        // 更高，若只按分数截断，「是」会在进入 Swift 策略前就被全部挤掉。
        if (input.size() == 2 && !hasSingleCharacterAnchor) {
            for (const auto &item : collected) {
                if (item.strategy != DURN_STRATEGY_PREFIX || item.word.size() != 3) continue;
                if (item.reading.size() <= input.size() || reservedWords.count(item.word)) continue;
                reservedWords.insert(item.word);
                reserved.push_back(item);
                break;
            }
        }
        if (!reserved.empty()) {
            const size_t head = static_cast<size_t>(
                std::max(1, limit - static_cast<int>(reserved.size())));
            std::vector<Scored> rest;
            rest.reserve(collected.size());
            for (const auto &item : collected) {
                if (!reservedWords.count(item.word)) rest.push_back(item);
            }
            std::vector<Scored> rebuilt;
            rebuilt.reserve(static_cast<size_t>(limit));
            for (size_t i = 0; i < rest.size() && rebuilt.size() < head; ++i) {
                rebuilt.push_back(rest[i]);
            }
            for (const auto &item : reserved) rebuilt.push_back(item);
            for (size_t i = head;
                 i < rest.size() && rebuilt.size() < static_cast<size_t>(limit); ++i) {
                rebuilt.push_back(rest[i]);
            }
            collected = std::move(rebuilt);
        }
    }

    std::unordered_set<std::string> seen;
    int written = 0;
    int compositionsKept = 0;
    const double elapsedUs = 0.0;
    for (auto &item : collected) {
        if (written >= limit) break;
        if (item.word.empty() || !seen.insert(item.word).second) continue;
        // 组合候选最多保留 3 条，避免 DP 结果淹没真正的词库候选；
        // 个人词段参与的整串组合不受该上限约束（最多再多出 limit 内的席位）。
        if (item.strategy == DURN_STRATEGY_COMPOSITION) {
            if (compositionsKept >= 3 && !item.personalWord) continue;
            ++compositionsKept;
        }
        durn_candidate_t *target = out + written;
        std::memset(target, 0, sizeof(durn_candidate_t));
        copyBounded(target->word, DURN_MAX_WORD, item.word);
        copyBounded(target->reading, DURN_MAX_READING, item.reading);
        copyBounded(target->abbrev, DURN_MAX_ABBREV, item.abbrev);
        target->score = item.score;
        target->frequency = item.frequency;
        target->type = item.type;
        target->strategy = item.strategy;
        if (item.lowConfidence) target->flags |= DURN_CANDIDATE_FLAG_LOW_CONFIDENCE;
        if (item.personalWord) target->flags |= DURN_CANDIDATE_FLAG_PERSONAL_COMPOSITION;
        if (item.userSupplied) target->flags |= DURN_CANDIDATE_FLAG_USER_SUPPLIED;
        if (item.script == DURN_SCRIPT_SIMPLIFIED) {
            target->flags |= DURN_CANDIDATE_FLAG_SCRIPT_SIMPLIFIED;
        } else if (item.script == DURN_SCRIPT_TRADITIONAL) {
            target->flags |= DURN_CANDIDATE_FLAG_SCRIPT_TRADITIONAL;
        } else if (item.script == DURN_SCRIPT_MIXED) {
            target->flags |= DURN_CANDIDATE_FLAG_SCRIPT_MIXED;
        }
        target->elapsed_us = elapsedUs;
        ++written;
    }
    const auto ended = std::chrono::steady_clock::now();
    const double totalUs = std::chrono::duration<double, std::micro>(ended - started).count();
    for (int i = 0; i < written; ++i) out[i].elapsed_us = totalUs;
    return written;
}

// 用经典 locale 解析/格式化词频浮点数，避免宿主进程切换系统 locale 后
// 「.」与「,」互串导致个人词频读不出来。
double parseUserFrequencyNumber(const std::string &text, double fallback) {
    std::istringstream stream(text);
    stream.imbue(std::locale::classic());
    double value = fallback;
    if (!(stream >> value)) return fallback;
    return value;
}

// 原子落盘：同目录临时文件写入 + fsync + rename。崩溃或掉电时旧文件要么完整、
// 要么被新文件整体替换，不会留下写了一半的 TSV。
bool writeFileAtomically(const std::string &path, const std::string &payload) {
    std::string temporary = path + ".tmp.XXXXXX";
    std::vector<char> buffer(temporary.begin(), temporary.end());
    buffer.push_back('\0');
    const int fd = mkstemp(buffer.data());
    if (fd < 0) return false;
    fchmod(fd, 0644);
    size_t written = 0;
    while (written < payload.size()) {
        const ssize_t chunk = write(fd, payload.data() + written, payload.size() - written);
        if (chunk < 0) {
            if (errno == EINTR) continue;
            close(fd);
            unlink(buffer.data());
            return false;
        }
        written += static_cast<size_t>(chunk);
    }
    if (fsync(fd) != 0) {
        close(fd);
        unlink(buffer.data());
        return false;
    }
    if (close(fd) != 0) {
        unlink(buffer.data());
        return false;
    }
    if (rename(buffer.data(), path.c_str()) != 0) {
        unlink(buffer.data());
        return false;
    }
    // rename 本身也要落目录项，掉电后才不会回到旧文件。
    const size_t slash = path.find_last_of('/');
    const std::string directory = slash == std::string::npos ? std::string(".") : path.substr(0, slash);
    const int dirfd = open(directory.c_str(), O_RDONLY);
    if (dirfd >= 0) {
        fsync(dirfd);
        close(dirfd);
    }
    return true;
}

}  // namespace

extern "C" {

const char *durn_engine_version(void) { return "DurnNative/1.0 (C++17, DDB v1)"; }

const char *durn_engine_last_error(void) { return g_lastError.c_str(); }

durn_engine_t *durn_engine_create(const char *dict_path) {
    const auto started = std::chrono::steady_clock::now();
    g_lastError.clear();
    if (dict_path == nullptr || dict_path[0] == '\0') {
        setError("dictionary path is empty");
        return nullptr;
    }
    auto *engine = new durn_engine();
    engine->dictPath = dict_path;
    if (!loadDictionary(engine, dict_path)) {
        delete engine;
        return nullptr;
    }
    ensureAbbreviations(engine);
    rebuildIndexes(engine);
    const auto ended = std::chrono::steady_clock::now();
    refreshStatus(engine, std::chrono::duration<double, std::micro>(ended - started).count());
    return engine;
}

void durn_engine_destroy(durn_engine_t *engine) { delete engine; }

durn_engine_t *durn_engine_create_from_fd(int fd, int64_t offset, int64_t length) {
    const auto started = std::chrono::steady_clock::now();
    g_lastError.clear();
    auto *engine = new durn_engine();
    engine->dictPath = "apk-asset";
    if (!loadDictionaryFd(engine, fd, offset, length)) {
        delete engine;
        return nullptr;
    }
    ensureAbbreviations(engine);
    // 移动端创建后紧接着「注入个人词条 → 首次查询」：这里先不建索引，
    // 把唯一一次索引构建留到注入完成后，避免同一份词库建两遍（真机约 500ms）。
    const auto ended = std::chrono::steady_clock::now();
    refreshStatus(engine, std::chrono::duration<double, std::micro>(ended - started).count());
    return engine;
}

int durn_engine_entry_count(durn_engine_t *engine) {
    return engine == nullptr ? 0 : static_cast<int>(engine->entries.size());
}

void durn_engine_entry_counts(durn_engine_t *engine,
                              int64_t *total, int64_t *chinese, int64_t *english,
                              int64_t *phrase, int64_t *sentence, int64_t *user) {
    int64_t t = 0, zh = 0, en = 0, ph = 0, st = 0, us = 0;
    if (engine != nullptr) {
        for (const auto &entry : engine->entries) {
            if (entry.userSupplied) { us++; continue; }
            t++;
            bool ascii = !entry.word.empty();
            bool hanzi = false;
            for (unsigned char ch : entry.word) {
                if (ch >= 0x80) { ascii = false; }
                if (ch >= 0xE0) { hanzi = true; }
            }
            // 四类互斥：英文 > 整句（诗词/名言）> 短语 > 中文词。
            if (ascii) en++;
            else if (entry.type == DURN_TYPE_SENTENCE) st++;
            else if (entry.type == DURN_TYPE_PHRASE) ph++;
            else if (hanzi) zh++;
        }
    }
    if (total) *total = t;
    if (chinese) *chinese = zh;
    if (english) *english = en;
    if (phrase) *phrase = ph;
    if (sentence) *sentence = st;
    if (user) *user = us;
}

const char *durn_engine_status(durn_engine_t *engine) {
    if (engine == nullptr) return "engine not created";
    return engine->status.c_str();
}

static int addEntryInternal(durn_engine_t *engine,
                            const char *word,
                            const char *reading,
                            const char *abbrev,
                            uint32_t frequency,
                            int type) {
    if (engine == nullptr || word == nullptr || reading == nullptr) return 0;
    const std::string normalizedReading = normalizeLower(reading);
    if (word[0] == '\0' || normalizedReading.empty()) return 0;
    EntryView view;
    view.word = ownString(engine->ownedUser, word);
    view.reading = ownString(engine->ownedUser, normalizedReading);
    if (abbrev != nullptr && abbrev[0] != '\0') {
        view.abbrev = ownString(engine->ownedUser, normalizeLower(abbrev));
    } else {
        view.abbrev = ownString(engine->ownedUser, initialsOf(normalizedReading));
    }
    view.frequency = frequency == 0 ? 100 : frequency;
    view.type = static_cast<uint8_t>(type);
    view.userSupplied = true;
    // 第一次追加时记录有序前缀长度，重排只处理新增尾部（静态区不参与排序）。
    if (!engine->needsSort) engine->sortedPrefix = engine->entries.size();
    engine->entries.push_back(view);
    // 批量注入个人词库时不能每条都全量重建索引；延迟到下一次查询一次性完成。
    // 注入会破坏 DDB 的 reading 有序性，因此必须标记 needsSort。
    engine->sorted = false;
    engine->needsSort = true;
    return 1;
}

int durn_engine_add_entry(durn_engine_t *engine,
                          const char *word,
                          const char *reading,
                          const char *abbrev,
                          uint32_t frequency,
                          int type) {
    return addEntryInternal(engine, word, reading, abbrev, frequency, type);
}

int durn_engine_add_entries(durn_engine_t *engine,
                            const char *const *words,
                            const char *const *readings,
                            const char *const *abbrevs,
                            const uint32_t *frequencies,
                            const int *types,
                            int count) {
    if (engine == nullptr || words == nullptr || readings == nullptr || count <= 0) return 0;
    int added = 0;
    // 一次调用注入整批，避免逐条 JNI 往返；索引重建仍合并到下一次查询。
    for (int i = 0; i < count; ++i) {
        added += addEntryInternal(engine,
                                  words[i],
                                  readings[i],
                                  abbrevs != nullptr ? abbrevs[i] : nullptr,
                                  frequencies != nullptr ? frequencies[i] : 0,
                                  types != nullptr ? types[i] : 0);
    }
    return added;
}

void durn_engine_clear_user_entries(durn_engine_t *engine) {
    if (engine == nullptr) return;
    // 多客户端控制器会在激活链路上同步个人词库。没有任何用户词条时，
    // 清理是恒等操作，不能把近百万条静态索引标脏并让下一键全量重建。
    const auto firstUser = std::find_if(engine->entries.begin(), engine->entries.end(),
                                        [](const EntryView &entry) { return entry.userSupplied; });
    if (firstUser == engine->entries.end()) return;
    // 只清用户注入项；静态词典的 string_view 指向 mmap，不能删。
    std::vector<EntryView> kept;
    kept.reserve(engine->entries.size());
    for (const auto &entry : engine->entries) {
        if (!entry.userSupplied) kept.push_back(entry);
    }
    engine->entries.swap(kept);
    engine->ownedUser.clear();
    // staticOwned 保留：静态条目的自动简拼仍被 string_view 引用。
    // 移除用户词条后静态区重新连续且仍有序，无需再排序，只需重建索引。
    engine->sorted = false;
    engine->needsSort = false;
    engine->sortedPrefix = engine->entries.size();
}

int durn_engine_query(durn_engine_t *engine, const char *input, durn_candidate_t *out, int limit) {
    return queryCandidates(engine, normalizeQueryInput(input), out, limit);
}

void durn_engine_learn(durn_engine_t *engine, const char *word) {
    if (engine == nullptr || word == nullptr || word[0] == '\0') return;
    const double now = nowSeconds();
    auto found = engine->userFrequency.find(word);
    const double current = found == engine->userFrequency.end()
                               ? 0.0
                               : decayedUserFrequencyWeight(found->second, now);
    // 增量更新：只把本次上屏的词衰减到当前时刻并 +1，其余词保持原记录。
    engine->userFrequency[word] = {
        std::min(kMaxUserFrequencyWeight, current + 1.0), now};
    if (engine->userFrequency.size() > kMaxUserFrequencyEntries) {
        pruneUserFrequency(engine, now);
    }
}

// 隐式负反馈：只弱化真实学习过的词。未学习过的词不创建负数记录，
// 保证「不惩罚正常编辑」且不会把从未用过的词打下去。
void durn_engine_penalize(durn_engine_t *engine, const char *word) {
    if (engine == nullptr || word == nullptr || word[0] == '\0') return;
    auto found = engine->userFrequency.find(word);
    if (found == engine->userFrequency.end()) return;
    const double now = nowSeconds();
    const double weight = decayedUserFrequencyWeight(found->second, now) - kUserFrequencyPenalty;
    if (weight < kMinUserFrequencyWeight) {
        engine->userFrequency.erase(found);
    } else {
        found->second = {weight, now};
    }
}

void durn_engine_set_learn_scale(durn_engine_t *engine, double scale) {
    if (engine == nullptr) return;
    if (scale < 0.0) scale = 0.0;
    if (scale > 1.0) scale = 1.0;
    engine->learnScale = scale;
}

void durn_engine_set_output_script(durn_engine_t *engine, int script) {
    if (engine == nullptr) return;
    engine->scriptMode = script == DURN_SCRIPT_TRADITIONAL
                             ? DURN_SCRIPT_TRADITIONAL
                             : DURN_SCRIPT_SIMPLIFIED;
}

int durn_engine_load_user_freq(durn_engine_t *engine, const char *path) {
    if (engine == nullptr || path == nullptr) return 0;
    std::ifstream input(path);
    if (!input.is_open()) return 0;
    const double now = nowSeconds();
    std::string line;
    int loaded = 0;
    while (std::getline(input, line)) {
        const size_t firstTab = line.find('\t');
        if (firstTab == std::string::npos) continue;
        const std::string word = line.substr(0, firstTab);
        if (word.empty()) continue;
        const size_t secondTab = line.find('\t', firstTab + 1);
        double weight = 0.0;
        double lastUpdated = now;
        if (secondTab == std::string::npos) {
            // 旧格式 word<TAB>count：没有时间戳，按「刚使用过」载入。
            weight = parseUserFrequencyNumber(line.substr(firstTab + 1), 0.0);
        } else {
            weight = parseUserFrequencyNumber(
                line.substr(firstTab + 1, secondTab - firstTab - 1), 0.0);
            lastUpdated = parseUserFrequencyNumber(line.substr(secondTab + 1), now);
        }
        if (weight <= 0.0) continue;
        // 载入时就按文件里的时间戳衰减到当前时刻，避免长期未启动后旧权重原样复活。
        const double elapsed = std::max(0.0, now - lastUpdated);
        weight *= std::exp2(-elapsed / kUserFrequencyHalfLifeSeconds);
        if (weight < kMinUserFrequencyWeight) continue;
        // 与文件里已有记录合并时同样先衰减，避免重复加载放大权重。
        auto found = engine->userFrequency.find(word);
        if (found != engine->userFrequency.end()) {
            weight += decayedUserFrequencyWeight(found->second, now);
        }
        engine->userFrequency[word] = {std::min(kMaxUserFrequencyWeight, weight), now};
        ++loaded;
    }
    if (engine->userFrequency.size() > kMaxUserFrequencyEntries) {
        pruneUserFrequency(engine, now);
    }
    return loaded;
}

int durn_engine_save_user_freq(durn_engine_t *engine, const char *path) {
    if (engine == nullptr || path == nullptr) return 0;
    const double now = nowSeconds();
    std::ostringstream payload;
    payload.imbue(std::locale::classic());
    int written = 0;
    for (const auto &pair : engine->userFrequency) {
        const double weight = decayedUserFrequencyWeight(pair.second, now);
        if (weight < kMinUserFrequencyWeight) continue;
        // word<TAB>weight<TAB>lastUpdated；weight 已衰减到 now，时间戳写 now。
        payload << pair.first << '\t' << weight << '\t' << now << '\n';
        ++written;
    }
    if (!writeFileAtomically(path, payload.str())) return 0;
    return written;
}

int durn_engine_split(const char *input, char *out, int out_size) {
    if (out == nullptr || out_size <= 0) return 0;
    out[0] = '\0';
    const std::string normalized = normalizeLower(input);
    auto cuts = splitAll(normalized);
    std::string joined;
    for (size_t i = 0; i < cuts.size(); ++i) {
        if (i > 0) joined += "|";
        for (size_t j = 0; j < cuts[i].size(); ++j) {
            if (j > 0) joined += " ";
            joined += cuts[i][j];
        }
    }
    copyBounded(out, static_cast<size_t>(out_size), joined);
    return static_cast<int>(cuts.size());
}

int durn_engine_bench(durn_engine_t *engine,
                      const char *input,
                      int iterations,
                      double *avg_us,
                      double *p50_us,
                      double *p95_us) {
    if (engine == nullptr || iterations <= 0) return 0;
    std::vector<double> samples;
    samples.reserve(iterations);
    std::vector<durn_candidate_t> buffer(32);
    // 预热，避免把首次冷启动计入。
    queryCandidates(engine, normalizeLower(input), buffer.data(), 9);
    for (int i = 0; i < iterations; ++i) {
        const auto start = std::chrono::steady_clock::now();
        queryCandidates(engine, normalizeLower(input), buffer.data(), 9);
        const auto end = std::chrono::steady_clock::now();
        samples.push_back(std::chrono::duration<double, std::micro>(end - start).count());
    }
    std::sort(samples.begin(), samples.end());
    double sum = 0.0;
    for (double value : samples) sum += value;
    if (avg_us != nullptr) *avg_us = sum / samples.size();
    if (p50_us != nullptr) *p50_us = samples[samples.size() / 2];
    if (p95_us != nullptr) *p95_us = samples[std::min(samples.size() - 1, samples.size() * 95 / 100)];
    return static_cast<int>(samples.size());
}

}  // extern "C"
