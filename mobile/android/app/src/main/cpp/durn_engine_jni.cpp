// DurnEngineC 的 JNI 封装：把桌面端同一份 C++17 输入内核暴露给 Kotlin IME。
#include <jni.h>

#include <cstdio>
#include <string>

#include "DurnEngineC.h"

namespace {

jstring newString(JNIEnv *env, const char *value) {
    return env->NewStringUTF(value == nullptr ? "" : value);
}

}  // namespace

extern "C" {

JNIEXPORT jlong JNICALL
Java_com_durn_mobile_ime_DurnEngineBridge_nativeCreate(JNIEnv *env, jobject /*thiz*/,
                                                       jstring path) {
    if (path == nullptr) return 0;
    const char *chars = env->GetStringUTFChars(path, nullptr);
    durn_engine_t *engine = durn_engine_create(chars);
    env->ReleaseStringUTFChars(path, chars);
    return reinterpret_cast<jlong>(engine);
}

JNIEXPORT void JNICALL
Java_com_durn_mobile_ime_DurnEngineBridge_nativeDestroy(JNIEnv * /*env*/, jobject /*thiz*/,
                                                        jlong handle) {
    if (handle != 0) durn_engine_destroy(reinterpret_cast<durn_engine_t *>(handle));
}

JNIEXPORT jstring JNICALL
Java_com_durn_mobile_ime_DurnEngineBridge_nativeLastError(JNIEnv *env, jobject /*thiz*/) {
    return newString(env, durn_engine_last_error());
}

JNIEXPORT jint JNICALL
Java_com_durn_mobile_ime_DurnEngineBridge_nativeEntryCount(JNIEnv * /*env*/, jobject /*thiz*/,
                                                           jlong handle) {
    if (handle == 0) return 0;
    return durn_engine_entry_count(reinterpret_cast<durn_engine_t *>(handle));
}

/** 返回 String[n][6]：word / reading / type / strategy / score / frequency。 */
JNIEXPORT jobjectArray JNICALL
Java_com_durn_mobile_ime_DurnEngineBridge_nativeQuery(JNIEnv *env, jobject /*thiz*/,
                                                      jlong handle, jstring input, jint limit) {
    if (handle == 0 || input == nullptr) return nullptr;
    const char *chars = env->GetStringUTFChars(input, nullptr);
    int capped = limit < 1 ? 1 : (limit > 32 ? 32 : limit);
    durn_candidate_t out[32];
    int count = durn_engine_query(reinterpret_cast<durn_engine_t *>(handle), chars, out, capped);
    env->ReleaseStringUTFChars(input, chars);

    jclass stringClass = env->FindClass("java/lang/String");
    jclass rowClass = env->FindClass("[Ljava/lang/String;");
    jobjectArray rows = env->NewObjectArray(count, rowClass, nullptr);
    for (int i = 0; i < count; ++i) {
        jobjectArray row = env->NewObjectArray(6, stringClass, nullptr);
        char score[32];
        std::snprintf(score, sizeof(score), "%.4f", out[i].score);
        char type[16];
        std::snprintf(type, sizeof(type), "%d", out[i].type);
        char strategy[16];
        std::snprintf(strategy, sizeof(strategy), "%d", out[i].strategy);
        char frequency[16];
        std::snprintf(frequency, sizeof(frequency), "%u", out[i].frequency);
        env->SetObjectArrayElement(row, 0, newString(env, out[i].word));
        env->SetObjectArrayElement(row, 1, newString(env, out[i].reading));
        env->SetObjectArrayElement(row, 2, newString(env, type));
        env->SetObjectArrayElement(row, 3, newString(env, strategy));
        env->SetObjectArrayElement(row, 4, newString(env, score));
        env->SetObjectArrayElement(row, 5, newString(env, frequency));
        env->SetObjectArrayElement(rows, i, row);
    }
    return rows;
}

JNIEXPORT void JNICALL
Java_com_durn_mobile_ime_DurnEngineBridge_nativeLearn(JNIEnv *env, jobject /*thiz*/,
                                                      jlong handle, jstring word) {
    if (handle == 0 || word == nullptr) return;
    const char *chars = env->GetStringUTFChars(word, nullptr);
    durn_engine_learn(reinterpret_cast<durn_engine_t *>(handle), chars);
    env->ReleaseStringUTFChars(word, chars);
}

JNIEXPORT jint JNICALL
Java_com_durn_mobile_ime_DurnEngineBridge_nativeAddEntry(JNIEnv *env, jobject /*thiz*/,
                                                         jlong handle, jstring word,
                                                         jstring reading, jstring abbrev,
                                                         jint frequency, jint type) {
    if (handle == 0 || word == nullptr || reading == nullptr) return 0;
    const char *w = env->GetStringUTFChars(word, nullptr);
    const char *r = env->GetStringUTFChars(reading, nullptr);
    const char *a = abbrev == nullptr ? nullptr : env->GetStringUTFChars(abbrev, nullptr);
    int added = durn_engine_add_entry(reinterpret_cast<durn_engine_t *>(handle), w, r, a,
                                      static_cast<uint32_t>(frequency), type);
    env->ReleaseStringUTFChars(word, w);
    env->ReleaseStringUTFChars(reading, r);
    if (a != nullptr) env->ReleaseStringUTFChars(abbrev, a);
    return added;
}

JNIEXPORT void JNICALL
Java_com_durn_mobile_ime_DurnEngineBridge_nativeClearUserEntries(JNIEnv * /*env*/, jobject /*thiz*/,
                                                                 jlong handle) {
    if (handle != 0) durn_engine_clear_user_entries(reinterpret_cast<durn_engine_t *>(handle));
}

JNIEXPORT jint JNICALL
Java_com_durn_mobile_ime_DurnEngineBridge_nativeLoadUserFreq(JNIEnv *env, jobject /*thiz*/,
                                                             jlong handle, jstring path) {
    if (handle == 0 || path == nullptr) return 0;
    const char *chars = env->GetStringUTFChars(path, nullptr);
    int loaded = durn_engine_load_user_freq(reinterpret_cast<durn_engine_t *>(handle), chars);
    env->ReleaseStringUTFChars(path, chars);
    return loaded;
}

JNIEXPORT jint JNICALL
Java_com_durn_mobile_ime_DurnEngineBridge_nativeSaveUserFreq(JNIEnv *env, jobject /*thiz*/,
                                                             jlong handle, jstring path) {
    if (handle == 0 || path == nullptr) return 0;
    const char *chars = env->GetStringUTFChars(path, nullptr);
    int saved = durn_engine_save_user_freq(reinterpret_cast<durn_engine_t *>(handle), chars);
    env->ReleaseStringUTFChars(path, chars);
    return saved;
}

JNIEXPORT jstring JNICALL
Java_com_durn_mobile_ime_DurnEngineBridge_nativeSplit(JNIEnv *env, jobject /*thiz*/,
                                                      jstring input) {
    if (input == nullptr) return newString(env, "");
    const char *chars = env->GetStringUTFChars(input, nullptr);
    char buffer[4096];
    durn_engine_split(chars, buffer, static_cast<int>(sizeof(buffer)));
    env->ReleaseStringUTFChars(input, chars);
    return newString(env, buffer);
}

JNIEXPORT jstring JNICALL
Java_com_durn_mobile_ime_DurnEngineBridge_nativeVersion(JNIEnv *env, jobject /*thiz*/) {
    return newString(env, durn_engine_version());
}

}  // extern "C"
