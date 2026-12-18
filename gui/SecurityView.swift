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

                    group {
                        caption("Wi-Fi 无线国家码（IO80211CountryCode）")
                        TextField("如 US、CN、JP；留空不修改", text: $store.config.security.wifiCountry)
                        caption("Wi-Fi Locale（IO80211Locale）")
                        TextField("如 Unknown、USA；留空不修改", text: $store.config.security.wifiLocale)
                        caption("支持的 PHY 模式（Supported PHY Modes）")
                        TextField("如 a/b/g/n/ac/ax/be；留空不修改", text: $store.config.security.wifiPhyModes)
                        Toggle("支持 Wi-Fi 6E / 6GHz 信道", isOn: $store.config.security.wifi6GHz)
                        Text("开启后在支持信道列表中补充 6GHz 信道。选择地区时该开关会自动跟随地区预置值；手动修改后将以手动值为准。").font(.caption).foregroundStyle(.secondary)
                        Toggle("支持 5GHz 扩展信道 100–144", isOn: $store.config.security.wifi5GHzExt)
                        Text("开启后在支持信道列表中补充 5GHz 100–144 信道（DFS 频段）。选择地区时该开关会自动跟随地区预置值；手动修改后将以手动值为准。").font(.caption).foregroundStyle(.secondary)
                    }

                    Text("以上无线字段通过 libspoof 在 IOKit、CoreWLAN 与 Apple80211 读取层替换。system_profiler 的「Country Code」走 Apple80211Get，而「Supported Channels」通过 Apple80211CopyValue(0x1b) 注入缺失信道。")
                        .font(.caption).foregroundStyle(.secondary)
                }.textFieldStyle(.roundedBorder).padding(24)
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