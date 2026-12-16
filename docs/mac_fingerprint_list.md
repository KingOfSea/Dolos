# 本机唯一标识清单

机器：MacBook Pro（Mac15,7，M3 Pro，型号 MRW13CH/A）。整理日期：2026-12-11。

所有值都是在本机实际查询得到的。"真实值"是去掉 `DYLD_INSERT_LIBRARIES` 后读到的值；"当前终端是否被改"是在当前终端（注入了 dolos 的 `libspoof.dylib`）里再读一遍后对比的结果。

查询脚本：同目录下的 `mac_fingerprint_query.sh`。

- 当前终端运行（会读到被改后的值）：`zsh mac_fingerprint_query.sh`
- 读真实值：`env -u DYLD_INSERT_LIBRARIES zsh mac_fingerprint_query.sh`

## 一、芯片 / 主板（最稳定，重装系统不变）

| 标识 | 真实值 | 查询方式 | 当前终端是否被改 |
|---|---|---|---|
| ECID | `0x000819E60188001C` | `ioreg -p IODeviceTree -n chosen -l` 的 `unique-chip-id`（8 字节小端序）；`MGCopyAnswer("UniqueChipID")` | 否 |
| Provisioning UDID | `00006030-000819E60188001C` | `system_profiler SPHardwareDataType`；`MGCopyAnswer("UniqueDeviceID")` | 否 |
| 序列号 | `Y0V65NV2ML` | `ioreg -rd1 -c IOPlatformExpertDevice` 的 `IOPlatformSerialNumber`；设备树 `/chosen` 的 `serial-number`；`system_profiler SPHardwareDataType`；`MGCopyAnswer("SerialNumber")` | **是**，改成 `C02U5K2A2EDH` |
| 硬件 UUID | `4C286A7F-B52B-558E-86B7-20D90AC101F6` | `IOPlatformExpertDevice` 的 `IOPlatformUUID`；`system_profiler SPHardwareDataType` | **是**，改成 `3B6B5016-FA91-456E-B59C-5E9451C1BE29` |
| 主板序列号（MLB） | `C02H1B001TC0000H6R` | 设备树 `/chosen` 的 `mlb-serial-number`（ASCII，以 hex 存储） | **是**，改成 `BE24WOFSJPQACOX8R` |

换主板（官方维修）时，ECID、UDID、硬件 UUID、主板序列号一般都会变；序列号通常会被写回原值。这一点是一般情况，本机无法验证。

## 二、Wi-Fi 与蓝牙（出厂地址及格式要求）

| 标识 | 真实值 | 查询方式 | 当前终端是否被改 |
|---|---|---|---|
| Wi-Fi 出厂 MAC（`local-mac-address`） | `60:3e:5f:52:90:76` | 设备树 `wlan` 节点；`AppleBCMWLANBusInterfacePCIe` 节点；`networksetup -getmacaddress Wi-Fi` | **是**，改成 `02:83:0b:fc:ed:ee` |
| Wi-Fi 出厂 MAC（`mac-address-wifi0`） | `60:3e:5f:52:90:76` | 设备树 `/chosen` 节点：`ioreg -a -p IODeviceTree -n chosen \| plutil -p - \| grep mac-address-wifi0` | 否 |
| 蓝牙 MAC（控制器公共／出厂地址） | `60:3e:5f:4d:e6:eb` | 设备树 `bluetooth` 节点的 `local-mac-address`；`/chosen` 的 `mac-address-bluetooth0`；`system_profiler SPBluetoothDataType` | 否 |

### Wi-Fi 与蓝牙的关联及待实现要求（2026-12-11 补充）

本机真实 Wi-Fi 与蓝牙地址的前三字节都是 `60:3E:5F`，后三字节不同。前三字节是 24 位 OUI（组织唯一标识符），这里表示 Apple 厂商前缀。共享前缀不等于共享完整 MAC；本机这一关系已纳入项目要求，但不据此断言所有 Apple 产品都满足相同关系。

| 项目 | 文档约定 |
| --- | --- |
| 新增蓝牙 MAC 字段 | 独立记录蓝牙控制器的公共／出厂地址，不能与 Wi-Fi MAC 共用一个完整值；蓝牙 LE 随机地址及扫描到的外设地址不在此范围 |
| 修正真实 Wi-Fi MAC 格式 | 原始值为 6 字节；标准文本为 `AA:BB:CC:DD:EE:FF`，六组两位十六进制，共 17 字符；前三字节必须是候选表中的 Apple OUI，后三字节为该接口的地址后缀 |
| 两个字段的关系 | Wi-Fi 和蓝牙选用同一个 Apple OUI，后三字节分别生成，两个完整地址必须不同；不设固定尾缀，也不假设两者相邻或具有固定差值 |
| 地址位约束 | 本项目的出厂／公共地址候选满足首字节 `(b0 & 0x03) == 0`；保留候选 OUI，不再按本地管理地址规则强制设置 `0x02` 位，否则会改变 Apple 前缀 |
| 保存与修改 | 共用 OUI 和两个后缀一并持久化，启动沿用上次值；只生成一个字段时保留共用 OUI，只更改对应后缀；更换共用 OUI 应作为明确的两字段联动操作 |
| 查询一致性 | Wi-Fi 的各条出厂地址查询路径应返回同一 Wi-Fi 值，蓝牙各条控制器地址查询路径应返回同一蓝牙值；二者共享前缀但完整值不同 |
| 适用范围 | 不把这套出厂地址规则套到当前私有 Wi-Fi 地址、有线／雷雳的本地分配地址、蓝牙 LE 随机地址或系统隐私占位值 `02:00:00:00:00:00` |

OUI 数据来自用户提供的 [apple_oui_since2023.json](apple_oui_since2023.json)。本次校验共 **500 个不重复的 24 位前缀**，2023／2024／2025／2026 年分组分别为 **100／140／140／120** 个；本机 `60:3E:5F` 位于 2023 分组。`prefix`、`hyphen`、`hex` 是同一前缀的三种表示，`by_year` 与明细 `prefixes` 已核对一致。

文件中的 `year` 指该前缀首次出现在所比较的 Wireshark 厂商表历史版本中的年份，**不是 IEEE 官方登记日期，也不是设备生产年份**；候选表不区分 Mac、iPhone 等机型。本文将它作为项目指定的候选集合，不把它当作全部 Apple OUI 或按生产年份划分的完整列表。

以上仅更新文档，属于待实现要求。表格中此前 `02:` 开头的伪造值和“否”仍是原采集记录，不表示程序已经支持蓝牙字段或 Apple OUI 配对规则；详细约束见 [调研报告第 3 节](docs/Mac设备标识关联性与格式调研报告.md)。

## 三、部件序列号（重装系统不变，换对应部件会变）

| 部件 | 真实值 | 查询方式 | 当前终端是否被改 |
|---|---|---|---|
| SSD | `0ba0223441087632` | `ioreg -r -c AppleANS3CGv2Controller -l` 的 `Serial Number`；`system_profiler SPNVMeDataType` | 否 |
| 电池 | `F5DGZZ002GJ00000EA` | `ioreg -r -c AppleSmartBattery` 的 `Serial` | 否 |
| 屏幕盖板 | `DCN3477003V278WAR` | 设备树 `coverglass-serial-number` | 否 |
| 屏幕面板 | `DCN3477003V278WAR+000000002218F3+PROD+…` | IOService 平面的 `raw-panel-serial-number` | 否 |
| 环境光传感器 | `07010A8A31331E7C` | 设备树 `ambient-light-sensor-serial-num` | 否 |
| 内置键盘/触控板 | `FM7H0Q0021300003MF+ARMT` | `ioreg -r -c AppleDeviceManagementHIDEventService -l` 的 `SerialNumber` | 否 |
| Touch ID 传感器 | `02196079ded08828d89a8f410b0200d1` | `ioreg -r -c AppleSandDollar -l` 的 `SerialNumber` | 否 |
| 摄像头 | `1FD4B3A2-236E-492B-8CE5-255DD288CE50` | `system_profiler SPCameraDataType` 的 `Unique ID` | 否（重装后是否不变，未验证） |

## 四、本地分配的有线/雷雳 MAC（是否长期不变未验证）

| 接口 | 真实值 | 查询方式 | 当前终端是否被改 |
|---|---|---|---|
| 雷雳 1 / 2 / 3（en1–en3） | `36:03:f4:8d:1c:80` / `:84` / `:88` | `networksetup -listallhardwareports`；`ifconfig` | **是**，改成 `02:` 开头 |
| 有线适配器（en4 / en5 / en26） | `6a:c3:40:51:70:82` / `:83` / `:84` | 同上 | **是**，改成 `02:` 开头 |

这两组的第一个字节都设了"本地分配"位，不是厂商出厂地址。

## 五、系统 / 软件层（重装系统或改设置会变，只能辅助识别）

| 标识 | 当前值 | 查询方式 | 何时变化 |
|---|---|---|---|
| 数据卷 Volume UUID | `BB8DA109-AD10-4695-978B-9E058819D29B` | `diskutil info /System/Volumes/Data` | 抹盘重装 |
| 系统首次设置完成时间 | 2024-01-18 16:12:50 | `stat -f '%SB' /var/db/.AppleSetupDone` | 重装 |
| 电脑名称 | `MacBook Pro (2)` | `scutil --get ComputerName` | 用户可随时修改 |
| 本地主机名 | `VirusWaring` | `scutil --get LocalHostName` | 用户可随时修改 |
| Wi-Fi 当前地址 | `1a:fc:e9:c9:5b:c6` | `ifconfig en0` | 私有 Wi-Fi 地址，按网络随机生成，会轮换 |

## 六、地区相关标识（同地区同型号的机器都一样，只能辅助核对，不能唯一识别设备）

| 标识 | 本机值 | 查询方式 |
|---|---|---|
| region-info | `CH/A` | 设备树 `region-info`（hex 编码 ASCII）：`ioreg -l -p IODeviceTree -w0 \| grep '"region-info"' \| sed 's/.*= <//; s/>.*//' \| xxd -r -p \| tr -d '\0'` |
| model-number | `MRW13` | 设备树 `model-number`，同上解码方式 |
| regulatory-model-number | `A2991` | 设备树 `regulatory-model-number`，同上解码方式 |
| 完整销售型号 | `MRW13CH/A` | `system_profiler SPHardwareDataType` 的 Model Number |
| product-description | `MacBook Pro (16-inch, Nov 2023)` | 设备树 `product-description` |
| RegionCode / RegionInfo | `CH` / `CH/A` | `MGCopyAnswer("RegionCode")` / `MGCopyAnswer("RegionInfo")` |
| RegulatoryModelNumber / ModelNumber | `A2991` / `MRW13` | `MGCopyAnswer(...)`，私有 API |
| Model Identifier | `Mac15,7` | `system_profiler SPHardwareDataType`；`ioreg -rd1 -c IOPlatformExpertDevice` 的 `model` |

含义：`MRW13` 是基础型号，各地区共用；`CH` 是中国大陆地区代码（`/A` 为首发版本）；`A2991` 是监管认证型号；`MRW13CH/A` 是完整销售型号，保修查询显示的就是它。这些值在当前终端下没有被改动。

## 不能单独作为唯一标识的项

- 芯片 ID `0x6030`、型号 `MRW13`、监管型号 `A2991`、地区 `CH/A`、`board-id`：同型号的机器都一样。
- `kern.uuid`：是内核版本的 UUID，同版本系统都一样。
- `kern.bootsessionuuid`：每次开机都会变。
- 设备树 `dp855@0` 节点的 `ecid`：是主板上另一颗控制器芯片的编号，不是 SoC 的 ECID。
- `UsbAppleDeviceECID`、`USB Serial Number`（`00008130001A34A12620001C`）：属于当前 USB 连接的 iPhone，不是这台 Mac 的。

## 当前终端的伪造情况汇总

被改的只有 5 类：序列号、硬件 UUID、主板序列号、Wi-Fi 的 `local-mac-address`、雷雳和有线 MAC。

其余标识都是真实值，包括 ECID、Provisioning UDID、`/chosen` 下的 `mac-address-wifi0`、蓝牙 MAC，以及所有部件序列号。
