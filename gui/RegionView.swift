import SwiftUI

struct RegionFieldRow: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        }
        Divider()
    }
}

struct RegionPage: View {
    @ObservedObject var store: StudioController

    private var preset: RegionPreset? {
        RegionPreset.all.first { $0.id == store.selectedRegion }
    }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    heading("区域伪装", "一键切换设备销售地区与产地标识。")
                    retainBanner("仅覆盖 IOKit 设备树中的地区字段", "不影响系统语言、时区和网络配置。")

                    /* 开关 */
                    HStack {
                        Text("区域伪装").fontWeight(.semibold)
                        Spacer()
                        Toggle("启用", isOn: $store.config.region.enabled).toggleStyle(.switch).controlSize(.mini)
                    }

                    if store.config.region.enabled {
                        /* 地区下拉 */
                        VStack(alignment: .leading, spacing: 8) {
                            caption("目标地区")
                            Picker("选择地区", selection: $store.selectedRegion) {
                                ForEach(RegionPreset.all) { region in
                                    Text(region.name).tag(region.id)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .onChange(of: store.selectedRegion) { newID in
                                store.config.region.presetID = newID
                                /* 同步 SecurityConfig 中的 Wi-Fi 无线监管与信道绑定 */
                                store.config.security.wifiCountry = newID
                                if let preset = RegionPreset.all.first(where: { $0.id == newID }) {
                                    store.config.security.wifi5GHzExt = preset.wifi5GHzExt
                                    store.config.security.wifi6GHz = preset.wifi6GHz
                                }
                                store.message = "已选择「\(RegionPreset.all.first { $0.id == newID }?.name ?? "")」的区域标识配置（含 Wi-Fi 信道绑定）。"
                            }
                        }

                        if let preset {
                            Divider()

                            /* 覆盖的字段列表（只读） */
                            VStack(alignment: .leading, spacing: 6) {
                                Text("覆盖的标识字段").fontWeight(.semibold)
                                Text("以下字段将在注入时被替换为对应区域的值。字段值不允许手动修改。")
                                    .font(.caption).foregroundStyle(.secondary)

                                VStack(alignment: .leading, spacing: 4) {
                                    RegionFieldRow(label: "region-info（销售地区）", value: preset.regionInfo)
                                    RegionFieldRow(label: "country-of-origin（产地）", value: preset.countryOfOrigin)
                                    RegionFieldRow(label: "Wi-Fi 国家码（IO80211CountryCode）", value: preset.id)
                                    RegionFieldRow(label: "5GHz 信道 100–144（DFS）", value: preset.wifi5GHzExt ? "支持" : "不支持")
                                    RegionFieldRow(label: "6GHz / Wi-Fi 6E", value: preset.wifi6GHz ? "支持" : "不支持")
                                }
                                .padding(12)
                                .background(pageColor, in: RoundedRectangle(cornerRadius: 8))
                            }

                            Divider()

                            /* 参考信息 */
                            VStack(alignment: .leading, spacing: 6) {
                                Text("参考信息（不参与注入）").fontWeight(.semibold)
                                Text("以下为对应地区的典型系统设置，仅供参考。实际注入仅覆盖上方标识字段。")
                                    .font(.caption).foregroundStyle(.secondary)

                                VStack(alignment: .leading, spacing: 4) {
                                    RegionFieldRow(label: "AppleLocale", value: preset.localeID)
                                    RegionFieldRow(label: "AppleLanguages", value: preset.languages.joined(separator: "\n"))
                                    RegionFieldRow(label: "时区", value: preset.timezoneID)
                                    RegionFieldRow(label: "RegionCode", value: preset.regionCode)
                                }
                                .padding(12)
                                .background(pageColor, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    } else {
                        Text("开启后将自动覆盖设备树中的地区标识。").foregroundStyle(.secondary)
                    }
                }.padding(24)
            }
            Divider()
            /* 右侧说明面板 */
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Label("区域标识说明", systemImage: "info.circle").fontWeight(.semibold)
                    Text("覆盖范围").font(.title3).fontWeight(.semibold)
                    detail("region-info", "设备树中的销售地区字段（如 CH/A、LL/A）。同型号同地区的机器共享此值。")
                    detail("country-of-origin", "固件报告的产地信息（如 CHN）。仅在产品中可见，不代表地理位置。")
                    Divider()
                    Text("不与唯一标识冲突").font(.callout).fontWeight(.semibold)
                    Text("地区标识是同地区同型号多台设备共享的属性，修改它不会削弱设备唯一标识的保护效果。伪装的目的是打破「某地区某型号」的统计特征，而不是制造单台唯一性。")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    Text("覆盖方式").font(.callout).fontWeight(.semibold)
                    Text("通过 libspoof 在 IOKit 设备树属性读取层替换对应的 CFData 值。与序列号、UUID 等字段共存于同一注入流程。")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
            }.frame(width: 280).background(panelColor)
        }
    }
}
