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
        case .bluetooth: return "蓝牙 / 点对点"
        case .remoteModel: return "远程模型"
        case .agentExecution: return "Agent 执行"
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
        case .requiresSetup: return "需授权 / 配置"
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
            summary: "五笔 86 / 98 一级简码：输入单个字母给出对应常用字，空格或数字确认上屏；两版冲突时以 98 为准",
            phase: "本轮交付", permission: .none, availability: .available,
            providerIDs: [DurnWubiProviderIDs.singleKey], defaultEnabled: true,
            entryHint: "输入单个字母即出现简码候选，如 g → 一；不新增五笔输入模式，拼音召回不受影响"),
        DurnPluginDescriptor(
            id: "phraseLibrary", name: "常用语 / 短语与句子",
            summary: "快捷码召回词、短语和完整句子，数据存本地 SQLite",
            phase: "V1.0", permission: .none, availability: .available,
            providerIDs: ["phrase.personal"], defaultEnabled: true,
            entryHint: "输入快捷码 → 竖向候选；数据管理页可增删改"),
        DurnPluginDescriptor(
            id: "promptLibrary", name: "AI 提示词",
            summary: "触发词 / 关键词 / 模糊匹配召回个人 Prompt，上屏与执行严格区分",
            phase: "V1.0", permission: .none, availability: .available,
            providerIDs: ["prompt.library"], defaultEnabled: true,
            entryHint: "输入 fy / code 等触发词；详情区预览后显式上屏"),
        DurnPluginDescriptor(
            id: "vocabularyLearning", name: "学单词模式 / 边写边译",
            summary: "输入中文得到竖向候选，选中后右侧显示英文释义、例句与扩展词句",
            phase: "V1.0 本地词表", permission: .none, availability: .available,
            defaultEnabled: true,
            entryHint: "候选与扩展页开启「学单词模式」；词表为内置 + 自定义 JSON"),
        DurnPluginDescriptor(
            id: "programmingAssist", name: "编程优化",
            summary: "中英文输入状态下补全 CLI / Git / 运维指令、网址与邮箱；数据参考 base 与 Agus 的内置清单及行业实践，选中即整条上屏，输入过的邮箱域名自动计入个性化特征",
            phase: "本轮交付", permission: .none, availability: .available,
            providerIDs: DurnTextAssistProviderIDs.all,
            defaultEnabled: false,
            entryHint: "偏好设置 → 插件 → 编程优化；启用后输入 git / gst / rye@ / www. 即出现候选，选中一次上屏完整文本。菜单「编程优化…」可查看数据集、试输入与已学特征"),
        DurnPluginDescriptor(
            id: "dataImport", name: "词库导入与重新部署",
            summary: "JSON / CSV 导入、事务式部署、索引构建与回滚",
            phase: "V1.0", permission: .none, availability: .available,
            defaultEnabled: true,
            entryHint: "偏好设置 → 数据管理 → 导入并部署 / 回滚上一版本"),
        DurnPluginDescriptor(
            id: "sync", name: "本地跨设备同步",
            summary: "同一局域网 Bonjour + TCP、蓝牙点对点；设备串码识别，不经过云端",
            phase: "本轮交付", permission: .localNetwork, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "偏好设置 → 设备与同步；需双方确认串码后才会传输"),
        DurnPluginDescriptor(
            id: "clipboard", name: "剪贴板同步与召回",
            summary: "复用 Perch 剪贴板历史；采集需用户显式授权，发送走本地通道且需接收端确认",
            phase: "本轮交付", permission: .clipboardRead, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "菜单 → 剪贴板历史…；窗口内可复制 / 上屏 / 发送到已配对设备，开关真实控制 SyncState.enabled"),
        DurnPluginDescriptor(
            id: "airTransfer", name: "隔空传送",
            summary: "列出真实发现的协作设备与可用功能；6 位连接码 5 分钟内有效，配对需接收端人工确认",
            phase: "本轮交付", permission: .localNetwork, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "菜单 → 隔空传送…；界面 1 看设备与功能，界面 2 生成/输入连接码；开关真实控制 SyncState.enabled"),
        DurnPluginDescriptor(
            id: "voiceInput", name: "语音输入",
            summary: "composer 内整体切换语音输入；macOS 系统 ASR 优先，本机离线模型可插拔兜底，需麦克风/语音识别授权",
            phase: "本轮交付", permission: .microphone, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "菜单 → 语音输入；左栏实时转译、右栏本次会话累积结果，支持编辑/复制/发送/清空"),
        DurnPluginDescriptor(
            id: "aiRecorder", name: "AI 录音笔",
            summary: "本机录音与中文转写笔记；需麦克风与语音识别授权，AI 总结未接入模型",
            phase: "本轮交付", permission: .microphone, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "菜单 → 录音笔…；界面 1 真实检测权限 / 设备 / 本机转写模型，音频与文本只存本机"),
        DurnPluginDescriptor(
            id: "aiAssistant", name: "AI 助手与文本改写",
            summary: "远程模型请求需展示实际发送内容并获得用户授权",
            phase: "Phase 3", permission: .remoteModel, availability: .planned,
            defaultEnabled: false,
            entryHint: "不默认发送任何输入内容到远程模型"),
        DurnPluginDescriptor(
            id: "promptExecution", name: "Prompt 执行 / Agent 调用",
            summary: "Agent 执行必须展示任务与参数并获得明确确认",
            phase: "Phase 5", permission: .agentExecution, availability: .planned,
            defaultEnabled: false,
            entryHint: "上屏 Prompt 不等于执行 Prompt"),
        DurnPluginDescriptor(
            id: "semanticRecall", name: "本地向量语义召回",
            summary: "语义召回可关闭、不得阻塞基础输入，当前版本只保留接口",
            phase: "Phase 2", permission: .none, availability: .planned,
            defaultEnabled: false,
            entryHint: "数据源页的开关仅记录偏好，不会发起模型请求"),
        DurnPluginDescriptor(
            id: "pluginEcosystem", name: "第三方插件与 Agent Connector",
            summary: "自定义 Candidate Provider / Action Handler / 独立权限定义",
            phase: "Phase 5", permission: .agentExecution, availability: .planned,
            defaultEnabled: false,
            entryHint: "当前版本只提供统一插件注册表，未开放第三方加载"),
        DurnPluginDescriptor(
            id: "translation", name: "边写边译",
            summary: "在线翻译服务尚未接入；本地中英对照由「学单词模式」承担",
            phase: "Phase 2", permission: .remoteModel, availability: .planned,
            defaultEnabled: false,
            entryHint: "远程翻译需 L5 授权并展示发送内容"),
        DurnPluginDescriptor(
            id: "screenshot", name: "截图与标注",
            summary: "CGDisplayCreateImage 真抓屏、透明 overlay 区域选区、七种标注烧进像素；PNG 只存本机",
            phase: "Phase 3", permission: .screenCapture, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "菜单 → 截图 / 翻译 / 录屏…；权限归 Durn 输入进程，不另起 helper、不上传内容"),
        DurnPluginDescriptor(
            id: "screenRecording", name: "录屏",
            summary: "系统 /usr/sbin/screencapture -v 真录制，停止后校验 MOV 真实字节数；文件只存本机",
            phase: "Phase 3", permission: .screenCapture, availability: .requiresSetup,
            defaultEnabled: false,
            entryHint: "菜单 → 截图 / 翻译 / 录屏… → 开始 / 停止录屏；可选麦克风"),
    ]

    public static func descriptor(id: String) -> DurnPluginDescriptor? {
        all.first { $0.id == id }
    }
}

// MARK: - 注册表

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
        if runtimeState?.runtimeSetEnabled(id, enabled) == true { return }
        var value = store.load()
        value.roadmapFeatures[id] = enabled
        store.save(value)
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
