/*
 * DurnEngineC — 启椟 Durn 自有中文输入引擎（C++17 运行时核心）
 *
 * 设计目标：Local-first、零外部引擎依赖、低延迟。
 * 运行期不解析 YAML/JSON/CSV，只读由 Rust 编译器预生成的紧凑二进制词典。
 *
 * DDB v1 二进制格式（小端，固定结构，可 mmap 零拷贝）：
 *   0..7    magic "DURNDB01"
 *   8..11   version (u32)
 *   12..15  entry_count (u32)
 *   16..19  pool_size (u32)
 *   20..23  reserved (u32)
 *   24..    entries[entry_count]，每条 32 字节：
 *             u32 word_off;    u16 word_len;    u16 pad;
 *             u32 reading_off; u16 reading_len; u16 pad;
 *             u32 abbrev_off;  u16 abbrev_len;  u16 pad;
 *             u32 freq;        u8  type;        u8 flags; u16 pad;
 *   ...      UTF-8 字符串池 pool[pool_size]
 *   entries 必须按 reading 字典序升序排列，以便二分 + 前缀范围扫描。
 *            flags 低两位 = 语料层级 tier（0=Durn 自有，1=核心兜底，2=扩展，3=超大词库），
 *            0x80 = 仅整串全拼精确召回（歇后语 / 名言，不参与前缀与组词）。
 *
 * 许可证：本文件为 Durn 自有实现，不复制 librime / hallelujahIM 代码。
 * 仅参考其公开设计思路（音节切分、词频排序、自绘候选面板）。
 */
#ifndef DURN_ENGINE_C_H
#define DURN_ENGINE_C_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define DURN_MAX_WORD 128
#define DURN_MAX_READING 128
#define DURN_MAX_ABBREV 64
#define DURN_DB_MAGIC "DURNDB01"
#define DURN_DB_VERSION 1

/* 候选类型：与 DurnProtocol.CandidateType 的常用子集对应 */
enum {
    DURN_TYPE_TEXT = 0,
    DURN_TYPE_WORD = 1,
    DURN_TYPE_PHRASE = 2,
    DURN_TYPE_SENTENCE = 3,
    DURN_TYPE_PROMPT = 4
};

/* 召回策略：与 DurnProtocol.MatchStrategy 对应 */
enum {
    DURN_STRATEGY_EXACT = 0,
    DURN_STRATEGY_PREFIX = 1,
    DURN_STRATEGY_ABBREVIATION = 2,
    DURN_STRATEGY_FUZZY = 3,
    DURN_STRATEGY_COMPOSITION = 4,
    DURN_STRATEGY_ENGINE = 5
};

/* 候选 flags：低置信词条来自 Rime 词典但没有任何真实词频，
 * 只保留召回，不应与有真实词频的词条争夺完全匹配层。 */
#define DURN_CANDIDATE_FLAG_LOW_CONFIDENCE 0x01u
#define DURN_CANDIDATE_FLAG_SCRIPT_SIMPLIFIED 0x02u
#define DURN_CANDIDATE_FLAG_SCRIPT_TRADITIONAL 0x04u
#define DURN_CANDIDATE_FLAG_SCRIPT_MIXED 0x08u
/* DP 组句里至少一个词段来自运行期注入的个人词条：整串组合代表用户自己的
 * 术语切分，会话层允许它排在只覆盖前缀的单字 / 前导词之前。 */
#define DURN_CANDIDATE_FLAG_PERSONAL_COMPOSITION 0x10u
/* 运行期注入的用户词条（个人词典 / 显式快捷码）：近键纠错不得越过。 */
#define DURN_CANDIDATE_FLAG_USER_SUPPLIED 0x20u

/* DDB 词条简繁属性（record flags bit4-5）。运行期按当前输出模式给
 * 相反属性的词典词条降权；tier0 自定义词与用户注入词不受影响。 */
enum {
    DURN_SCRIPT_NEUTRAL = 0,
    DURN_SCRIPT_SIMPLIFIED = 1,
    DURN_SCRIPT_TRADITIONAL = 2,
    DURN_SCRIPT_MIXED = 3
};

typedef struct {
    char word[DURN_MAX_WORD];
    char reading[DURN_MAX_READING];
    char abbrev[DURN_MAX_ABBREV];
    double score;
    double elapsed_us;
    uint32_t frequency;
    int type;
    int strategy;
    uint32_t flags;
} durn_candidate_t;

typedef struct durn_engine durn_engine_t;

/* 载入预编译词典；失败返回 NULL，可用 durn_engine_last_error() 查看原因。 */
durn_engine_t *durn_engine_create(const char *dict_path);
/*
 * 直接从已打开的只读 fd 的 [offset, offset+length) 区段 mmap 载入词典
 * （Android AssetManager.openFd 的未压缩 asset），省掉 30MB 级复制。
 * fd 仍归调用方所有，引擎不关闭它。索引延迟到首次查询时构建。
 */
durn_engine_t *durn_engine_create_from_fd(int fd, int64_t offset, int64_t length);
void durn_engine_destroy(durn_engine_t *engine);
const char *durn_engine_last_error(void);
const char *durn_engine_version(void);

int durn_engine_entry_count(durn_engine_t *engine);
/*
 * 词库分类计数（用于设置页展示真实构成，不估算）：
 *   total    内置词条总数（不含运行期注入的用户词条）
 *   chinese  中文单字/词条
 *   english  ASCII 英文词条
 *   phrase   短语
 *   sentence 自语料整句（诗词 / 名言 / 歇后语）
 *   user     运行期注入的用户词条（个性化 + 自定义）
 * 四类内置计数互斥，便于直接相加核对。
 */
void durn_engine_entry_counts(durn_engine_t *engine,
                              int64_t *total, int64_t *chinese, int64_t *english,
                              int64_t *phrase, int64_t *sentence, int64_t *user);
const char *durn_engine_status(durn_engine_t *engine);

/* 注入个人词库 / 短语 / Prompt 词条；abbrev 传 NULL 时按音节首字母自动生成。 */
int durn_engine_add_entry(durn_engine_t *engine,
                          const char *word,
                          const char *reading,
                          const char *abbrev,
                          uint32_t frequency,
                          int type);

/* 批量注入个人词库 / 短语（一次调用注入 count 条）；abbrevs/frequencies/types 可为 NULL。 */
int durn_engine_add_entries(durn_engine_t *engine,
                            const char *const *words,
                            const char *const *readings,
                            const char *const *abbrevs,
                            const uint32_t *frequencies,
                            const int *types,
                            int count);
void durn_engine_clear_user_entries(durn_engine_t *engine);

/* 查询候选；返回实际写入数量。out 至少容纳 limit 个 durn_candidate_t。 */
int durn_engine_query(durn_engine_t *engine,
                      const char *input,
                      durn_candidate_t *out,
                      int limit);

/* 用户选词反馈：提升该词的动态词频。 */
void durn_engine_learn(durn_engine_t *engine, const char *word);
/* 隐式负反馈：弱化该词（上屏后立刻删除 / 改选）。未学习过的词不受影响。 */
void durn_engine_penalize(durn_engine_t *engine, const char *word);
/* 全局词频先验的缩放 [0,1]；0 表示不影响排序。默认 0.382（降级为弱先验）。 */
void durn_engine_set_learn_scale(durn_engine_t *engine, double scale);
/* 当前输出脚本：DURN_SCRIPT_SIMPLIFIED / DURN_SCRIPT_TRADITIONAL。
 * 简体模式下繁体/混排词条降权，繁体模式下简体/混排词条降权；只影响
 * 词典词条排序，不删除召回，也不压制 tier0 自定义词与用户注入词。 */
void durn_engine_set_output_script(durn_engine_t *engine, int script);
int durn_engine_load_user_freq(durn_engine_t *engine, const char *path);
int durn_engine_save_user_freq(durn_engine_t *engine, const char *path);

/* 音节切分自检：输出 "ni hao|ni h ao|..." 形式的候选切法。 */
int durn_engine_split(const char *input, char *out, int out_size);

/* 性能自检：对同一输入重复查询，返回 avg / p50 / p95（微秒）。 */
int durn_engine_bench(durn_engine_t *engine,
                      const char *input,
                      int iterations,
                      double *avg_us,
                      double *p50_us,
                      double *p95_us);

#ifdef __cplusplus
}
#endif
#endif /* DURN_ENGINE_C_H */
