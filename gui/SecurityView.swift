import SwiftUI

struct SecurityPage: View {
    @ObservedObject var store: StudioController

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    heading("系统与安全", "伪装系统安全状态与无线监管属性。")
                    retainBanner("仅改变被注入进程读取到的值", "不会真实关闭 SIP、注销 MDM 或改变内核状态。")

                    group {
                        Toggle("伪造 SIP 状态", isOn: $store.config.security.spoofSIP)
                        if store.config.security.spoofSIP {
                            Picker("返回状态", selection: $store.config.security.sipEnabled) {
                                Text("已启用 (Enabled)").tag(true)
                                Text("已禁用 (Disabled)").tag(false)
                            }.pickerStyle(.segmented).labelsHidden()
                            Text("注入后，csrutil status 与 csr_get_active_config/csr_check 会返回这里选择的状态。")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("关闭时不改变 SIP 相关返回值。").font(.caption).foregroundStyle(.secondary)
                        }
                    }

                    group {
                        Toggle("隐藏 MDM 注册信息", isOn: $store.config.security.mdmEmpty)
                        Text("开启后，注入的进程查询 MDM 注册与服务地址会得到空结果。本机真实 MDM 状态不受影响。")
                            .font(.caption).foregroundStyle(.secondary)
                    }

                    WirelessSettingsCard(config: $store.config)
                }.padding(24)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Label("说明", systemImage: "info.circle").fontWeight(.semibold)
                    Text("SIP").font(.title3).fontWeight(.semibold)
                    Text("SIP（系统完整性保护）状态通过 csr_get_active_config / csr_check 返回。这两个符号来自 libsystem_kernel，已被注入库拦截。")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    Text("MDM").font(.title3).fontWeight(.semibold)
                    Text("MDM 注册信息由系统配置描述文件与守护进程管理。本项目拦截的是目标进程读取这些状态时可见的返回；不会修改 /var/db 下的真实注册文件。")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    Text("无线监管").font(.title3).fontWeight(.semibold)
                    Text("IO80211CountryCode、IO80211Locale 是 Wi-Fi 驱动暴露的监管属性。支持信道列表由 CoreWLAN/Apple80211 私有接口组合得出。")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
            }.frame(width: 280).background(panelColor)
        }
    }
}

struct WirelessSettingsCard: View {
    @Binding var config: AppConfiguration
    @State private var editing = false

    private static let countries = RegionPreset.all.map(\.id)
    private static let locales = ["FCC", "ETSI", "APAC", "Unknown"]
    private static let modes = [
        "a/b/g/n/ac/ax/be", "a/b/g/n/ac/ax", "a/b/g/n/ac", "a/b/g/n",
        "a/b/g", "b/g/n", "a", "b", "g", "n", "ac", "ax", "be"
    ]

    private var countryFallback: String {
        config.activeRegionPreset.map { "跟随地区（\($0.id)）" } ?? "不修改"
    }

    var body: some View {
        group {
            HStack {
                Label("无线网络", systemImage: "wifi").font(.headline)
                Spacer()
                Button { editing.toggle() } label: {
                    Label(editing ? "锁定" : "解锁编辑", systemImage: editing ? "lock.open" : "lock.fill")
                }
                .accessibilityIdentifier("wifi-edit-lock")
                .help(editing ? "锁定无线设置，保留当前草稿" : "解锁后可以修改无线设置")
            }
            Text(config.activeRegionPreset.map { "切换地区会更新国家码、Locale 和信道。当前地区为\($0.name)。" }
                 ?? "区域联动已关闭。国家码、Locale 和信道可独立设置。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            option("国家码", $config.security.wifiCountry, Self.countries, empty: countryFallback) { code in
                RegionPreset.all.first(where: { $0.id == code }).map { "\(code) · \($0.name)" } ?? code
            }.help("IO80211CountryCode")
            option("Wi-Fi Locale", $config.security.wifiLocale, Self.locales)
                .help("IO80211Locale")
            if editing, let preset = config.activeRegionPreset, config.security.wifiLocale != preset.wifiLocale {
                HStack {
                    Spacer()
                    Button("使用预设 \(preset.wifiLocale)") { config.applyRegionWiFiLocale() }
                        .buttonStyle(.link).controlSize(.small)
                }
            }
            option("PHY 模式", $config.security.wifiPhyModes, Self.modes)
                .help("Supported PHY Modes")
            Divider()
            channel("Wi-Fi 6E  ·  6 GHz 信道", $config.security.wifi6GHz)
            channel("5 GHz 扩展信道  ·  100–144", $config.security.wifi5GHzExt)
        }
        .onDisappear { editing = false }
    }

    @ViewBuilder
    private func channel(_ title: String, _ value: Binding<Bool>) -> some View {
        if editing {
            Toggle(title, isOn: value).toggleStyle(.checkbox)
        } else {
            HStack(spacing: 6) {
                Image(systemName: value.wrappedValue ? "checkmark.square.fill" : "square")
                    .foregroundStyle(value.wrappedValue ? Color.accentColor : Color.secondary)
                Text(title)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(value.wrappedValue ? "已勾选" : "未勾选")
        }
    }

    private func option(_ label: String, _ value: Binding<String>, _ choices: [String],
                        empty: String = "不修改", title: (String) -> String = { $0 }) -> some View {
        let current = value.wrappedValue
        let items = choices.map { (id: $0, label: title($0)) }
        return HStack(spacing: 12) {
            Text(label).foregroundStyle(.secondary).frame(width: 84, alignment: .leading)
            Spacer(minLength: 0)
            if editing {
                Picker(label, selection: value) {
                    Text(empty).tag("")
                    if !current.isEmpty && !choices.contains(current) {
                        Text("\(current)（原有值）").tag(current)
                    }
                    Divider()
                    ForEach(items, id: \.id) { item in Text(item.label).tag(item.id) }
                }
                .labelsHidden().pickerStyle(.menu).frame(maxWidth: 232)
            } else {
                Text(current.isEmpty ? empty : title(current))
                    .textSelection(.enabled).multilineTextAlignment(.trailing)
            }
        }.frame(minHeight: 24)
    }
}
