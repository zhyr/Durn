#include "DurnRimeC.h"
#include "rime_api.h"

#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

// 稳定的 C 边界：只在此文件内接触 rime_api.h 的私有结构。
// 头文件与运行库必须同版本（内置 1.8.5，对应 Squirrel 0.16.2 自带的 librime.1.dylib）。

static RimeApi* g_api = NULL;
static void* g_handle = NULL;
static char g_error[256];

static void durn_set_error(const char* message) {
  if (!message) {
    message = "";
  }
  snprintf(g_error, sizeof(g_error), "%s", message);
}

static void durn_copy(char* destination, size_t size, const char* source) {
  if (!destination || size == 0) {
    return;
  }
  snprintf(destination, size, "%s", source ? source : "");
}

static int durn_keycode(const char* key) {
  if (!key || !key[0]) {
    return -1;
  }
  if (key[1] == '\0') {
    unsigned char c = (unsigned char)key[0];
    if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) {
      return c;
    }
    if (c == ' ') {
      return 0x20;
    }
  }
  if (strcmp(key, "space") == 0) return 0x20;
  if (strcmp(key, "return") == 0 || strcmp(key, "enter") == 0) return 0xFF0D;
  if (strcmp(key, "escape") == 0) return 0xFF1B;
  if (strcmp(key, "backspace") == 0 || strcmp(key, "delete") == 0) return 0xFF08;
  if (strcmp(key, "tab") == 0) return 0xFF09;
  if (strcmp(key, "up") == 0) return 0xFF52;
  if (strcmp(key, "down") == 0) return 0xFF54;
  if (strcmp(key, "left") == 0) return 0xFF51;
  if (strcmp(key, "right") == 0) return 0xFF53;
  return -1;
}

int durn_rime_open(const char* library_path,
                   const char* shared_data_dir,
                   const char* user_data_dir,
                   const char* app_name) {
  if (g_api) {
    return 0;
  }
  if (!library_path || !library_path[0]) {
    durn_set_error("librime 路径为空");
    return -1;
  }
  if (!shared_data_dir || !shared_data_dir[0]) {
    durn_set_error("Rime shared data 目录为空");
    return -2;
  }
  if (!user_data_dir || !user_data_dir[0]) {
    durn_set_error("Rime user data 目录为空");
    return -3;
  }

  void* handle = dlopen(library_path, RTLD_LAZY | RTLD_LOCAL);
  if (!handle) {
    durn_set_error(dlerror());
    return -4;
  }

  typedef RimeApi* (*DurnGetApiFn)(void);
  DurnGetApiFn get_api = (DurnGetApiFn)dlsym(handle, "rime_get_api");
  if (!get_api) {
    durn_set_error("librime 缺少 rime_get_api 符号");
    dlclose(handle);
    return -5;
  }
  RimeApi* api = get_api();
  if (!api) {
    durn_set_error("rime_get_api 返回空指针");
    dlclose(handle);
    return -6;
  }

  RIME_STRUCT(RimeTraits, traits);
  traits.shared_data_dir = shared_data_dir;
  traits.user_data_dir = user_data_dir;
  traits.distribution_name = "Durn";
  traits.distribution_code_name = "durn";
  traits.distribution_version = "0.1.0";
  traits.app_name = (app_name && app_name[0]) ? app_name : "rime.durn";

  api->setup(&traits);
  // 1.8.5 的 RimeSetup 只初始化 deployer 与日志，必须再调用 RimeInitialize
  // 才会加载模块并启动 Service；否则 create_session 恒定返回 0。
  api->initialize(&traits);

  g_api = api;
  g_handle = handle;
  g_error[0] = '\0';
  return 0;
}

int durn_rime_available(void) {
  return g_api != NULL;
}

const char* durn_rime_last_error(void) {
  return g_error;
}

uint64_t durn_rime_create_session(void) {
  if (!g_api) {
    durn_set_error("Rime 尚未初始化");
    return 0;
  }
  RimeSessionId session_id = g_api->create_session();
  if (!session_id) {
    durn_set_error("create_session 返回 0");
    return 0;
  }
  return (uint64_t)session_id;
}

int durn_rime_select_schema(uint64_t session_id, const char* schema_id) {
  if (!g_api || !session_id || !schema_id) {
    return -1;
  }
  return g_api->select_schema((RimeSessionId)session_id, schema_id) ? 1 : 0;
}

int durn_rime_process_key(uint64_t session_id, const char* key, int modifiers) {
  if (!g_api || !session_id) {
    return -1;
  }
  int keycode = durn_keycode(key);
  if (keycode < 0) {
    return -1;
  }
  int mask = 0;
  if (modifiers & DURN_RIME_SHIFT) mask |= (1 << 0);
  if (modifiers & DURN_RIME_LOCK) mask |= (1 << 1);
  if (modifiers & DURN_RIME_CONTROL) mask |= (1 << 2);
  if (modifiers & DURN_RIME_ALT) mask |= (1 << 3);
  return g_api->process_key((RimeSessionId)session_id, keycode, mask) ? 1 : 0;
}

void durn_rime_clear_composition(uint64_t session_id) {
  if (!g_api || !session_id) {
    return;
  }
  if (g_api->clear_composition) {
    g_api->clear_composition((RimeSessionId)session_id);
  }
}

int durn_rime_get_context(uint64_t session_id,
                          char* composition,
                          size_t composition_size,
                          durn_rime_candidate_t* candidates,
                          int max_candidates,
                          int* page_no,
                          int* highlighted_index,
                          int* candidate_count) {
  if (!g_api || !session_id) {
    return -1;
  }

  RIME_STRUCT(RimeContext, context);
  if (!g_api->get_context((RimeSessionId)session_id, &context)) {
    return 0;
  }

  durn_copy(composition, composition_size, context.composition.preedit);
  if (page_no) {
    *page_no = context.menu.page_no;
  }
  if (highlighted_index) {
    *highlighted_index = context.menu.highlighted_candidate_index;
  }

  int count = context.menu.num_candidates;
  if (count < 0) {
    count = 0;
  }
  if (count > max_candidates) {
    count = max_candidates;
  }
  if (candidates) {
    for (int index = 0; index < count; ++index) {
      const RimeCandidate* item = &context.menu.candidates[index];
      durn_copy(candidates[index].text, sizeof(candidates[index].text), item->text);
      durn_copy(candidates[index].comment, sizeof(candidates[index].comment), item->comment);
    }
  }
  if (candidate_count) {
    *candidate_count = count;
  }

  g_api->free_context(&context);
  return 1;
}

int durn_rime_get_commit(uint64_t session_id, char* text, size_t text_size) {
  if (!g_api || !session_id) {
    return -1;
  }
  RIME_STRUCT(RimeCommit, commit);
  if (!g_api->get_commit((RimeSessionId)session_id, &commit)) {
    return 0;
  }
  durn_copy(text, text_size, commit.text);
  g_api->free_commit(&commit);
  return 1;
}

void durn_rime_destroy_session(uint64_t session_id) {
  if (!g_api || !session_id) {
    return;
  }
  g_api->destroy_session((RimeSessionId)session_id);
}

void durn_rime_close(void) {
  if (!g_api) {
    return;
  }
  if (g_api->cleanup_all_sessions) {
    g_api->cleanup_all_sessions();
  }
  if (g_api->finalize) {
    g_api->finalize();
  }
  if (g_handle) {
    dlclose(g_handle);
  }
  g_api = NULL;
  g_handle = NULL;
}
