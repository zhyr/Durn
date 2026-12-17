package com.durn.sync

/**
 * 自动同步闸门：保证「一条连接只自动同步一次」。
 *
 * 连接的标识是 `deviceID + endpoint`。设备掉线/换端口后重新出现视为新连接，
 * 会再放行一次；同一条连接内无论 discovery 回调重复多少次、定时器跑多少轮，
 * 都不会重复发送，因此接收端不会反复弹「接收确认」。
 *
 * 纯 JVM 实现，便于单测覆盖；调用方需保证单线程访问。
 */
class AutoSyncGate {

    /** 已成功自动同步过的连接：deviceID → endpoint。 */
    private val sent = HashMap<String, String>()

    /** 正在发送中的设备，避免 discovery 连续回调造成并发重复。 */
    private val inFlight = HashSet<String>()

    /**
     * 根据当前在线端点淘汰已断开/换端点的记录，让重连可以再次同步。
     * @param onlineEndpoints 在线已配对设备的 deviceID → endpoint
     */
    fun updateOnline(onlineEndpoints: Map<String, String>) {
        sent.keys.retainAll { deviceID -> onlineEndpoints[deviceID] == sent[deviceID] }
        // in-flight 不随掉线清理：若发送尚未返回就重连，避免同一设备并发发两份。
        // 发送回调一定会 finish() 清理。
    }

    /**
     * 开始一轮自动同步：返回本次应发送的设备 ID，并原子标记为 in-flight。
     * 同一连接已成功同步过、或上一次发送尚未结束时不会返回。
     */
    fun begin(onlineEndpoints: Map<String, String>): List<String> {
        updateOnline(onlineEndpoints)
        val ids = onlineEndpoints
            .filter { (deviceID, endpoint) -> sent[deviceID] != endpoint && !inFlight.contains(deviceID) }
            .keys
            .toList()
        ids.forEach { inFlight.add(it) }
        return ids
    }

    /** 发送结束：成功才记录为「本连接已同步」，失败允许后续重试。 */
    fun finish(deviceID: String, endpoint: String, delivered: Boolean) {
        inFlight.remove(deviceID)
        if (delivered) sent[deviceID] = endpoint
    }

    /** 撤销配对后清除该设备的记录：重新配对并连接时可以再次自动同步。 */
    fun forget(deviceID: String) {
        sent.remove(deviceID)
        inFlight.remove(deviceID)
    }

    /** 断开全部连接 / 关闭自动同步时清空。 */
    fun reset() {
        sent.clear()
        inFlight.clear()
    }
}

/**
 * 停止同步的原因。决定「是否清掉用户开启过同步的持久化意图」。
 *
 * 旧实现把两件事混成一个 `stop()`：页面 unmount 与用户主动关闭都调它，
 * 于是 App 一退到后台就把持久化开关写成 false，输入法服务（常驻）再也
 * 不会恢复广播——桌面端表现为「设备一直不在线」，而手机界面上同步看起来仍是开的。
 *
 * 纯 Kotlin、无 Android 依赖，便于 JVM 单测锁定语义。
 */
enum class SyncStopReason {
    /** 页面 / 进程释放运行时资源：用户意图不变，进程重建后仍应自动恢复。 */
    RuntimeReleased,

    /** 用户在界面上明确关闭同步：清掉持久化意图，重启后也不再自动拉起。 */
    UserDisabled;

    /** 只有用户主动关闭才清除持久化意图。 */
    val clearsPersistedIntent: Boolean
        get() = this == UserDisabled
}
