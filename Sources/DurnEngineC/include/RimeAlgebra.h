// RimeAlgebra — Rime speller algebra 策略的数据与算法（Durn 自有实现）
//
// 数据来源：rime-ice / rime_ice.custom.yaml 的 speller.algebra（derive 规则）。
// 只移植规则文本与语义，不链接 librime、不创建 Rime 实例、不读取用户 Rime 目录。
// 规则在 Durn 内核里以表驱动方式求值：词典 reading → 可接受的键盘拼写，
// 与 Rime 的 derive 方向一致（Rime 也是从词典读音派生用户可能的错拼）。
//
// 这是一个受限正则子集求值器，只支持 Rime algebra 实际用到的语法：
//   ^ $ 字面量 . [...] [^...] (...) | 以及 .+ 的贪婪重复。

#ifndef DURN_RIME_ALGEBRA_H
#define DURN_RIME_ALGEBRA_H

#include <string>
#include <vector>

namespace durn {
namespace rime_algebra {

struct Variant {
    std::string spelling;
    // equivalent=true：同一音的合法/常见替代写法（ü/v、平翘舌、n/l、f/h），
    // 与精确匹配同层计分；false：自动纠错型误拼（dna/lang、wia/wai），按模糊层计分。
    bool equivalent = false;
};

/// 返回某个标准音节经完整 algebra 规则链派生出的全部拼写（含自身）。
/// 结果按「先等价后纠错、规则表顺序」稳定输出，调用方可缓存。
std::vector<Variant> variants(const std::string &syllable);

/// 规则条数，供诊断与测试核对（防止规则表被悄悄清空还能全绿）。
int ruleCount();

}  // namespace rime_algebra
}  // namespace durn

#endif  // DURN_RIME_ALGEBRA_H
