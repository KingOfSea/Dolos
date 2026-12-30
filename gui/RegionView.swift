import SwiftUI

extension RegionPreset {
    static let artwork: [String: NSImage] = {
        var result = [String: NSImage]()
        for preset in all {
            if let url = Bundle.main.url(forResource: preset.id, withExtension: "jpg", subdirectory: "RegionArt") {
                result[preset.id] = NSImage(contentsOf: url)
            }
        }
        return result
    }()

    var flag: String {
        String(String.UnicodeScalarView(id.unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }))
    }
    var offset: String {
        guard let seconds = TimeZone(identifier: timezoneID)?.secondsFromGMT() else { return "" }
        return String(format: "UTC%@%02d:%02d", seconds < 0 ? "−" : "+", abs(seconds) / 3600, abs(seconds) / 60 % 60)
    }
}

struct RegionPage: View {
    @ObservedObject var store: StudioController
    @State private var editor: LocalSetting?
    private var region: RegionConfig { store.config.region }
    private var preset: RegionPreset? { RegionPreset.all.first { $0.id == region.presetID } }

    var body: some View {
        GeometryReader { area in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        heading("区域与语言", "配置新进程的时区、地区格式和首选语言。")
                        Spacer()
                        Toggle(region.enabled ? "已启用" : "启用区域设置", isOn: Binding(
                            get: { region.enabled }, set: { store.config.setRegionEnabled($0) }))
                            .toggleStyle(.switch).controlSize(.small)
                    }
                    let stack = area.size.width < 735
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: 18))
                    stack {
                        VStack(alignment: .leading, spacing: 16) {
                            banner
                            if let preset {
                                settings(preset)
                                Text("启用或切换地区时会同步 Wi-Fi 国家码、Locale 和信道，保留自定义时区和语言。关闭后恢复原来的无线选项。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.frame(maxWidth: .infinity)
                        VStack(alignment: .leading, spacing: 16) {
                            if let preset {
                                StorefrontCard(store: store, preset: preset)
                            }
                            RegionDiagnosticPanel(region: region, enabled: store.config.enabled, engine: store.engine)
                            group {
                                DisclosureGroup("区域标识说明") {
                                    VStack(alignment: .leading, spacing: 10) {
                                        detail("销售地区 · region-info", "同型号同地区的机器共享此值。产地只表示固件报告的出厂信息。")
                                        detail("进程级覆盖", "设置 TZ、LANG、LC_ALL 和框架偏好，不改系统时区、语言或网络。保存后仅影响新启动的进程。")
                                        detail("输入格式", "使用 IANA 时区、AppleLocale 和有序 BCP 47 语言列表。自定义值留空即跟随地区预设。")
                                    }.padding(.top, 10)
                                }
                            }
                        }.frame(width: area.size.width >= 735 ? min(430, max(310, (area.size.width - 62) * 0.415)) : nil)
                    }
                }.padding(22)
            }
        }
        .sheet(item: $editor) { item in
            if let preset { SettingEditor(store: store, item: item, preset: preset) }
        }
    }

    private var banner: some View {
        ZStack(alignment: .leading) {
            if let preset, let illustration = RegionPreset.artwork[preset.id] {
                Image(nsImage: illustration).resizable().accessibilityHidden(true)
            } else { Color(red: 0.88, green: 0.93, blue: 1) }
            VStack(alignment: .leading, spacing: 9) {
                Text("地区预设").font(.callout)
                Menu {
                    ForEach(RegionPreset.all) { item in
                        Button { store.config.selectRegion(item.id) } label: {
                            if region.presetID == item.id { Label(item.flag + "  " + item.name, systemImage: "checkmark") }
                            else { Text(item.flag + "  " + item.name) }
                        }
                    }
                } label: {
                    HStack(spacing: 9) {
                        Text(preset.map { $0.flag + " " + $0.name } ?? "选择地区").font(.system(size: 23, weight: .bold))
                        Image(systemName: "chevron.down").font(.system(size: 13, weight: .semibold))
                    }
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityIdentifier("region-picker")
                if let preset {
                    Text(preset.timezoneID).font(.system(size: 12, design: .monospaced))
                    Text(preset.offset).font(.caption)
                }
            }.padding(.leading, 20).foregroundStyle(Color(red: 0.10, green: 0.20, blue: 0.34)).environment(\.colorScheme, .light)
        }.aspectRatio(536 / 184, contentMode: .fit).frame(minHeight: 135).studioCard()
    }

    private func settings(_ preset: RegionPreset) -> some View {
        let localized = region.resolved(preset)
        let custom = !region.timezoneID.isEmpty || !region.localeID.isEmpty || !region.languages.isEmpty
        return VStack(spacing: 0) {
            HStack {
                Text("本地化设置").font(.headline)
                Spacer()
                if custom {
                    Button("恢复预设") {
                        store.config.region.timezoneID = ""
                        store.config.region.localeID = ""
                        store.config.region.languages = []
                    }.buttonStyle(.borderless)
                } else { Text("跟随地区预设").font(.caption).foregroundStyle(.secondary) }
            }.padding(16)
            setting(.timezone, localized.timezone, $store.config.region.timezoneEnabled)
            setting(.locale, localized.locale, $store.config.region.localeEnabled)
            setting(.languages, localized.languages?.joined(separator: ", "), $store.config.region.languagesEnabled)
            Divider()
            DisclosureGroup("销售地区与无线网络 · \(preset.id)") {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 9) {
                    GridRow { Text("销售地区"); Text(preset.regionInfo) }
                    GridRow { Text("产地"); Text(preset.countryOfOrigin) }
                    GridRow { Text("RegionCode"); Text(preset.regionCode) }
                    GridRow { Text("Wi-Fi 国家码"); Text(store.config.security.wifiCountry.isEmpty ? preset.id : store.config.security.wifiCountry) }
                    GridRow { Text("Wi-Fi Locale"); Text(store.config.security.wifiLocale.isEmpty ? "未设置" : store.config.security.wifiLocale) }
                    GridRow { Text("5 GHz 信道 100–144"); Text(store.config.security.wifi5GHzExt ? "支持" : "不支持") }
                    GridRow { Text("6 GHz / Wi-Fi 6E"); Text(store.config.security.wifi6GHz ? "支持" : "不支持") }
                    GridRow { Text("预设 AppleLocale"); Text(preset.localeID) }
                    GridRow { Text("预设 AppleLanguages"); Text(preset.languages.joined(separator: ", ")) }
                    GridRow { Text("预设时区"); Text(preset.timezoneID) }
                }.font(.callout).textSelection(.enabled).padding(.top, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.padding(16).background(pageColor.opacity(0.55))
        }.studioCard().disabled(!region.enabled)
    }

    private func setting(_ item: LocalSetting, _ value: String?, _ enabled: Binding<Bool>) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Image(systemName: item.symbol).font(.system(size: 16)).foregroundStyle(Color.accentColor)
                    .frame(width: 34, height: 34)
                    .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.rawValue).fontWeight(.medium)
                    Text(value ?? "跟随系统").font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 2)
                Button { editor = item } label: { Image(systemName: "pencil").font(.system(size: 16)) }
                    .buttonStyle(.plain).disabled(!enabled.wrappedValue).help("编辑" + item.rawValue)
                Toggle(item.rawValue, isOn: enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }.padding(.vertical, 13)
        }.padding(.horizontal, 16)
    }
}

private struct StorefrontCard: View {
    @ObservedObject var store: StudioController
    let preset: RegionPreset

    private var enabled: Bool { store.config.enabled && store.config.region.enabled }
    private var ready: Bool {
        enabled && store.savedStorefrontCode != nil && store.savedStorefrontCode == preset.storefrontCountryCode
    }

    private var hint: String {
        if !enabled { return "仅预览。开启总开关和区域设置后保存，商店地区将随主配置生效。" }
        if !ready { return "按 ⌘S 将商店地区保存到主配置。" }
        return "已保存。重新启动测试程序或重新连接已有进程后生效。"
    }

    var body: some View {
        group {
            Label("App Store 国家码", systemImage: "bag")
                .font(.headline)
            HStack {
                Text(preset.flag + "  " + preset.name)
                Spacer()
                Text(preset.storefrontID ?? "未知").monospacedDigit().textSelection(.enabled)
                Text(preset.storefrontCountryCode ?? "未知")
                    .font(.system(.body, design: .monospaced).weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.10), in: Capsule())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("storefront-preview-code")
            }
            Text(hint)
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Button { store.exportStoreKitConfiguration() } label: {
                Label("导出 Xcode 测试配置…", systemImage: "square.and.arrow.up")
            }.disabled(!ready).accessibilityIdentifier("export-storekit-config")
            Text("仅影响测试进程的 StoreKit 读数。Apple 账户、系统缓存和未注入程序保持原值。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private enum LocalSetting: String, Identifiable {
    case timezone = "进程时区", locale = "地区格式", languages = "首选语言"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .timezone: return "clock"
        case .locale: return "globe"
        case .languages: return "list.number"
        }
    }
}

private struct SettingEditor: View {
    @ObservedObject var store: StudioController
    let item: LocalSetting
    let preset: RegionPreset
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss

    private var proposed: RegionConfig {
        var next = store.config.region
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch item {
        case .timezone: next.timezoneID = value
        case .locale: next.localeID = value
        case .languages:
            next.languages = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return next
    }

    private var validationError: String? {
        // An older file can have more than one invalid setting. Allow fixing one at a time.
        var edited = proposed
        edited.timezoneEnabled = item == .timezone
        edited.localeEnabled = item == .locale
        edited.languagesEnabled = item == .languages
        return edited.validationError
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("编辑" + item.rawValue).font(.title2.bold())
            Text("留空跟随地区预设。语言列表使用英文逗号分隔。").foregroundStyle(.secondary)
            let placeholder = item == .timezone ? preset.timezoneID : item == .locale ? preset.localeID : preset.languages.joined(separator: ", ")
            TextField(placeholder, text: $text).textFieldStyle(.roundedBorder)
            if let problem = validationError { Text(problem).foregroundStyle(.red).font(.callout) }
            HStack {
                Button("使用预设") { text = "" }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用到草稿") { store.config.region = proposed; dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(validationError != nil)
            }
        }.padding(24).frame(width: 420).onAppear {
            let current = store.config.region
            text = item == .timezone ? current.timezoneID : item == .locale ? current.localeID : current.languages.joined(separator: ", ")
        }
    }
}

private struct RegionDiagnosticPanel: View {
    let region: RegionConfig
    let enabled: Bool
    let engine: EnginePaths
    @State private var reading: RegionReading?
    @State private var reference: RegionReference?
    @State private var error: String?
    @State private var request: UUID?
    @State private var checkedAt: Date?
    private let order: [RegionCheck.Status] = [.verified, .mismatch, .unchecked, .unsupported]

    private var hint: String? {
        if !enabled { return "请开启总开关。" }
        if !region.enabled { return "请启用区域设置。" }
        if !region.timezoneEnabled && !region.localeEnabled && !region.languagesEnabled {
            return "请开启时区、地区格式或首选语言。"
        }
        return region.validationError
    }

    private func tint(_ state: RegionCheck.Status) -> Color {
        switch state {
        case .verified: return Color(red: 0.07, green: 0.64, blue: 0.48)
        case .mismatch: return .orange
        case .unsupported: return .purple
        case .unchecked: return .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("区域诊断").font(.headline)
                Spacer()
                Button { run() } label: {
                    Label(request != nil ? "正在检查…" : reading == nil ? "运行诊断" : "重新诊断", systemImage: "arrow.clockwise")
                }.disabled(hint != nil || request != nil).accessibilityIdentifier("verify-region")
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            if let hint { Text(hint).foregroundStyle(.secondary) }
            else {
                let rows = RegionReading.checks(region: region, reading: reading)
                if let date = checkedAt {
                    Text("上次检查 · " + date.formatted(date: .omitted, time: .standard)).font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        ForEach(order, id: \.rawValue) { state in
                            ForEach(rows.filter { $0.status == state }) { _ in
                                Capsule().fill(tint(state)).frame(height: 6)
                            }
                        }
                    }.accessibilityHidden(true)
                    Text(order.compactMap { state -> String? in
                        let count = rows.filter { $0.status == state }.count
                        return count > 0 ? "\(count) \(state.rawValue)" : nil
                    }.joined(separator: "  ·  ")).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(rows.filter { $0.status == .mismatch || $0.status == .unsupported }) { row in
                    let color = tint(row.status)
                    VStack(alignment: .leading, spacing: 6) {
                        Label(row.id + " " + row.status.rawValue, systemImage: "exclamationmark.triangle")
                            .font(.callout.weight(.medium)).foregroundStyle(color)
                        Text(row.detail).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        if let explanation = row.explanation {
                            Text(explanation).font(.caption).foregroundStyle(.secondary)
                        }
                    }.fixedSize(horizontal: false, vertical: true)
                        .padding(13).frame(maxWidth: .infinity, alignment: .leading)
                        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                }
                ForEach([RegionCheck.Status.verified, .unchecked], id: \.rawValue) { state in
                    let matches = rows.filter { $0.status == state }
                    if !matches.isEmpty {
                        Divider()
                        DisclosureGroup {
                            ForEach(matches) { row in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.id).font(.callout.weight(.medium))
                                    Text(row.detail).foregroundStyle(.secondary).font(.caption).textSelection(.enabled)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 7)
                            }
                        } label: {
                            HStack {
                                Circle().fill(tint(state)).frame(width: 7, height: 7)
                                Text(reading == nil ? "待检查" : state.rawValue)
                                Spacer()
                                Text("\(matches.count) 项").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if let reference {
                Divider()
                DisclosureGroup("本机对照 · 不计入验证") {
                    VStack(alignment: .leading, spacing: 12) {
                        if let base = reference.baseline {
                            detail("空环境启动 · 未应用草稿",
                                   "CoreFoundation  \(base.locale ?? "未返回")\n时区  \(base.timezone ?? "未返回")\nPOSIX  \(base.posixLocale.isEmpty ? "加载失败" : base.posixLocale)")
                        } else {
                            detail("空环境启动失败", reference.baselineError ?? "无返回值")
                        }
                        detail("本机时区文件 · /etc/localtime", reference.zoneFile)
                        detail("系统城市记录与偏好文件", "保留系统设置，不读取原始偏好文件。")
                    }.padding(.top, 10).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Divider()
            Text("使用当前草稿，仅统计已开启的检查项。结果只代表本次内置探针。").font(.caption).foregroundStyle(.secondary)
        }.padding(18).studioCard()
            .onChange(of: region) { _ in reset() }
            .onChange(of: enabled) { _ in reset() }
    }

    private func run() {
        reset()
        let id = UUID()
        request = id
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { [region, engine] in
                let reading = try RegionReading.run(region: region, engine: engine)
                return (reading, RegionReference.read(engine: engine))
            }.result
            guard request == id else { return }
            request = nil
            switch result {
            case .success(let value):
                (reading, reference) = value
                checkedAt = Date()
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }

    private func reset() {
        request = nil
        reading = nil
        reference = nil
        checkedAt = nil
        error = nil
    }
}
