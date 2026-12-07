package com.durn.sync

/**
 * 把 Bonjour/NSD 的 TXT 记录解析为 [SyncPeer]，逻辑与桌面端
 * `LANTransport.netServiceDidResolveAddress` 逐字段对齐：
 *  - `id` → peerID（缺失回退到服务名；空串保留，与 Swift `??` 语义一致）
 *  - `n`  → name（缺失回退到服务名）
 *  - `m`  → model（空串视为 null）
 *  - `d`  → pairDigest（空串视为 null）
 *  - `v`  → 协议版本号，读取侧忽略（桌面端亦如此，仅发布时写入）
 *
 * 该函数为纯函数、零 android.* 依赖，可在 JVM 单元测试里直接验证与桌面的一致性；
 * 运行时的发现 / 解析回调由 [NsdDiscovery] 负责。
 */
internal fun parseTxtPeer(
    serviceName: String,
    host: String,
    port: Int,
    attributes: Map<String, ByteArray>,
): SyncPeer {
    fun raw(key: String): String? = attributes[key]?.toString(Charsets.UTF_8)
    fun nonEmpty(key: String): String? = raw(key)?.takeIf { it.isNotEmpty() }

    val peerID = raw("id") ?: serviceName
    val name = raw("n") ?: serviceName
    val model = nonEmpty("m")
    val digest = nonEmpty("d")

    return SyncPeer(
        key = "lan|$peerID",
        deviceID = peerID,
        name = name,
        channel = SyncChannels.LAN,
        endpoint = "$host:$port",
        model = model,
        pairDigest = digest,
    )
}
