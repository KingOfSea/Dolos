import Foundation
import Darwin
import CryptoKit

enum AppError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

enum FieldKind: String, Codable { case uuid, serial, mac, model, hostname, ecid }
enum Alphabet: String, Codable, CaseIterable {
    case upperDigits, upper, digits, hex, lowerDigits, lowerHex
    var label: String {
        switch self {
        case .upperDigits: return "大写字母 + 数字（不含 O、I）"
        case .upper: return "大写字母 A–Z"
        case .digits: return "数字 0–9"
        case .hex: return "十六进制 0–9、A–F"
        case .lowerDigits: return "小写字母 + 数字"
        case .lowerHex: return "小写十六进制 0–9、a–f"
        }
    }
    var characters: String {
        switch self {
        case .upperDigits: return "ABCDEFGHJKLMNPQRSTUVWXYZ0123456789"
        case .upper: return "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        case .digits: return "0123456789"
        case .hex: return "0123456789ABCDEF"
        case .lowerDigits: return "abcdefghijklmnopqrstuvwxyz0123456789"
        case .lowerHex: return "0123456789abcdef"
        }
    }
}

struct GenerationRule: Codable, Equatable {
    var length = 12
    var prefix = ""
    var suffix = ""
    var alphabet: Alphabet = .upperDigits
}

struct IdentityField: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var subtitle: String
    var kind: FieldKind
    var enabled = true
    var value = ""
    var rule = GenerationRule()
    var interface = "en0"
    // 不参与比较，仅用于 UI 显示原值
    var realValue: String? = nil

    static let defaultModel = "Mac15,7"

    var editorPlaceholder: String { kind == .model ? Self.defaultModel : "标识值" }

    // 机型关闭时仅显示占位符，保留之前编辑的值供再次启用。
    var editorValue: String {
        get { kind == .model && !enabled ? "" : value }
        set {
            guard enabled else { return }
            value = newValue
        }
    }

    static func == (lhs: IdentityField, rhs: IdentityField) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.subtitle == rhs.subtitle &&
        lhs.kind == rhs.kind && lhs.enabled == rhs.enabled && lhs.value == rhs.value &&
        lhs.rule == rhs.rule && lhs.interface == rhs.interface
    }

    enum CodingKeys: String, CodingKey {
        case id, title, subtitle, kind, enabled, value, rule, interface
    }

    /// probe 输出 key → field.id 的映射；取第一个匹配到的值。
    static let probeKeys: [String: [String]] = [
        "uuid":         ["iokit_uuid"],
        "serial":       ["iokit_serial"],
        "mlb":          ["iokit_mlb"],
        "ecid":         ["ecid"],
        "model":        ["iokit_model"],
        "hostname":     ["hostname"],
        "disk":         ["vol_uuid(/)"],
        "wifi-mac":     ["wifi0_mac", "wifi_local_mac"],
        "bt-mac":       ["bt0_mac", "bt_local_mac"],
        "ssd":          ["ssd_serial"],
        "battery":      ["battery_serial"],
        "coverglass":   ["coverglass_serial"],
        "panel":        ["panel_serial"],
        "als":          ["als_serial"],
        "kbd":          ["kbd_serial"],
        "touchid":      ["touchid_serial"],
        "region_info":  ["region_info"],
        "country_of_origin": ["country_of_origin"],
        "model_number": ["model_number"],
        "regulatory_model": ["regulatory_model"],
    ]

    /// 从 probe 行中提取对应 field.id 的值。probe 可能输出 ecid=0x…，去掉 0x 前缀。
    static func extractProbeValue(id: String, lines: [String.SubSequence]) -> String? {
        guard let keys = probeKeys[id] else { return nil }
        for line in lines {
            let kv = line.split(separator: "=", maxSplits: 1)
            guard kv.count == 2, let key = kv.first, let value = kv.last else { continue }
            if keys.contains(String(key)) {
                let v = String(value)
                guard !v.isEmpty, !v.hasPrefix("<") else { continue }
                if id == "ecid" && v.hasPrefix("0x") { return String(v.dropFirst(2)).uppercased() }
                if id == "bt-mac" { return v.uppercased() }
                return v
            }
        }
        return nil
    }

    var ruleError: String? {
        switch kind {
        case .uuid, .model: return nil
        case .ecid:
            guard rule.length == 16 else { return "ECID 长度必须为 16 字符。" }
            return nil
        case .serial, .hostname:
            guard (1...63).contains(rule.length) else { return "总长度必须为 1–63 个字符。" }
            guard rule.prefix.count + rule.suffix.count < rule.length else { return "前后缀之间至少保留 1 位随机字符。" }
            let allowed = kind == .hostname ? Alphabet.lowerDigits.characters + "-" : rule.alphabet.characters
            let prefixSuffixAllowed = allowed + (id == "kbd" ? "+" : "")
            guard (rule.prefix + rule.suffix).allSatisfy({ prefixSuffixAllowed.contains($0) }) else { return "前缀和后缀包含字符集之外的字符。" }
            if kind == .hostname && (rule.prefix.hasPrefix("-") || rule.suffix.hasSuffix("-")) { return "主机名不能以连字符开头或结尾。" }
        case .mac:
            guard rule.prefix.matches("^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){0,4}$") else { return "MAC 前缀应为 1–5 组十六进制字节，如 02:AA。" }
            let isAppleOUI = (id == "wifi-mac" || id == "bt-mac")
            guard let first = UInt8(rule.prefix.prefix(2), radix: 16), isAppleOUI ? first & 3 == 0 : first & 3 == 2 else { return isAppleOUI ? "Apple OUI 首字节低两位必须为 0。" : "首字节必须符合本地管理、单播规则，例如 02、06、0A。" }
            if id == "interface" && !interface.matches("^[A-Za-z][A-Za-z0-9]{0,14}$") { return "请输入有效网卡名，例如 en0。" }
        }
        return nil
    }

    var valueError: String? {
        if let error = ruleError { return error }
        switch kind {
        case .uuid:
            if id == "uuid" {
                if !value.matches("^[0-9A-F]{8}-[0-9A-F]{4}-5[0-9A-F]{3}-[89AB][0-9A-F]{3}-[0-9A-F]{12}$") { return "请输入大写 UUID v5，格式为 8-4-4-4-12。" }
            } else {
                if !value.matches("^[0-9A-F]{8}-[0-9A-F]{4}-4[0-9A-F]{3}-[89AB][0-9A-F]{3}-[0-9A-F]{12}$") { return "请输入大写 UUID v4，格式为 8-4-4-4-12。" }
            }
        case .ecid:
            if !value.matches("^[0-9A-F]{16}$") { return "ECID 必须为 16 位大写十六进制。" }
        case .serial, .hostname:
            let alphabet = kind == .hostname ? Alphabet.lowerDigits.characters + "-" : rule.alphabet.characters + (id == "kbd" ? "+" : "")
            if value.count != rule.length || !value.hasPrefix(rule.prefix) || !value.hasSuffix(rule.suffix) || !value.allSatisfy({ alphabet.contains($0) }) { return "当前值不符合长度、前后缀或字符集规则。" }
            if kind == .hostname && (value.hasPrefix("-") || value.hasSuffix("-")) { return "主机名不能以连字符开头或结尾。" }
        case .mac:
            if !value.matches("^([0-9A-F]{2}:){5}[0-9A-F]{2}$") || !value.hasPrefix(rule.prefix.uppercased() + ":") { return "MAC 格式或固定前缀不匹配。" }
        case .model:
            if !value.matches("^Mac[1-9][0-9]?,[1-9][0-9]?$") { return "机型格式应为 Mac数字,数字，例如 Mac15,7。" }
        }
        return nil
    }

    mutating func generate() throws {
        if let error = ruleError { throw AppError.message(title + "：" + error) }
        func random(_ count: Int, _ alphabet: String) -> String {
            let choices = Array(alphabet)
            return String((0..<count).map { _ in choices.randomElement()! })
        }
        switch kind {
        case .uuid:
            if id == "uuid" { value = Self.uuidV5() }
            else { value = UUID().uuidString }
        case .model: value = "Mac\(Int.random(in: 1...99)),\(Int.random(in: 1...99))"
        case .ecid:
            value = random(rule.length, Alphabet.hex.characters)
        case .mac:
            if id == "wifi-mac" || id == "bt-mac" {
                /* Apple OUI: retain prefix (3 bytes), generate random suffix */
                let prefixBytes = rule.prefix.uppercased()
                value = prefixBytes + ":" + (0..<(6 - prefixBytes.split(separator: ":").count)).map { _ in random(2, Alphabet.hex.characters) }.joined(separator: ":")
            } else {
                value = rule.prefix.uppercased() + ":" + (0..<(6 - rule.prefix.split(separator: ":").count)).map { _ in random(2, Alphabet.hex.characters) }.joined(separator: ":")
            }
        case .serial, .hostname:
            let alphabet = kind == .hostname ? Alphabet.lowerDigits.characters : rule.alphabet.characters
            value = rule.prefix + random(rule.length - rule.prefix.count - rule.suffix.count, alphabet) + rule.suffix
        }
    }

    var environmentKey: String {
        switch id {
        case "uuid": return "SPOOF_UUID"
        case "serial": return "SPOOF_SERIAL"
        case "mlb": return "SPOOF_MLB"
        case "model": return "SPOOF_MODEL"
        case "hostname": return "SPOOF_HOSTNAME"
        case "disk": return "SPOOF_DISK_UUID"
        case "mac": return "SPOOF_MAC"
        case "ecid": return "SPOOF_ECID"
        case "wifi-mac": return "SPOOF_WIFI_MAC"
        case "bt-mac": return "SPOOF_BT_MAC"
        case "ssd": return "SPOOF_SSD_SERIAL"
        case "battery": return "SPOOF_BATTERY_SERIAL"
        case "coverglass": return "SPOOF_COVERGLASS_SERIAL"
        case "panel": return "SPOOF_PANEL_SERIAL"
        case "als": return "SPOOF_ALS_SERIAL"
        case "kbd": return "SPOOF_KBD_SERIAL"
        case "touchid": return "SPOOF_TOUCHID_SERIAL"
        default: return "SPOOF_MAC_" + interface
        }
    }
    var summary: String {
        switch kind {
        case .uuid:
            return id == "uuid" ? "UUID v5 · 8-4-4-4-12 · 大写" : "UUID v4 · 8-4-4-4-12 · 大写"
        case .model: return "Mac数字,数字 · 格式模拟"
        case .ecid: return "16 位十六进制 · 无前缀"
        case .mac:
            if id == "wifi-mac" || id == "bt-mac" { return "Apple OUI \(rule.prefix) · 出厂地址" }
            return "固定前缀 \(rule.prefix) · 本地单播"
        case .serial, .hostname: return "\(rule.length) 位 · 前缀 \(rule.prefix.isEmpty ? "无" : rule.prefix) · 后缀 \(rule.suffix.isEmpty ? "无" : rule.suffix)"
        }
    }

    /* 生成一个格式合规的 UUID v5（版本位 5、变体位 8/9/A/B）。 */
    static func uuidV5() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { bytes[i] = UInt8.random(in: 0...255) }
        bytes[6] = (bytes[6] & 0x0F) | 0x50            /* version 5 */
        bytes[8] = (bytes[8] & 0x3F) | 0x80            /* variant 10xx */
        let hex = bytes.map { String(format: "%02X", $0) }.joined()
        return "\(hex.prefix(8))-\(hex.dropFirst(8).prefix(4))-\(hex.dropFirst(12).prefix(4))-\(hex.dropFirst(16).prefix(4))-\(hex.dropFirst(20))"
    }
}

struct InterfaceMAC: Identifiable {
    var name: String
    var value: String
    var id: String { name }
}

enum MACAddressPolicy {
    static func names() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var current = list
        var names = Set<String>()
        while let item = current {
            if let address = item.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK) {
                let ethernet = address.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { $0.pointee.sdl_alen == 6 }
                if ethernet, let name = item.pointee.ifa_name { names.insert(String(cString: name)) }
            }
            current = item.pointee.ifa_next
        }
        return names.sorted()
    }
    static func derive(seed: String, name: String, prefixLength: Int = 1) -> String? {
        let pieces = seed.split(separator: ":")
        let bytes = pieces.compactMap { UInt8($0, radix: 16) }
        guard bytes.count == 6, pieces.count == 6, (1...5).contains(prefixLength), !name.isEmpty else { return nil }
        let input = Data("dolos/mac/v1\0".utf8) + Data(bytes) + Data(name.utf8)
        let digest = Array(SHA256.hash(data: input))
        var output = Array(bytes.prefix(prefixLength)) + Array(digest[prefixLength..<6])
        output[0] = (output[0] | 2) & 0xFE
        return output.map { String(format: "%02X", $0) }.joined(separator: ":")
    }
    static func assignments(config: AppConfiguration, names: [String]? = nil) throws -> [InterfaceMAC] {
        let seed = config.fields.first { $0.id == "mac" && $0.enabled }
        let explicit = config.fields.first { $0.id == "interface" && $0.enabled }
        var requested = Set(names ?? self.names())
        if let explicit { requested.insert(explicit.interface) }
        var used: [String: String] = [:]
        var output: [InterfaceMAC] = []
        let protected = Set(["02:00:00:00:00:00", "00:00:00:00:00:00", "FF:FF:FF:FF:FF:FF"])
        for name in requested.sorted() {
            let value: String?
            if let explicit, explicit.interface == name { value = explicit.value.uppercased() }
            else if let seed { value = derive(seed: seed.value, name: name, prefixLength: seed.rule.prefix.split(separator: ":").count) }
            else { value = nil }
            guard let value else { continue }
            if protected.contains(value) { throw AppError.message("网卡 \(name) 的配置产生了保留地址，请更换 MAC 种子或单网卡地址。") }
            if let previous = used[value] {
                throw AppError.message("网卡 \(previous) 和 \(name) 的地址重复。请更换 MAC 种子、单网卡地址或缩短固定前缀；不会自动重新生成。")
            }
            used[value] = name
            output.append(InterfaceMAC(name: name, value: value))
        }
        return output
    }
}

enum TargetMode: String, Codable { case launch, attach }

struct LaunchProgram: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = ""
    var program = ""
    var arguments = ""
    var directory = ""
    var autoStart = true
    var argumentList: [String] { arguments.components(separatedBy: .newlines).filter { !$0.isEmpty } }
    var displayName: String {
        guard !program.isEmpty else { return "尚未选择程序" }
        let url = URL(fileURLWithPath: program)
        guard url.pathExtension.lowercased() == "app" else { return url.lastPathComponent }
        let title = FileManager.default.displayName(atPath: program)
        return title.lowercased().hasSuffix(".app") ? String(title.dropLast(4)) : title
    }
}

/* ---- 区域预设 ---- */
// The Xcode payload is a projection of the selected region, never a second
// editable source of truth. Older files only need region.presetID.
struct StoreKitConfiguration: Encodable, Equatable {
    let identifier = "74207252-8315-47C5-A1ED-A02C88D45129"
    let version = ["major": 3, "minor": 0]
    let products: [String] = []
    let nonRenewingSubscriptions: [String] = []
    let subscriptionGroups: [String] = []
    let settings: Settings

    struct Settings: Encodable, Equatable {
        let country: String
        let locale: String
        enum CodingKeys: String, CodingKey {
            case country = "_storefront", locale = "_locale"
        }
    }

    func exportedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

struct RegionPreset: Identifiable, Codable, Equatable {
    var id: String       /* 如 "US", "CN", "JP" */
    var name: String     /* 显示名："美国"、"新加坡" */
    var regionCode: String       /* Apple RegionCode: "LL", "CH" */
    var regionInfo: String       /* "LL/A", "CH/A" */
    var countryOfOrigin: String  /* "USA", "CHN" */
    var localeID: String         /* "en_US", "zh_SG" */
    var languages: [String]      /* ["en-US", ...] — BCP 47 */
    var timezoneID: String       /* "America/New_York", "Asia/Singapore" */
    var wifi5GHzExt: Bool        /* 该地区支持 5GHz 100–144 信道 */
    var wifi6GHz: Bool           /* 该地区支持 Wi-Fi 6E / 6GHz */

    // StoreKit 使用 ISO 3166-1 alpha-3，与设备产地、无线设置和自定义语言无关。
    var storefrontCountryCode: String? {
        dolos_storefront(id).map { String(cString: $0.pointee.country) }
    }
    var storefrontID: String? {
        dolos_storefront(id).map { String(cString: $0.pointee.identifier) }
    }
    var storeKit: StoreKitConfiguration? {
        storefrontCountryCode.map { StoreKitConfiguration(settings: .init(country: $0, locale: localeID)) }
    }

    // 临时分组仅用于 Dolos 预设，不代表驱动实测值。
    var wifiLocale: String {
        switch id {
        case "US", "CA": return "FCC"
        case "GB", "DE", "FR": return "ETSI"
        case "CN", "SG", "JP", "HK", "KR", "AU", "TW": return "APAC"
        default: return ""
        }
    }

    static let all: [RegionPreset] = [
        RegionPreset(id: "US", name: "美国", regionCode: "LL", regionInfo: "LL/A",
                     countryOfOrigin: "USA", localeID: "en_US",
                     languages: ["en-US", "zh-Hans-US"], timezoneID: "America/New_York",
                     wifi5GHzExt: true, wifi6GHz: true),
        RegionPreset(id: "CN", name: "中国大陆", regionCode: "CH", regionInfo: "CH/A",
                     countryOfOrigin: "CHN", localeID: "zh_CN",
                     languages: ["zh-Hans-CN", "en-CN"], timezoneID: "Asia/Shanghai",
                     wifi5GHzExt: false, wifi6GHz: false),
        RegionPreset(id: "SG", name: "新加坡", regionCode: "ZA", regionInfo: "ZA/A",
                     countryOfOrigin: "SGP", localeID: "zh_SG",
                     languages: ["zh-Hans-SG", "en-SG"], timezoneID: "Asia/Singapore",
                     wifi5GHzExt: true, wifi6GHz: true),
        RegionPreset(id: "JP", name: "日本", regionCode: "J", regionInfo: "J/A",
                     countryOfOrigin: "JPN", localeID: "ja_JP",
                     languages: ["ja-JP", "en-JP"], timezoneID: "Asia/Tokyo",
                     wifi5GHzExt: true, wifi6GHz: false),
        RegionPreset(id: "HK", name: "香港", regionCode: "ZP", regionInfo: "ZP/A",
                     countryOfOrigin: "HKG", localeID: "zh_HK",
                     languages: ["zh-Hant-HK", "en-HK"], timezoneID: "Asia/Hong_Kong",
                     wifi5GHzExt: true, wifi6GHz: false),
        RegionPreset(id: "KR", name: "韩国", regionCode: "KH", regionInfo: "KH/A",
                     countryOfOrigin: "KOR", localeID: "ko_KR",
                     languages: ["ko-KR", "en-KR"], timezoneID: "Asia/Seoul",
                     wifi5GHzExt: true, wifi6GHz: false),
        RegionPreset(id: "AU", name: "澳大利亚", regionCode: "X", regionInfo: "X/A",
                     countryOfOrigin: "AUS", localeID: "en_AU",
                     languages: ["en-AU"], timezoneID: "Australia/Sydney",
                     wifi5GHzExt: true, wifi6GHz: false),
        RegionPreset(id: "GB", name: "英国", regionCode: "B", regionInfo: "B/A",
                     countryOfOrigin: "GBR", localeID: "en_GB",
                     languages: ["en-GB"], timezoneID: "Europe/London",
                     wifi5GHzExt: true, wifi6GHz: false),
        RegionPreset(id: "DE", name: "德国", regionCode: "D", regionInfo: "D/A",
                     countryOfOrigin: "DEU", localeID: "de_DE",
                     languages: ["de-DE", "en-DE"], timezoneID: "Europe/Berlin",
                     wifi5GHzExt: true, wifi6GHz: false),
        RegionPreset(id: "FR", name: "法国", regionCode: "F", regionInfo: "F/A",
                     countryOfOrigin: "FRA", localeID: "fr_FR",
                     languages: ["fr-FR", "en-FR"], timezoneID: "Europe/Paris",
                     wifi5GHzExt: true, wifi6GHz: false),
        RegionPreset(id: "CA", name: "加拿大", regionCode: "C", regionInfo: "C/A",
                     countryOfOrigin: "CAN", localeID: "en_CA",
                     languages: ["en-CA", "fr-CA"], timezoneID: "America/Toronto",
                     wifi5GHzExt: true, wifi6GHz: true),
        RegionPreset(id: "TW", name: "台湾", regionCode: "TA", regionInfo: "TA/A",
                     countryOfOrigin: "TWN", localeID: "zh_TW",
                     languages: ["zh-Hant-TW", "en-TW"], timezoneID: "Asia/Taipei",
                     wifi5GHzExt: true, wifi6GHz: false),
    ]

    // 由 SecurityConfig 保存用户在地区预设基础上修改的无线设置。
    var environment: [String: String] {
        return [
            "SPOOF_REGION_INFO": regionInfo,
            "SPOOF_COUNTRY_OF_ORIGIN": countryOfOrigin,
            "SPOOF_WIFI_COUNTRY_CODE": id,
        ]
    }
}

struct RegionConfig: Codable, Equatable {
    var enabled = false
    var presetID = "US"
    var timezoneEnabled = false
    var timezoneID = ""             /* 空 = 跟随地区预设 */
    var localeEnabled = false
    var localeID = ""               /* 如 en_US；空 = 跟随地区预设 */
    var languagesEnabled = false
    var languages: [String] = []     /* BCP 47；空 = 跟随地区预设 */

    func resolved(_ preset: RegionPreset) -> (timezone: String?, locale: String?, languages: [String]?) {
        let timezone = timezoneEnabled ? (timezoneID.isEmpty ? preset.timezoneID : timezoneID) : nil
        let locale = localeEnabled ? (localeID.isEmpty ? preset.localeID : localeID) : nil
        let languages = languagesEnabled ? (languages.isEmpty ? preset.languages : languages) : nil
        return (timezone, locale, languages)
    }

    var validationError: String? {
        guard enabled else { return nil }
        if timezoneEnabled && !timezoneID.isEmpty && TimeZone(identifier: timezoneID) == nil { return "时区必须是有效的 IANA 标识，例如 America/New_York。" }
        if localeEnabled && !localeID.isEmpty && !localeID.matches("^[A-Za-z]{2,3}([_-][A-Za-z0-9]{2,8})*$") { return "Locale 格式不正确，例如 en_US 或 zh_SG。" }
        if languagesEnabled && !languages.isEmpty {
            let valid = languages.allSatisfy { $0.matches("^[A-Za-z]{2,3}([_-][A-Za-z0-9]{2,8})*$") }
            if !valid || Set(languages).count != languages.count { return "语言列表须为不重复的 BCP 47 标签，例如 en-US、zh-Hans-SG。" }
        }
        return nil
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, presetID, timezoneEnabled, timezoneID, localeEnabled, localeID, languagesEnabled, languages
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        presetID = try container.decodeIfPresent(String.self, forKey: .presetID) ?? "US"
        timezoneEnabled = try container.decodeIfPresent(Bool.self, forKey: .timezoneEnabled) ?? false
        timezoneID = try container.decodeIfPresent(String.self, forKey: .timezoneID) ?? ""
        localeEnabled = try container.decodeIfPresent(Bool.self, forKey: .localeEnabled) ?? false
        localeID = try container.decodeIfPresent(String.self, forKey: .localeID) ?? ""
        languagesEnabled = try container.decodeIfPresent(Bool.self, forKey: .languagesEnabled) ?? false
        languages = try container.decodeIfPresent([String].self, forKey: .languages) ?? []
    }
}

/* 系统与安全：SIP、MDM、Wi-Fi 无线监管/信道 */
struct WiFiSettings: Codable, Equatable {
    var country: String
    var extended5GHz: Bool
    var sixGHz: Bool
}

struct SecurityConfig: Codable, Equatable {
    var wifiBeforeRegion: WiFiSettings?
    // 旧配置可能已有无线快照，却没有 Locale 快照。空字符串也需要原样恢复。
    var wifiLocaleBeforeRegion: String?
    var wifi: WiFiSettings {
        get { WiFiSettings(country: wifiCountry, extended5GHz: wifi5GHzExt, sixGHz: wifi6GHz) }
        set {
            wifiCountry = newValue.country
            wifi5GHzExt = newValue.extended5GHz
            wifi6GHz = newValue.sixGHz
        }
    }
    var spoofSIP = false
    var sipEnabled = true            /* true=Enabled，false=Disabled */
    var mdmEmpty = false
    var wifiCountry = ""             /* 空=不改；否则如 US/CN */
    var wifiLocale = ""              /* 空=不改 */
    var wifiPhyModes = ""            /* 空=不改；否则如 a/b/g/n/ac/ax/be */
    var wifi6GHz = false             /* 在支持信道中注入 6GHz */
    var wifi5GHzExt = false          /* 注入 5GHz 100–144 信道 */

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        wifiBeforeRegion = try values.decodeIfPresent(WiFiSettings.self, forKey: .wifiBeforeRegion)
        wifiLocaleBeforeRegion = try values.decodeIfPresent(String.self, forKey: .wifiLocaleBeforeRegion)
        spoofSIP = try values.decode(Bool.self, forKey: .spoofSIP)
        sipEnabled = try values.decode(Bool.self, forKey: .sipEnabled)
        mdmEmpty = try values.decode(Bool.self, forKey: .mdmEmpty)
        wifiCountry = try values.decode(String.self, forKey: .wifiCountry)
        wifiLocale = try values.decodeIfPresent(String.self, forKey: .wifiLocale) ?? ""
        wifiPhyModes = try values.decode(String.self, forKey: .wifiPhyModes)
        wifi6GHz = try values.decode(Bool.self, forKey: .wifi6GHz)
        // Early v1 snapshots predate this switch. Do not infer it from the current preset.
        wifi5GHzExt = try values.decodeIfPresent(Bool.self, forKey: .wifi5GHzExt) ?? false
    }

    var environment: [String: String] {
        var result: [String: String] = [:]
        if spoofSIP { result["SPOOF_SIP"] = sipEnabled ? "Enabled" : "Disabled" }
        if mdmEmpty { result["SPOOF_MDM_EMPTY"] = "1" }
        if !wifiCountry.isEmpty { result["SPOOF_WIFI_COUNTRY_CODE"] = wifiCountry }
        if !wifiLocale.isEmpty { result["SPOOF_WIFI_LOCALE"] = wifiLocale }
        if !wifiPhyModes.isEmpty { result["SPOOF_WIFI_PHYMODES"] = wifiPhyModes }
        if wifi6GHz { result["SPOOF_WIFI_6GHZ"] = "1" }
        if wifi5GHzExt { result["SPOOF_WIFI_5GHZ_EXT"] = "1" }
        return result
    }
}

struct ProcessEntry: Identifiable, Codable, Equatable {
    var pid: String
    var name: String
    var id: String { pid }
}

struct TargetConfiguration: Codable, Equatable {
    var mode: TargetMode = .launch
    var program = ""
    var arguments = ""
    var directory = ""
    var pid = ""
    var processName = ""
    // Runtime-only process state. It is deliberately never restored from disk.
    private(set) var processEntries: [ProcessEntry]?

    private enum CodingKeys: String, CodingKey {
        case mode, program, arguments, directory, pid, processName, processEntries, python, verbose, ifconfigMAC
    }

    init(mode: TargetMode = .launch, program: String = "", arguments: String = "", directory: String = "",
         pid: String = "", processName: String = "", processEntries: [ProcessEntry]? = nil,
         python: String = "", verbose: Bool = false, ifconfigMAC: Bool? = nil) {
        self.mode = mode
        self.program = program
        self.arguments = arguments
        self.directory = directory
        self.pid = pid
        self.processName = processName
        self.processEntries = processEntries
        self.python = python
        self.verbose = verbose
        self.ifconfigMAC = ifconfigMAC
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mode = .launch
        program = try values.decodeIfPresent(String.self, forKey: .program) ?? ""
        arguments = try values.decodeIfPresent(String.self, forKey: .arguments) ?? ""
        directory = try values.decodeIfPresent(String.self, forKey: .directory) ?? ""
        pid = ""
        processName = ""
        processEntries = nil
        python = try values.decodeIfPresent(String.self, forKey: .python) ?? ""
        verbose = try values.decodeIfPresent(Bool.self, forKey: .verbose) ?? false
        ifconfigMAC = try values.decodeIfPresent(Bool.self, forKey: .ifconfigMAC)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        // Keep explicit empty legacy values so older versions can still read the file.
        try values.encode(TargetMode.launch, forKey: .mode)
        try values.encode(program, forKey: .program)
        try values.encode(arguments, forKey: .arguments)
        try values.encode(directory, forKey: .directory)
        try values.encode("", forKey: .pid)
        try values.encode("", forKey: .processName)
        try values.encode(python, forKey: .python)
        try values.encode(verbose, forKey: .verbose)
        try values.encodeIfPresent(ifconfigMAC, forKey: .ifconfigMAC)
    }

    mutating func clearRuntimeProcessState() {
        mode = .launch
        pid = ""
        processName = ""
        processEntries = nil
    }

    mutating func inheritRuntimeProcessState(from source: TargetConfiguration) {
        mode = source.mode
        pid = source.pid
        processName = source.processName
        processEntries = source.processEntries
    }

    var listedProcesses: [ProcessEntry] {
        if let processEntries { return processEntries }
        return pid.isEmpty && processName.isEmpty ? [] : [ProcessEntry(pid: pid, name: processName)]
    }

    mutating func selectEntry(_ entry: ProcessEntry) {
        pid = entry.pid
        processName = entry.name
    }

    mutating func putEntry(_ entry: ProcessEntry, replacing oldPID: String? = nil) throws {
        var rows = listedProcesses
        if let oldPID {
            guard let i = rows.firstIndex(where: { $0.pid == oldPID }) else {
                throw AppError.message("所选条目已移除。")
            }
            guard oldPID == entry.pid || !rows.contains(where: { $0.pid == entry.pid }) else {
                throw AppError.message("此 PID 已在列表中，请选择其他进程。")
            }
            rows[i] = entry
        } else if let existing = rows.first(where: { $0.pid == entry.pid }) {
            selectEntry(existing)
            return
        } else {
            rows.append(entry)
        }
        processEntries = rows
        selectEntry(entry)
    }

    mutating func removeEntry(_ removed: String) {
        var rows = listedProcesses
        guard let i = rows.firstIndex(where: { $0.pid == removed }) else { return }
        rows.remove(at: i)
        processEntries = rows.isEmpty ? nil : rows
        if pid == removed {
            selectEntry(rows.isEmpty ? ProcessEntry(pid: "", name: "") : rows[min(i, rows.count - 1)])
        }
    }

    var python = ""
    var verbose = false
    var ifconfigMAC: Bool? = nil // Missing in older saved configurations means disabled.
    var argumentList: [String] { arguments.components(separatedBy: .newlines).filter { !$0.isEmpty } }
}

extension AppConfiguration {
    func target(for program: LaunchProgram) -> AppConfiguration {
        var copy = self
        copy.target.mode = .launch
        copy.target.program = program.program
        copy.target.arguments = program.arguments
        copy.target.directory = program.directory
        return copy
    }
}

struct AppConfiguration: Codable, Equatable {
    var version = 1
    var enabled = true
    var fields: [IdentityField]
    var target = TargetConfiguration()
    var region = RegionConfig()
    var security = SecurityConfig()
    var programs: [LaunchProgram] = []
    var savedAt: Date?

    enum CodingKeys: String, CodingKey {
        case version, enabled, fields, target, region, security, programs, savedAt, storeKit
    }
    init(fields: [IdentityField], target: TargetConfiguration = TargetConfiguration(), savedAt: Date? = nil) {
        self.fields = fields
        self.target = target
        self.savedAt = savedAt
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        fields = try c.decode([IdentityField].self, forKey: .fields)
        target = try c.decodeIfPresent(TargetConfiguration.self, forKey: .target) ?? TargetConfiguration()
        region = try c.decodeIfPresent(RegionConfig.self, forKey: .region) ?? RegionConfig()
        security = try c.decodeIfPresent(SecurityConfig.self, forKey: .security) ?? SecurityConfig()
        if let list = try c.decodeIfPresent([LaunchProgram].self, forKey: .programs) {
            programs = list
        } else if !target.program.isEmpty {
            programs = [LaunchProgram(name: "", program: target.program, arguments: target.arguments, directory: target.directory)]
        }
        savedAt = try c.decodeIfPresent(Date.self, forKey: .savedAt)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(fields, forKey: .fields)
        try c.encode(target, forKey: .target)
        try c.encode(region, forKey: .region)
        try c.encodeIfPresent(storeKit, forKey: .storeKit)
        try c.encode(security, forKey: .security)
        try c.encode(programs, forKey: .programs)
        try c.encode(savedAt, forKey: .savedAt)
    }

    static func initial(probe: String, python: String) throws -> AppConfiguration {
        var fields = [
            IdentityField(id: "uuid", title: "硬件 UUID", subtitle: "IOPlatformUUID", kind: .uuid),
            IdentityField(id: "serial", title: "设备序列号", subtitle: "IOPlatformSerialNumber", kind: .serial, rule: GenerationRule(length: 12, prefix: "C02")),
            IdentityField(id: "mlb", title: "主板序列号", subtitle: "mlb-serial-number", kind: .serial, enabled: false, rule: GenerationRule(length: 18)),
            IdentityField(id: "ecid", title: "芯片 ECID", subtitle: "unique-chip-id · unique-device-id · Provisioning UDID", kind: .ecid, enabled: false, rule: GenerationRule(length: 16, alphabet: .hex)),
            IdentityField(id: "model", title: "设备机型", subtitle: "hw.model / hw.machine", kind: .model, enabled: false, value: IdentityField.defaultModel),
            IdentityField(id: "hostname", title: "主机名", subtitle: "gethostname / kern.hostname", kind: .hostname, enabled: false, rule: GenerationRule(length: 12, prefix: "mac-", alphabet: .lowerDigits)),
            IdentityField(id: "disk", title: "磁盘 / 卷 UUID", subtitle: "全部 IOMedia 与卷 UUID", kind: .uuid, enabled: false),
            /* 网络接口 */
            IdentityField(id: "mac", title: "网卡 MAC 种子", subtitle: "按网卡名稳定派生 · 不共用地址", kind: .mac, rule: GenerationRule(prefix: "02")),
            IdentityField(id: "interface", title: "单网卡 MAC", subtitle: "优先于派生值 · 如 en0", kind: .mac, rule: GenerationRule(prefix: "02")),
            IdentityField(id: "wifi-mac", title: "Wi-Fi 出厂 MAC", subtitle: "mac-address-wifi0 · wlan local-mac-address", kind: .mac, enabled: false, rule: GenerationRule(prefix: "60:3E:5F")),
            IdentityField(id: "bt-mac", title: "蓝牙 MAC", subtitle: "mac-address-bluetooth0 · bt local-mac-address", kind: .mac, enabled: false, rule: GenerationRule(prefix: "60:3E:5F")),
            /* 部件序列号 */
            IdentityField(id: "ssd", title: "SSD 序列号", subtitle: "AppleANS3CGv2Controller · Serial Number", kind: .serial, enabled: false, rule: GenerationRule(length: 16, alphabet: .lowerHex)),
            IdentityField(id: "battery", title: "电池序列号", subtitle: "AppleSmartBattery · Serial", kind: .serial, enabled: false, rule: GenerationRule(length: 18, alphabet: .upperDigits)),
            IdentityField(id: "coverglass", title: "屏幕盖板序列号", subtitle: "coverglass-serial-number", kind: .serial, enabled: false, rule: GenerationRule(length: 17, alphabet: .upperDigits)),
            IdentityField(id: "panel", title: "屏幕面板序列号", subtitle: "raw-panel-serial-number（仅覆盖前段）", kind: .serial, enabled: false, rule: GenerationRule(length: 17, alphabet: .upperDigits)),
            IdentityField(id: "als", title: "环境光传感器序列号", subtitle: "ambient-light-sensor-serial-num", kind: .serial, enabled: false, rule: GenerationRule(length: 16, alphabet: .hex)),
            IdentityField(id: "kbd", title: "键盘/触控板序列号", subtitle: "AppleDeviceManagementHIDEventService · SerialNumber", kind: .serial, enabled: false, rule: GenerationRule(length: 18, prefix: "FM7", suffix: "+ARMT", alphabet: .upperDigits)),
            IdentityField(id: "touchid", title: "Touch ID 序列号", subtitle: "AppleSandDollar · SerialNumber", kind: .serial, enabled: false, rule: GenerationRule(length: 32, alphabet: .lowerHex)),
        ]
        for index in fields.indices where fields[index].value.isEmpty { try fields[index].generate() }
        var config = AppConfiguration(fields: fields, target: TargetConfiguration(program: probe, python: python), savedAt: Date())
        // 仅新建配置默认勾选两项。旧文件和地区预设各自保留原有信道设置。
        config.security.wifi6GHz = true
        config.security.wifi5GHzExt = true
        return config
    }
    var fieldErrors: [String] {
        fields.filter(\.enabled).compactMap { field in field.valueError.map { field.title + "：" + $0 } }
    }
    var storeKit: StoreKitConfiguration? { enabled ? activeRegionPreset?.storeKit : nil }
    var activeRegionPreset: RegionPreset? {
        guard region.enabled else { return nil }
        return RegionPreset.all.first { $0.id == region.presetID }
    }
    mutating func setRegionEnabled(_ enabled: Bool) {
        guard region.enabled != enabled else { return }
        if enabled {
            security.wifiBeforeRegion = security.wifi
            security.wifiLocaleBeforeRegion = security.wifiLocale
            region.enabled = true
            selectRegion(region.presetID)
        } else {
            // Legacy files have no snapshot. Keep manual values that differ from the preset.
            if let original = security.wifiBeforeRegion {
                security.wifi = original
            } else if let preset = activeRegionPreset {
                if security.wifiCountry == preset.id { security.wifiCountry = "" }
                if security.wifi5GHzExt == preset.wifi5GHzExt { security.wifi5GHzExt = false }
                if security.wifi6GHz == preset.wifi6GHz { security.wifi6GHz = false }
            }
            if let original = security.wifiLocaleBeforeRegion { security.wifiLocale = original }
            security.wifiLocaleBeforeRegion = nil
            security.wifiBeforeRegion = nil
            region.enabled = false
        }
    }
    mutating func selectRegion(_ id: String) {
        guard let preset = RegionPreset.all.first(where: { $0.id == id }) else { return }
        region.presetID = id
        if region.enabled {
            applyRegionWiFiLocale()
            security.wifi = WiFiSettings(country: id, extended5GHz: preset.wifi5GHzExt, sixGHz: preset.wifi6GHz)
        }
    }
    mutating func applyRegionWiFiLocale() {
        guard let preset = activeRegionPreset else { return }
        // 从旧版载入时，区域设置可能已经开启。首次覆盖前再补存原值。
        if security.wifiLocaleBeforeRegion == nil { security.wifiLocaleBeforeRegion = security.wifiLocale }
        security.wifiLocale = preset.wifiLocale
    }
    var usesEngine: Bool {
        enabled && (fields.contains(where: \.enabled) || activeRegionPreset != nil || !security.environment.isEmpty)
    }
    var canVerify: Bool { enabled && fields.contains(where: \.enabled) }
    var configurationError: String? {
        if let error = fieldErrors.first { return error }
        if region.enabled && activeRegionPreset == nil { return "请重新选择有效地区。" }
        return region.validationError
    }
    var environment: [String: String] {
        guard enabled else { return [:] }
        var result: [String: String] = [:]
        for field in fields where field.enabled { result[field.environmentKey] = field.value }
        if let seed = fields.first(where: { $0.id == "mac" && $0.enabled }) {
            result["SPOOF_MAC_PREFIX_LENGTH"] = String(seed.rule.prefix.split(separator: ":").count)
        }
        if let preset = activeRegionPreset {
            result.merge(preset.environment) { _, new in new }
            result["SPOOF_STOREFRONT_COUNTRY_CODE"] = storeKit?.settings.country
            let localized = region.resolved(preset)
            if let timezone = localized.timezone {
                result["SPOOF_TIMEZONE"] = timezone
                result["TZ"] = timezone
            }
            if let locale = localized.locale { result["SPOOF_LOCALE"] = locale }
            if let languages = localized.languages { result["SPOOF_LANGUAGES"] = languages.joined(separator: ",") }
            var posix = [CChar](repeating: 0, count: 16)
            if dolos_posix_locale(localized.locale, localized.languages?.first, &posix, posix.count) != 0 {
                let value = String(cString: posix)
                result["LANG"] = value
                result["LC_ALL"] = value
            }
        }
        result.merge(security.environment) { _, new in new }
        if target.ifconfigMAC == true { result["SPOOF_IFCONFIG_MAC"] = "1" }
        if target.verbose { result["SPOOF_VERBOSE"] = "1" }
        return result
    }
    mutating func generate(ids: Set<String>) throws {
        var next = fields
        for index in next.indices where ids.contains(next[index].id) && next[index].enabled { try next[index].generate() }
        fields = next
    }
    func validateStructure() throws {
        let kinds: [String: FieldKind] = [
            "uuid": .uuid, "serial": .serial, "mlb": .serial, "ecid": .ecid,
            "model": .model, "hostname": .hostname, "disk": .uuid,
            "mac": .mac, "interface": .mac, "wifi-mac": .mac, "bt-mac": .mac,
            "ssd": .serial, "battery": .serial, "coverglass": .serial,
            "panel": .serial, "als": .serial, "kbd": .serial, "touchid": .serial,
        ]
        if let rows = target.processEntries {
            guard Set(rows.map(\.pid)).count == rows.count,
                  rows.contains(ProcessEntry(pid: target.pid, name: target.processName)) else {
                throw AppError.message("已有进程列表中的 PID 重复或当前选择无效。")
            }
        }
        guard Set(programs.map(\.id)).count == programs.count else { throw AppError.message("配置中的程序 ID 重复。") }
        guard version == 1, fields.count == kinds.count, Set(fields.map(\.id)) == Set(kinds.keys), fields.allSatisfy({ kinds[$0.id] == $0.kind }) else { throw AppError.message("配置文件版本或字段结构不正确。原文件未被覆盖。") }
    }
}

extension String {
    func matches(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }
}

struct ConfigurationStore {
    let url: URL
    static var standardURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dolos", isDirectory: true).appendingPathComponent("config.json")
    }
    /* 历史与调用日志都跟自定义配置文件走，便于测试隔离和迁移。 */
    var historyDirectory: URL { url.deletingLastPathComponent().appendingPathComponent("History", isDirectory: true) }
    var callLogDirectory: URL { url.deletingLastPathComponent().appendingPathComponent("CallLogs", isDirectory: true) }
    func load() throws -> AppConfiguration? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let config = try JSONDecoder().decode(AppConfiguration.self, from: Data(contentsOf: url))
        try config.validateStructure()
        return config
    }
    func save(_ config: AppConfiguration) throws {
        try config.validateStructure()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try writePrivate(data, to: url)
    }
    private func writePrivate(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(".config-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw AppError.message("无法写入配置文件。") }
        let handle = try FileHandle(forWritingTo: temporary)
        try handle.synchronize()
        try handle.close()
        guard rename(temporary.path, url.path) == 0 else { throw AppError.message("无法原子保存配置：\(String(cString: strerror(errno)))") }
    }

    /* ---- 配置历史 ---- */
    static let historyDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMddHHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
    @discardableResult func saveHistory(_ config: AppConfiguration) throws -> URL {
        let stamp = Self.historyDateFormatter.string(from: config.savedAt ?? Date())
        let file = historyDirectory.appendingPathComponent("\(stamp)-\(UUID().uuidString).json")
        try writePrivate(JSONEncoder().encode(config), to: file)
        return file
    }

    // Create the snapshot before replacing config.json. Never report a failed save after commit.
    func commit(_ config: AppConfiguration, snapshot: AppConfiguration) throws {
        let file = try saveHistory(snapshot)
        do { try save(config) }
        catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    struct HistoryItem: Identifiable {
        let name: String        /* 文件名，如 20261215143005.json */
        let url: URL
        let modifiedAt: Date
        var id: String { name }
        var displayName: String { String(name.dropLast(5).prefix(21)) }
    }
    func listHistory() -> [HistoryItem] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: historyDirectory.path) else { return [] }
        return names.filter { $0.hasSuffix(".json") }.compactMap { name in
            let u = historyDirectory.appendingPathComponent(name)
            let attrs = try? FileManager.default.attributesOfItem(atPath: u.path)
            return HistoryItem(name: name, url: u, modifiedAt: attrs?[.modificationDate] as? Date ?? Date.distantPast)
        }.sorted { $0.modifiedAt > $1.modifiedAt }
    }
    func loadHistory(_ name: String) throws -> AppConfiguration {
        let config = try JSONDecoder().decode(AppConfiguration.self, from: Data(contentsOf: historyDirectory.appendingPathComponent(name)))
        try config.validateStructure()
        return config
    }
    func deleteHistory(names: [String]) throws {
        for name in names {
            let target = historyDirectory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        }
    }
}

struct EnginePaths {
    let directory: URL
    var wrapper: URL { directory.appendingPathComponent("spoofwrap") }
    var library: URL { directory.appendingPathComponent("libspoof.dylib") }
    var probe: URL { directory.appendingPathComponent("probe") }
    var attachLibrary: URL { directory.appendingPathComponent("libspoof-attach.dylib") }
    var driver: URL { directory.appendingPathComponent("attach_driver.py") }
    var script: URL { directory.appendingPathComponent("attach.js") }
    static var bundled: EnginePaths { EnginePaths(directory: Bundle.main.resourceURL!.appendingPathComponent("Engine", isDirectory: true)) }
    var defaultPython: String {
        let hint = (try? String(contentsOf: directory.appendingPathComponent("python-path.txt"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ([hint, "/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"].compactMap { $0 }).first { FileManager.default.isExecutableFile(atPath: $0) } ?? ""
    }
}

struct LaunchPlan {
    var executable: URL
    var arguments: [String]
    var environment: [String: String]
    var directory: URL
    var input: Data?
    var targetExecutable: URL?

    static func resolveProgram(_ path: String) throws -> URL {
        let expanded = (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/"), !expanded.contains("\0"), !expanded.contains("\n") else { throw AppError.message("请选择程序或输入绝对路径。") }
        let url = URL(fileURLWithPath: expanded)
        let executable: URL
        if url.pathExtension.lowercased() == "app" {
            guard let bundle = Bundle(url: url), let entry = bundle.executableURL else { throw AppError.message("此 App 没有有效的 CFBundleExecutable 入口。") }
            executable = entry
        } else { executable = url }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: executable.path, isDirectory: &isDirectory), !isDirectory.boolValue, FileManager.default.isExecutableFile(atPath: executable.path) else { throw AppError.message("所选文件不存在或没有执行权限：\(executable.path)") }
        return executable
    }
    static var cleanEnvironment: [String: String] {
        ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("SPOOF_") && !$0.key.hasPrefix("DYLD_") }
    }
    static func executablePath(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
    static func build(config: AppConfiguration, engine: EnginePaths, attachingPID: Int32? = nil,
                      callLogDirectory: URL? = nil) throws -> LaunchPlan {
        if let error = config.configurationError { throw AppError.message(error) }
        if config.usesEngine { _ = try MACAddressPolicy.assignments(config: config) }
        let target = config.target
        var environment = cleanEnvironment
        var spoofEnvironment = config.environment
        if config.usesEngine, let callLogDirectory {
            spoofEnvironment["SPOOF_CALL_LOG_DIR"] = callLogDirectory.path
            environment["SPOOF_CALL_LOG_DIR"] = callLogDirectory.path
        }
        if target.mode == .attach {
            guard config.usesEngine else { throw AppError.message("连接已有进程需要打开总开关并启用至少一项注入设置。") }
            guard let pid = attachingPID ?? Int32(target.pid), pid > 0, pid != getpid(), kill(pid, 0) == 0 else { throw AppError.message("目标 PID 无效、已退出，或当前用户无权访问。请重新选择进程。") }
            let python = try resolveProgram(target.python)
            guard FileManager.default.fileExists(atPath: engine.attachLibrary.path) else { throw AppError.message("缺少附加引擎，请重新构建应用。") }
            if callLogDirectory != nil, let caller = executablePath(pid: pid) {
                spoofEnvironment["SPOOF_CALLER"] = caller
            }
            let payload: [String: Any] = ["pid": pid, "library": engine.attachLibrary.path, "script": engine.script.path, "config": spoofEnvironment]
            var input = try JSONSerialization.data(withJSONObject: payload)
            input.append(10)
            environment["PYTHONUNBUFFERED"] = "1"
            return LaunchPlan(executable: python, arguments: [engine.driver.path], environment: environment, directory: engine.directory, input: input, targetExecutable: nil)
        }
        let executable = try resolveProgram(target.program)
        guard !target.arguments.contains("\0") else { throw AppError.message("启动参数不能包含空字符。") }
        let working: URL
        if target.directory.isEmpty { working = executable.deletingLastPathComponent() }
        else {
            let path = (target.directory as NSString).expandingTildeInPath
            var isDirectory: ObjCBool = false
            guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { throw AppError.message("工作目录不存在或不是文件夹。") }
            working = URL(fileURLWithPath: path)
        }
        if !config.usesEngine {
            return LaunchPlan(executable: executable, arguments: target.argumentList, environment: environment,
                              directory: working, input: nil, targetExecutable: executable)
        }
        guard FileManager.default.isExecutableFile(atPath: engine.wrapper.path), FileManager.default.fileExists(atPath: engine.library.path) else { throw AppError.message("内置启动器或注入库缺失，请重新构建应用。") }
        if callLogDirectory != nil { spoofEnvironment["SPOOF_CALLER"] = executable.path }
        environment.merge(spoofEnvironment) { _, new in new }
        environment["SPOOF_LIB"] = engine.library.path
        return LaunchPlan(executable: engine.wrapper, arguments: ["--", executable.path] + target.argumentList, environment: environment, directory: working, input: nil, targetExecutable: executable)
    }
}

final class EngineSession {
    let process = Process()
    let logURL: URL
    let mode: TargetMode
    private let output: FileHandle
    private var inputPipe: Pipe?

    init(plan: LaunchPlan, mode: TargetMode, logDirectory: URL) throws {
        self.mode = mode
        try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        logURL = logDirectory.appendingPathComponent("session-\(UUID().uuidString).log")
        guard FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw AppError.message("无法创建运行日志。") }
        output = try FileHandle(forWritingTo: logURL)
        process.executableURL = plan.executable
        process.arguments = plan.arguments
        process.environment = plan.environment
        process.currentDirectoryURL = plan.directory
        process.standardOutput = output
        process.standardError = output
        if plan.input != nil { let pipe = Pipe(); inputPipe = pipe; process.standardInput = pipe }
        else { process.standardInput = FileHandle.nullDevice }
    }
    func start(input: Data?, completion: @escaping (Int32) -> Void) throws {
        process.terminationHandler = { process in DispatchQueue.main.async { completion(process.terminationStatus) } }
        try process.run()
        if let data = input { try inputPipe?.fileHandleForWriting.write(contentsOf: data) }
    }
    func stop() {
        if mode == .attach { try? inputPipe?.fileHandleForWriting.close(); inputPipe = nil }
        else if process.isRunning { process.terminate() }
    }
    func readLog() -> String { Self.readLog(at: logURL) }
    static func readLog(at logURL: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: logURL) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 200_000 ? size - 200_000 : 0)
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    }
    deinit { try? inputPipe?.fileHandleForWriting.close(); try? output.close() }
}
