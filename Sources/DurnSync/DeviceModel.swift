import Darwin
import Foundation

/// 本机硬件型号：用来区分「同名的两台 Mac」。
///
/// 设备名（Computer Name）是用户可改的显示名，例如本机叫「ZYR’s 2022」，
/// 但它实际可能是 2021 款。隔空传送的识别、配对和列表都必须以
/// `hw.model`（Machine Model）为准，显示时再映射成带年份的市场名，
/// 否则两台都叫「MacBook Pro」的设备无法区分，用户看到的就是「识别错了」。
public struct DeviceModel: Codable, Equatable {
    /// 原始标识，例如 `MacBookPro18,1`。
    public var identifier: String
    /// 市场名，例如 `MacBook Pro (16-inch, 2021)`。
    public var marketingName: String
    /// 发布年份；未知时为 nil。
    public var year: Int?

    public init(identifier: String, marketingName: String, year: Int? = nil) {
        self.identifier = identifier
        self.marketingName = marketingName
        self.year = year
    }

    /// 展示用短名：市场名里已含年份时不重复追加。
    public var displayName: String {
        guard let year, !marketingName.contains("\(year)") else { return marketingName }
        return "\(marketingName)（\(year) 款）"
    }

    /// 当前进程所在 Mac 的真实型号。
    public static func current() -> DeviceModel {
        resolve(identifier: currentIdentifier())
    }

    /// 读取 `hw.model`。诊断可用 `DURN_HW_MODEL` 覆盖，仅用于测试映射表，
    /// 生产环境不设置该变量时始终读真实 sysctl。
    public static func currentIdentifier() -> String {
        if let override = ProcessInfo.processInfo.environment["DURN_HW_MODEL"],
           !override.isEmpty {
            return override
        }
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else {
            return "Mac"
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else {
            return "Mac"
        }
        return String(cString: buffer)
    }

    /// `hw.model` → 市场名 + 年份。未收录的机型如实回退为原始标识，不猜年份。
    public static func resolve(identifier raw: String) -> DeviceModel {
        let identifier = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty else {
            return DeviceModel(identifier: "Mac", marketingName: "Mac", year: nil)
        }
        if let known = table[identifier] {
            return DeviceModel(identifier: identifier,
                               marketingName: known.0, year: known.1)
        }
        return DeviceModel(identifier: identifier, marketingName: identifier, year: nil)
    }

    /// 常见 Mac 机型映射。同一代不同配置（M1 Pro / M1 Max）共享同一市场名。
    private static let table: [String: (String, Int)] = [
        // MacBook Pro（Apple Silicon）
        "MacBookPro18,1": ("MacBook Pro (16-inch, 2021)", 2021),
        "MacBookPro18,2": ("MacBook Pro (16-inch, 2021)", 2021),
        "MacBookPro18,3": ("MacBook Pro (14-inch, 2021)", 2021),
        "MacBookPro18,4": ("MacBook Pro (14-inch, 2021)", 2021),
        "MacBookPro17,1": ("MacBook Pro (13-inch, M1, 2020)", 2020),
        "Mac14,5": ("MacBook Pro (14-inch, 2023)", 2023),
        "Mac14,6": ("MacBook Pro (16-inch, 2023)", 2023),
        "Mac14,7": ("MacBook Pro (13-inch, M2, 2022)", 2022),
        "Mac14,9": ("MacBook Pro (14-inch, 2023)", 2023),
        "Mac14,10": ("MacBook Pro (16-inch, 2023)", 2023),
        "Mac15,3": ("MacBook Pro (14-inch, 2023)", 2023),
        "Mac15,6": ("MacBook Pro (14-inch, 2023)", 2023),
        "Mac15,7": ("MacBook Pro (16-inch, 2023)", 2023),
        "Mac15,8": ("MacBook Pro (14-inch, 2023)", 2023),
        "Mac15,9": ("MacBook Pro (16-inch, 2023)", 2023),
        "Mac15,10": ("MacBook Pro (14-inch, 2023)", 2023),
        "Mac15,11": ("MacBook Pro (16-inch, 2023)", 2023),
        // MacBook Pro（Intel）
        "MacBookPro16,1": ("MacBook Pro (16-inch, 2019)", 2019),
        "MacBookPro16,2": ("MacBook Pro (13-inch, 2020, Four Thunderbolt 3 ports)", 2020),
        "MacBookPro16,3": ("MacBook Pro (13-inch, 2020, Two Thunderbolt 3 ports)", 2020),
        "MacBookPro16,4": ("MacBook Pro (16-inch, 2019)", 2019),
        "MacBookPro15,1": ("MacBook Pro (15-inch, 2018)", 2018),
        "MacBookPro15,2": ("MacBook Pro (13-inch, 2018)", 2018),
        "MacBookPro15,3": ("MacBook Pro (15-inch, 2019)", 2019),
        "MacBookPro15,4": ("MacBook Pro (13-inch, 2019)", 2019),
        // MacBook Air
        "MacBookAir10,1": ("MacBook Air (M1, 2020)", 2020),
        "Mac14,2": ("MacBook Air (M2, 2022)", 2022),
        "Mac14,15": ("MacBook Air (15-inch, M2, 2023)", 2023),
        "Mac15,12": ("MacBook Air (13-inch, M3, 2024)", 2024),
        "Mac15,13": ("MacBook Air (15-inch, M3, 2024)", 2024),
        "MacBookAir9,1": ("MacBook Air (Retina, 13-inch, 2020)", 2020),
        "MacBookAir8,1": ("MacBook Air (Retina, 13-inch, 2018)", 2018),
        "MacBookAir8,2": ("MacBook Air (Retina, 13-inch, 2019)", 2019),
        // Mac mini / Mac Studio / iMac / Mac Pro
        "Macmini9,1": ("Mac mini (M1, 2020)", 2020),
        "Macmini8,1": ("Mac mini (2018)", 2018),
        "Mac14,3": ("Mac mini (2023)", 2023),
        "Mac14,8": ("Mac mini (2023)", 2023),
        "Mac14,12": ("Mac mini (M2, 2023)", 2023),
        "Mac13,1": ("Mac Studio (2022)", 2022),
        "Mac13,2": ("Mac Studio (2022)", 2022),
        "Mac13,3": ("Mac Studio (2022)", 2022),
        "iMac21,1": ("iMac (24-inch, M1, 2021)", 2021),
        "iMac21,2": ("iMac (24-inch, M1, 2021)", 2021),
        "MacPro7,1": ("Mac Pro (2019)", 2019),
    ]
}
