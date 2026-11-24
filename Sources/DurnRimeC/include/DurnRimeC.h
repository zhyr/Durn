#ifndef DURN_RIME_C_H
#define DURN_RIME_C_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// 仅暴露与 librime 私有结构解耦的稳定 C 边界。
// 结构体布局由内置的官方 rime_api.h（1.8.5）保证，Swift 层不接触 Rime 内部类型。

typedef struct durn_rime_candidate_t {
  char text[192];
  char comment[192];
} durn_rime_candidate_t;

enum {
  DURN_RIME_SHIFT = 1 << 0,
  DURN_RIME_LOCK = 1 << 1,
  DURN_RIME_CONTROL = 1 << 2,
  DURN_RIME_ALT = 1 << 3
};

// 打开动态库并完成 RimeSetup。成功返回 0，失败返回负数，详见 durn_rime_last_error()。
int durn_rime_open(const char* library_path,
                   const char* shared_data_dir,
                   const char* user_data_dir,
                   const char* app_name);

int durn_rime_available(void);
const char* durn_rime_last_error(void);

uint64_t durn_rime_create_session(void);
int durn_rime_select_schema(uint64_t session_id, const char* schema_id);
// key 使用 Durn 的按键名（字母、数字、space/return/escape/backspace/tab/up/down/left/right）。
// 返回 1 表示 Rime 消费该键，0 表示未消费，负数为错误。
int durn_rime_process_key(uint64_t session_id, const char* key, int modifiers);
// 清空当前会话的组合文本，保留会话本身。
void durn_rime_clear_composition(uint64_t session_id);

// 返回 1 表示拿到了上下文，0 表示无上下文，负数为错误。
int durn_rime_get_context(uint64_t session_id,
                          char* composition,
                          size_t composition_size,
                          durn_rime_candidate_t* candidates,
                          int max_candidates,
                          int* page_no,
                          int* highlighted_index,
                          int* candidate_count);

// 返回 1 表示拿到上屏文本，0 表示无上屏。
int durn_rime_get_commit(uint64_t session_id, char* text, size_t text_size);

void durn_rime_destroy_session(uint64_t session_id);
void durn_rime_close(void);

#ifdef __cplusplus
}
#endif

#endif
