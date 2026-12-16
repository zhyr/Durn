import Foundation
import DurnProtocol

// MARK: - 权限与形态

/// 插件权限分级。对应设计文档 14.2 的 L0–L6，插件必须声明自己的权限，
/// 未获用户显式授权的能力不得在输入进程里自动启动。
public enum DurnPluginPermission: String, Codable, CaseIterable, Equatable {
    case none
    case clipboardRead
    case microphone
    case screenCapture
    case localNetwork
    case bluetooth
    case remoteModel
    case agentExecution

    public var displayName: String {
        switch self {
        case .none: return "无"
        case .clipboardRead: return "读取剪贴板"
        case .microphone: return "麦克风"
        case .screenCapture: return "屏幕录制"
        case .localNetwork: return "本地网络"
        case .bluetooth: return "蓝牙"
        case .remoteModel: return "联网模型"
        case .agentExecution: return "自动执行"
        }
    }
}

/// 插件当前交付形态。未实现的能力一律标为 planned，不做「开关假装生效」。
public enum DurnPluginAvailability: String, Codable, CaseIterable, Equatable {
    case available
    case requiresSetup
    case planned

    public var displayName: String {
        switch self {
        case .available: return "已可用"
        case .requiresSetup: return "需授权"
        case .planned: return "规划中"
        }
    }
}

public struct DurnPluginDescriptor: Codable, Equatable {
    public var id: String
    public var name: String
    public var summary: String
    public var phase: String
    public var permission: DurnPluginPermission
    public var availability: DurnPluginAvailability
    /// 该插件负责的召回 Provider；禁用插件时这些 Provider 不参与候选。
    public var providerIDs: [String]
    public var defaultEnabled: Bool
    /// 触发方式 / 入口说明，展示在偏好设置里，避免「有开关没入口」。
    public var entryHint: String

    public init(
        id: String,
        name: String,
        summary: String,
        phase: String,
        permission: DurnPluginPermission,
        availability: DurnPluginAvailability,
        providerIDs: [String] = [],
        defaultEnabled: Bool = false,
        entryHint: String = ""
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.phase = phase
        self.permission = permission
        self.availability = availability
        self.providerIDs = providerIDs
        self.defaultEnabled = defaultEnabled
        self.entryHint = entryHint
    }
}

// MARK: - 内置插件清单

/// readme 点名的能力全部登记为插件形态。
/// 依据：设计文档 10.2 CandidateProvider 挂载点、10.5 ActionHandler、
/// 21 Phase 5「插件具有独立权限定义」。
public enum DurnBuiltInPlugins {
    public static let all: [DurnPluginDescriptor] = [
        DurnPluginDescriptor(
            id: DurnWubiProviderIDs.pluginID, name: "五笔单键简码",
            summary: "输入单个字母，给出对应的常用字，按空格或数字上屏。",
            phase: "本轮交付", permission: .none, availability: .available,
            providerIDs: [DurnWubiProviderIDs.singleKey], defaultEnabled: true,
            entryHint: "输入单个字母即出现简码候选，如 g → 一；不新增五笔输入模式，拼音召回不受影响"),
        DurnPluginDescriptor(
            id: "phraseLibrary", name: "常用语 / 短语与句子",
            summary: "输入快捷码，展开你保存的常用短语和完整句子。",
            phase: "V1.0", permission: .none, availability: .available,
            providerIDs: ["phrase.personal"], defaultEnabled: true,
            entryHint: "输入快捷码 → 竖向候选；数据管理页可增删改"),
        DurnPluginDescriptor(
            id: "promptLibrary", name: "AI 提示词",
            summary: "输入触发词，召回你保存的 AI 提示词，预览后再上屏。",
            phase: "V1.0", permission: .none, availability: .available,
            providerIDs: ["prompt.library"], defaultEnabled: true,
            entryHint: "输入 fy / code 等触发词；详情区预览后显式上屏"),
        DurnPluginDescriptor(
            id: "vocabularyLearning", name: "学单词模式 / 边写边译",
            summary: "输入中文时，在右侧显示英文释义、例句和扩展词句。",
            phase: "V1.0 本地词表", permission: .none, availability: .available,
            defaultEnabled: true,
            entryHint: "智能与个性化页开启「学单词模式」；词表为内置 + 自定义 JSON"),
        DurnPluginDescriptor(
            id: "programmingAssist", name: "编程优化",
            summary: "输入命令、网址或邮箱的前几个字符，直接补全整条内容。",
            phase: "本轮交付", permission: .none, availability: .available,
            providerIDs: DurnTextAssistProviderIDs.all,
            defaultEnabled: false,
            entryHint: "偏好设置 → 插件 → 编程优化；启用后输入 git / gst / rye@ / www. 即出现候选，选中一次上屏完整文本。菜单「编程优化…」可查看数据集、试输入与已学特征"),
        DurnPluginDescriptor(
            id: "dataImport", name: "词库导入与重新部署",
            summary: "导入自己的词库并立即生效，出错可以回滚。",
            phase: "V1.0", permission: .none, availability: .available,
            defaultEnabled: true,
            entryHint: "偏好设置 → 数据管理 → 导入并部署 / 回滚上一版本"),
        DurnPluginDescriptor(
            id: "sync", name: "本地跨设备同步",
            summary: "在同一局域网内的设备之间同步数据，接收前需要双方确认。",
            phase: "本轮交付", permission: .localNetwork, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "偏好设置 → 设备与同步；需双方确认串码后才会传输"),
        DurnPluginDescriptor(
            id: "clipboard", name: "剪贴板同步与召回",
            summary: "保存剪贴板历史，可以再次上屏或发送到已配对的设备。",
            phase: "本轮交付", permission: .clipboardRead, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "菜单 → 剪贴板历史…；窗口内可复制 / 上屏 / 发送到已配对设备，开关真实控制 SyncState.enabled"),
        DurnPluginDescriptor(
            id: "airTransfer", name: "隔空传送",
            summary: "在本机网络内把文字发送到已配对的设备。",
            phase: "本轮交付", permission: .localNetwork, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "菜单 → 隔空传送…；界面 1 看设备与功能，界面 2 生成/输入连接码；开关真实控制 SyncState.enabled"),
        DurnPluginDescriptor(
            id: "voiceInput", name: "语音输入",
            summary: "说完就写进光标处，不用先建笔记。",
            phase: "本轮交付", permission: .microphone, availability: .requiresSetup,
            defaultEnabled: true,
            entryHint: "菜单或 ⌃⌥V：按一次开始听，说完再按一次上屏；Esc 取消。每次听写在录音笔里留一条记录"),
        DurnPluginDescriptor(
            id: "aiRecorder", name: "AI 录音笔",
            summary: "录制会议或语音，并在本机转写成中文笔记。",
            phase: "本轮交付", permission: .microphone, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "菜单 → 录音笔…；界面 1 真实检测权限 / 设备 / 本机转写模型，音频与文本只存本机"),
        DurnPluginDescriptor(
            id: "aiAssistant", name: "AI 助手与文本改写",
            summary: "把选中或输入的文字交给 AI 改写、总结或扩写，结果先展示再复制。",
            phase: "本轮交付", permission: .remoteModel, availability: .requiresSetup,
            providerIDs: [], defaultEnabled: false,
            entryHint: "菜单 → AI 助手改写…；发送前完整展示内容，未配置模型时明确报错"),
        DurnPluginDescriptor(
            id: "promptExecution", name: "Prompt 执行 / Agent 调用",
            summary: "按提示词执行任务，执行前必须确认，结果只在本机展示。",
            phase: "本轮交付", permission: .agentExecution, availability: .requiresSetup,
            providerIDs: [], defaultEnabled: false,
            entryHint: "菜单 → Prompt 执行…；每次执行前弹出确认，上屏 Prompt 不等于执行 Prompt"),
        DurnPluginDescriptor(
            id: "semanticRecall", name: "本地向量语义召回",
            summary: "按语义查找保存过的提示词、短语与词典条目，完全本机。",
            phase: "本轮交付", permission: .none, availability: .available,
            providerIDs: [], defaultEnabled: true,
            entryHint: "菜单 → 语义召回…；IDF 加权二元组余弦检索，不联网、不加载模型"),
        DurnPluginDescriptor(
            id: "pluginEcosystem", name: "第三方插件与 Agent Connector",
            summary: "从本机目录加载声明式插件包（提示词包 / 连接器），不执行任意代码。",
            phase: "本轮交付", permission: .none, availability: .available,
            providerIDs: [], defaultEnabled: true,
            entryHint: "菜单 → 第三方插件…；安装目录 ~/Library/Application Support/Durn/plugins"),
        DurnPluginDescriptor(
            id: "translation", name: "边写边译",
            summary: "输入中文时，为前几条候选追加本机词表的英文候选。",
            phase: "V1.0 本机词表", permission: .none, availability: .available,
            providerIDs: ["translation.inline"], defaultEnabled: false,
            entryHint: "偏好设置 → 插件 → 边写边译；本机 CC-CEDICT 词表，不联网、不编造英文"),
        DurnPluginDescriptor(
            id: "screenshot", name: "截图与标注",
            summary: "截图并标注，图片只保存在本机。",
            phase: "Phase 3", permission: .screenCapture, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "菜单 → 截图；权限归 Durn 输入进程，不另起 helper、不上传内容"),
        DurnPluginDescriptor(
            id: "screenRecording", name: "录屏",
            summary: "录制屏幕并保存到本机，可选录入麦克风。",
            phase: "Phase 3", permission: .screenCapture, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "菜单 → 录屏… → 开始 / 停止录屏；可选麦克风"),
    ]

    public static func descriptor(id: String) -> DurnPluginDescriptor? {
        all.first { $0.id == id }
    }
}

// MARK: - 注册表

public enum DurnPluginActions {
    /// 插件启用状态真实变化（含 runtimeState 适配器）。宿主监听后必须真正启动/停止运行时。
    public static let didChangeEnabledNotification =
        Notification.Name("com.durn.plugin.didChangeEnabled")
    public static let pluginIDKey = "pluginID"
    public static let enabledKey = "enabled"
}

/// 部分插件的真实开关不在偏好文件里（例如本地同步由 DurnSync 的 SyncState.enabled 控制）。
/// 宿主注入这个适配器后，注册表就不再把状态写进 roadmapFeatures 假装生效。
/// 返回 nil / false 表示该插件仍由 roadmapFeatures 管理。
public protocol DurnPluginRuntimeState: AnyObject {
    func runtimeIsEnabled(_ id: String) -> Bool?
    @discardableResult
    func runtimeSetEnabled(_ id: String, _ enabled: Bool) -> Bool
}

/// 插件开关默认复用 DurnSettings.roadmapFeatures，与偏好设置共用同一份存储，
/// 保存时会广播 config.changed（DurnSettingsStore.didChangeNotification）。
/// 有 runtimeState 的插件优先走真实运行状态，避免「点了开关什么都没发生」。
public final class DurnPluginRegistry {
    private let store: DurnSettingsStore
    /// 必须强引用：宿主通常直接注入一个临时构造的适配器，
    /// weak 会让它在赋值后立刻释放，插件开关又退回「只写偏好标志位」的假实现。
    /// 适配器只持有 SyncStore，不反向持有注册表，不存在循环引用。
    public var runtimeState: DurnPluginRuntimeState?

    public init(store: DurnSettingsStore = DurnSettingsStore()) {
        self.store = store
    }

    public var descriptors: [DurnPluginDescriptor] { DurnBuiltInPlugins.all }

    public func isEnabled(_ id: String, settings: DurnSettings? = nil) -> Bool {
        guard let descriptor = DurnBuiltInPlugins.descriptor(id: id) else { return false }
        if let real = runtimeState?.runtimeIsEnabled(id) { return real }
        let value = settings ?? store.load()
        return value.roadmapFeatures[id] ?? descriptor.defaultEnabled
    }

    /// 规划中的能力不允许被打开：开关在 UI 上禁用，此处再兜一次底。
    public func setEnabled(_ id: String, _ enabled: Bool) {
        guard let descriptor = DurnBuiltInPlugins.descriptor(id: id),
              descriptor.availability != .planned else { return }
        if runtimeState?.runtimeSetEnabled(id, enabled) == true {
            postEnabledChange(id: id, enabled: enabled)
            return
        }
        var value = store.load()
        value.roadmapFeatures[id] = enabled
        store.save(value)
        postEnabledChange(id: id, enabled: enabled)
    }

    private func postEnabledChange(id: String, enabled: Bool) {
        NotificationCenter.default.post(
            name: DurnPluginActions.didChangeEnabledNotification,
            object: nil,
            userInfo: [DurnPluginActions.pluginIDKey: id,
                       DurnPluginActions.enabledKey: enabled])
    }

    /// 计算最终允许参与召回的 Provider 集合。
    /// 用户在「数据源」页的显式开关优先；插件被禁用时再移除该插件负责的 Provider。
    /// 没有插件归属的引擎（rime / pinyin.fallback / english.offline）永远保留，
    /// 保证任何插件配置都不会让基础中文输入失效。
    public func enabledProviderIDs(from settings: DurnSettings) -> Set<String> {
        // 插件开关的权威来源是注册表自己的 store（setEnabled 写入处），而不是
        // 调用方手里的 settings 快照：设置窗口关闭插件后，控制器可能仍持有
        // 通知到达前的旧配置，用快照会让「关闭」看起来生效却仍在召回。
        // 引擎类开关仍以传入 settings 为准，保证会话配置不被意外覆盖。
        let pluginSettings = store.load()
        var allowed = settings.enabledProviderIDs
        for descriptor in DurnBuiltInPlugins.all where !descriptor.providerIDs.isEmpty {
            guard !isEnabled(descriptor.id, settings: pluginSettings) else { continue }
            allowed.subtract(descriptor.providerIDs)
        }
        return allowed
    }

    public struct StatusLine: Equatable {
        public var id: String
        public var name: String
        public var enabled: Bool
        public var availability: DurnPluginAvailability
        public var permission: DurnPluginPermission
    }

    public func statusLines(settings: DurnSettings? = nil) -> [StatusLine] {
        let value = settings ?? store.load()
        return DurnBuiltInPlugins.all.map {
            StatusLine(id: $0.id, name: $0.name,
                       enabled: isEnabled($0.id, settings: value),
                       availability: $0.availability, permission: $0.permission)
        }
    }
}
