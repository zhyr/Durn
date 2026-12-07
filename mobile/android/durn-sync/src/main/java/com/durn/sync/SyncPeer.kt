package com.durn.sync

/**
 * 与桌面端 `Sources/DurnSync/LANTransport.swift` 中 `SyncPeer` 对齐的对等设备描述。
 *
 * model 保留 Bonjour TXT `m` 字段的原始硬件型号字符串（桌面端会再经
 * `DeviceModel.resolve(identifier:)` 映射为展示名），由 UI 层决定如何展示，
 * 保持协议层跨端一致、不把展示逻辑塞进传输层。
 */
data class SyncPeer(
    val key: String,
    val deviceID: String,
    val name: String,
    val channel: String,
    /** host:port */
    val endpoint: String,
    val model: String? = null,
    val pairDigest: String? = null,
) {
    /** 与桌面端 `SyncPeer.displayName` 对齐：有型号则「名称 · 型号」，否则只名称。 */
    val displayName: String
        get() = model?.let { "$name · $it" } ?: name
}
