# App Store 国家码检测方法与结果

普通应用、Dolos 注入进程和 Xcode 本地商店测试是三件不同的事。普通应用可以读到 `USA`，注入新加坡配置的进程可以读到 `SGP`，两者不矛盾。现在 Dolos 的新进程启动和已有进程附加都支持 StoreKit 1、StoreKit 2 国家码和商店编号替换；本次实测的 12 个地区均通过。

2026 年 12 月 27 日的记录来自 macOS 27.0.1（Apple Silicon）和 Xcode 27.1。下表区分普通应用、Xcode 本地商店测试和配置保存逻辑。需要验证 Dolos 注入进程时，请看下一节。

| 要确认的问题 | 方法 | 记录的结果 | 证据范围 |
|---|---|---|---|
| 普通应用当时读到哪个商店？ | 独立 macOS 应用，未加载本地测试配置 | StoreKit 2 返回 `USA`、`143441` | 该应用当时的商店读数，不能据此确定登录邮箱 |
| 只用系统命令能查到什么？ | `defaults read` 读取当前用户的本地偏好 | `143441-19,42`，前六位与上述 ID 一致 | 缓存旁证，可能缺失或过期 |
| Dolos 生成的配置在 Xcode 中是否生效？ | 独立测试进程加载各地区的 `.storekit` 文件 | 原测试记录中，12 个地区的会话与两个接口均符合预期 | 仅适用于加载文件的测试应用 |
| Dolos 能否正确生成和保存文件？ | 运行仓库控制器测试 | 本次复核通过 169 项检查 | 包含非商店项目，未调用 StoreKit |

2.0.9 复核重新执行了普通应用读取、缓存查询、控制器测试和下文的进程测试。12 个地区的 Xcode 本地 XCTest 结果沿用历史记录。Dolos 注入进程的实测见下一节，它与这些历史记录分开统计。

## 在 CLI 核对保存的地区与实际读数

在仓库根目录执行 `make storefront`，或者使用新版终端组件：

```bash
"$HOME/Library/Application Support/dolos/Terminal/dolos-run" --storefront
```

该命令遵循 `DOLOS_CONFIG`，不会写入用户配置。它通过同一条终端启动路径运行随附的 `StorefrontProbe.app`，分别打印配置和两个接口的读数。如果任一接口缺值、两者不一致或与启用的预设不符，命令以非零状态退出。关闭总开关或区域开关时，配置显示 `disabled`，仍保留实测读数。

本机新加坡配置实测如下。

| 查询入口 | 国家码 | 商店标识 |
|---|---|---|
| `dolos-run --storefront` 的 StoreKit 2 | SGP | `143464` |
| 同一测试进程的 StoreKit 1 | SGP | `143464-19,13` |
| 将同一可执行文件移出应用包独立运行 | `nil` | `nil` |
| 通过 `dolos-run` 执行 `defaults read` | 未提供 | `143441-19,42` |

最后一行来自系统偏好缓存。该缓存不能判断 Dolos 的 StoreKit 测试结果。第三方 CLI 可能自行读取缓存或启动其他进程，需单独确认它的读取路径。

## Dolos 注入进程的商店国家码

从 2.0.9 起，保存配置时只写 `config.json` 和历史记录。`region.presetID` 决定商店地区，总开关和区域开关都开启时，主配置内的 `storeKit` 保存相应的 Xcode 配置快照。程序不再依赖 `config.json.storekit`。切换预设、读取旧配置和恢复历史时，均以区域预设为准。

Dolos 测试进程中，StoreKit 1 和 StoreKit 2 的国家码和商店编号随地区一起变化。新加坡的实测结果是 `SGP`、`143464`，旧接口返回 `143464-19,13`，保留了原有后缀。关闭开关或不加载 Dolos 时，应用读取原值。Apple 账户、系统缓存、网络请求和真实商店内容均不受影响。切换配置后请重启测试程序或重新连接已有进程。

### 本次实测

测试使用带 `Info.plist`、Bundle ID 和本地签名的临时 macOS 应用，**没有创建 `SKTestSession`，也没有加载 `.storekit` 文件**。启动模式逐个地区启动全新进程；附加模式先确认 StoreKit 1、2 已读到 `USA`，再附加新加坡配置。

| 检查对象 | 方法 | 实际结果 |
|---|---|---|
| 未加载 Dolos 配置的普通应用 | 读取 `Storefront.current?.countryCode` 和 `SKPaymentQueue.default().storefront?.countryCode` | 两个接口均返回 `USA`，StoreKit 2 的 ID 为 `143441` |
| 新进程启动注入 | 逐个地区使用 `spoofwrap --storefront-country` 启动独立应用，先读 StoreKit 2，等待 800 毫秒后读 StoreKit 1 | 下表 12 个地区的两个接口全部符合预期 |
| CLI 读取已保存的区域 | 每个地区生成独立的临时 `config.json`，通过终端自动应用实际使用的 `dolos-run` 启动同一个独立应用 | 12 个地区的 StoreKit 1、2 国家码和商店编号与启动注入一致；不会读写用户的正式配置 |
| 已有进程附加 | 对已读到 `USA` 的应用附加 `SPOOF_STOREFRONT_COUNTRY_CODE=SGP`，再次读取 | 两个接口均返回 `SGP`；断开连接后目标进程仍在运行 |
| 不配置或配置非法值 | 不设置国家码，或使用超过三个大写字母的手动值 | 保留未注入时的原始读数 |
| 配置生成 | 运行 `gui/ControllerTests.swift` | `PASS: 169 controller and persistence checks`；包含 12 个地区的注入值和独立 Wi-Fi、语言覆盖 |

| 地区 | 预设 | 预期国家码 | 启动注入：StoreKit 2 | 启动注入：StoreKit 1 | 两个接口的商店编号 |
|---|---|---|---|---|---|
| 美国 | US | USA | USA | USA | 143441 |
| 中国大陆 | CN | CHN | CHN | CHN | 143465 |
| 新加坡 | SG | SGP | SGP | SGP | 143464 |
| 日本 | JP | JPN | JPN | JPN | 143462 |
| 香港 | HK | HKG | HKG | HKG | 143463 |
| 韩国 | KR | KOR | KOR | KOR | 143466 |
| 澳大利亚 | AU | AUS | AUS | AUS | 143460 |
| 英国 | GB | GBR | GBR | GBR | 143444 |
| 德国 | DE | DEU | DEU | DEU | 143443 |
| 法国 | FR | FRA | FRA | FRA | 143442 |
| 加拿大 | CA | CAN | CAN | CAN | 143455 |
| 台湾 | TW | TWN | TWN | TWN | 143470 |

### 如何复测注入进程

在仓库根目录执行：

```bash
make test-storefront
```

命令会先重建应用，再用临时应用运行上述启动、CLI 和附加测试。它需要本机已安装 Frida 的 `gui/.venv/bin/python3`，以及 Xcode Command Line Tools。成功时输出下面三行（第二行同时包含 `spoofwrap` 和 `dolos-run` 两条新进程链路）：

```text
PASS: dolos-run --storefront, 12 presets, both switches and read-only config
PASS: launch and CLI StoreKit 1/2 country and ID, 12 presets, fresh processes and unchanged baseline
PASS: attach StoreKit 1/2 country and ID changed USA -> SGP; detach restored original values
```

第三行的原始值是本机实际读数，不应硬编码成预期。应用初始读取可能为 `nil`，测试会等待商店信息。缺失值和任意接口不一致都会使测试失败，不能用预设补填。测试源码是 [storefront_probe.swift](../tests/storefront_probe.swift)、[storefront_config.swift](../tests/storefront_config.swift) 和 [test_storefront.py](../tests/test_storefront.py)。

## 普通应用的商店读数

### 首次读取与打包后的结果

此前先运行了独立 Swift 命令行可执行文件，再运行带 `Info.plist`、Bundle ID 和本地签名的临时 macOS 应用。两次均未加载 `.storekit`，未创建 `SKTestSession`。

| 运行方式 | StoreKit 2 | StoreKit 1 |
|---|---|---|
| 独立命令行可执行文件 | `nil`，输出 `No storefront` | 未查询 |
| 临时应用包中的可执行文件 | `countryCode = USA`，`id = 143441` | 仅查询一次，返回 `nil`，输出 `No SK1 storefront` |

两次结果不同，尚不能确定由打包、签名还是查询时机造成。这里没有对旧接口做延迟重试。后文的 800 毫秒等待只用于 Xcode 本地测试。单次 `nil` 表示当时没有可用读数，不能断定用户未登录。

### 如何复查普通应用

在自己的 macOS 应用中，将 **Product → Scheme → Edit Scheme → Run → Options → StoreKit Configuration** 设为 **None**，结束上一次测试进程后重新启动。确认应用没有创建本地测试会话。在启动完成后调用一次 `await reportStorefront()`，记录两个接口的原始结果。

```swift
import StoreKit

@MainActor
func reportStorefront() async {
    if let store = await Storefront.current {
        print("StoreKit", store.countryCode, store.id)
    } else {
        print("No storefront")
    }
    if let legacy = SKPaymentQueue.default().storefront {
        print("SK1", legacy.countryCode, legacy.identifier)
    } else {
        print("No SK1 storefront")
    }
}
```

新代码优先使用 Apple 的 [Storefront.current](https://developer.apple.com/documentation/storekit/storefront/current)。[countryCode](https://developer.apple.com/documentation/storekit/storefront/countrycode) 是三字母国家或地区代码，[id](https://developer.apple.com/documentation/storekit/storefront/id) 是商店标识符。两个字段都不包含账号身份。此前界面核对只确认了 App Store 与「媒体与购买项目」的显示名称一致，未单独核实购买账户邮箱。系统「语言与地区」显示的新加坡也不能替代商店读数。

## 只用 macOS 内置命令复查缓存

下面两条命令只读取当前用户的本地偏好，无需打开界面、编译应用或创建脚本。先保留原始值，再提取数字。

```bash
/usr/bin/defaults read com.apple.itunesstored AccountsNotificationPlugin.ActiveStorefrontIdentifier
/usr/bin/defaults read com.apple.itunesstored AccountsNotificationPlugin.ActiveStorefrontIdentifier | /usr/bin/grep -Eo '^[0-9]{6}'
```

此前查询和本次复核均得到以下两行。

```text
143441-19,42
143441
```

本机的 `143441` 与普通应用读取的美国商店 ID 一致。命令本身不会返回 `USA`。前六位的提取方式仅适用于本次观察到的格式，未对 `-19,42` 作解释。这个偏好键没有公开的稳定性保证。若键不存在、格式变化或缓存与接口不一致，应保留原始结果，重新核对普通应用的 StoreKit 读数。不要用系统地区、Wi-Fi 国家码或 Dolos 预设补填缺失值。

## Xcode 本地商店测试

### 检测了哪些值

以新加坡为例，Dolos 使用两字母地区标识 `SG`，Apple 的商店接口使用三字母国家码 `SGP`（ISO 3166-1 alpha-3）。测试先按独立的预期表核对文件，再检查 Apple 的测试会话和两个应用接口。只有三个运行时读数都等于预期值，才判定该地区通过。

| 检查对象 | 读取方式 | 能确认什么 |
|---|---|---|
| Dolos 生成的文件 | 解析 `.storekit` 文件中的 `settings._storefront` | 所选地区已正确写入文件 |
| Apple 本地测试会话 | 用 `SKTestSession(contentsOf:)` 加载文件，调用 `resetToDefaultState()` 后读取 `session.storefront` | 测试会话采用了文件中的默认商店 |
| StoreKit 2 | `await Storefront.current?.countryCode` | 测试应用从当前商店接口实际读到的国家码 |
| StoreKit 1 | 在主线程读取 `SKPaymentQueue.default().storefront?.countryCode` | 测试应用从旧版支付队列接口实际读到的国家码 |

最终测试直接加载 [Dolos 生成的配置](../gui/Model.swift)，没有给 `session.storefront` 手动赋值。这样能发现文件里的国家码写错、测试会话沿用旧值以及应用接口未更新等问题。Dolos 界面显示的预览和「区域诊断」中的时区、语言读数都不计入 StoreKit 实测。

### 12 个地区的实测结果

表中最后三列是同一地区在独立测试进程里的实际读数。StoreKit 1 一列记录加载后的第二次读取，首次读取曾返回 `nil`（暂时没有值）。

| 地区 | 预设 | 预期国家码 | 测试会话 | StoreKit 2 | StoreKit 1 |
|---|---|---|---|---|---|---|
| 美国 | US | USA | USA | USA | USA |
| 中国大陆 | CN | CHN | CHN | CHN | CHN |
| 新加坡 | SG | SGP | SGP | SGP | SGP |
| 日本 | JP | JPN | JPN | JPN | JPN |
| 香港 | HK | HKG | HKG | HKG | HKG |
| 韩国 | KR | KOR | KOR | KOR | KOR |
| 澳大利亚 | AU | AUS | AUS | AUS | AUS |
| 英国 | GB | GBR | GBR | GBR | GBR |
| 德国 | DE | DEU | DEU | DEU | DEU |
| 法国 | FR | FRA | FRA | FRA | FRA |
| 加拿大 | CA | CAN | CAN | CAN | CAN |
| 台湾 | TW | TWN | TWN | TWN | TWN |

### 如何复测本地测试商店的返回值

本次使用临时 macOS 应用和由它托管的 XCTest 单元测试。临时工程和原始日志已清理，仓库中的控制器测试不会自动运行这两个 StoreKit 接口。下面以新加坡为例复现一次独立测试。

1. 在 Dolos「区域与语言」中开启总开关和区域设置，选择新加坡并按 ⌘S。点击「导出 Xcode 测试配置…」，将快照保存为 `Dolos-SGP.storekit`。确认 `settings._storefront` 为 `SGP`，`settings._locale` 为 `zh_SG`。后续切换地区时需要重新导出，已导出的文件不会自动更新。
2. 在 Xcode 中创建一个带单元测试的 macOS App。确认单元测试目标的 Host Application 指向这个 App，并使用 XCTest。将上一步的文件作为原地引用添加到单元测试目标，确认它出现在该目标的 **Build Phases → Copy Bundle Resources** 中。示例直接从编译后的测试包加载文件，导出新快照后重新构建测试目标。
3. 将下面的代码放入单元测试目标，运行 `testStorefront`。如果配置文件使用自定义名称，将 `Dolos-SGP` 换成去掉末尾 `.storekit` 后的文件名。三个断言都应通过。
4. 复测其他地区时，在 Dolos 切换地区并保存，重新导出并确认测试项目引用的文件已更新。按表格修改 `expected`，停止上次测试并重新运行。批量复测时，每个地区单独启动一次测试进程。

```swift
import Foundation
import StoreKit
import StoreKitTest
import XCTest

final class StorefrontTests: XCTestCase {
    func testStorefront() async throws {
        let expected = "SGP"
        let file = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "Dolos-SGP", withExtension: "storekit"
        ))
        let session = try SKTestSession(contentsOf: file)
        session.resetToDefaultState()
        XCTAssertEqual(session.storefront, expected)

        let current = await Storefront.current?.countryCode
        XCTAssertEqual(current, expected)

        _ = await MainActor.run { SKPaymentQueue.default().storefront }
        try await Task.sleep(nanoseconds: 800_000_000)
        let legacy = await MainActor.run {
            SKPaymentQueue.default().storefront?.countryCode
        }
        XCTAssertEqual(legacy, expected)
    }
}
```

### 读数不一致时如何排查

本次测试观察到以下三种情况。复测时应保留实际读数，缺失值不能算作通过。

| 现象 | 本次观察与处理 |
|---|---|
| 测试会话沿用上次的国家码 | 曾手动指定过 `SGP`，随后加载日本配置仍读到 `SGP`。调用 `resetToDefaultState()` 后读到 `JPN`。只在独立测试会话中重置，以免影响同一会话的其他测试设置。 |
| 会话已经切换，StoreKit 2 仍返回旧值 | 同一进程中先测澳大利亚再测加拿大，测试会话读到 `CAN`，应用仍读到 `AUS`。改成每个地区启动一个新进程后，两者一致。 |
| StoreKit 1 首次返回 `nil` | 本机首次读取后等待 800 毫秒再读，12 个地区均得到预期值。这个等待时间只记录本次实验条件，其他机器可能需要更长时间。旧接口已弃用，新代码优先使用 StoreKit 2。 |

## 如何单独检查 Dolos 的保存逻辑

[控制器测试](../gui/ControllerTests.swift) 用临时配置检查 12 个预设的国家码和地区格式，也检查手动修改 Wi-Fi 国家码、自定义语言地区、关闭开关、载入历史草稿、恢复历史、保存失败和保护手动编辑的测试文件。这些检查能定位写入问题，无需启动 Xcode 测试应用。

在仓库根目录运行以下命令。本次输出为 `PASS: 169 controller and persistence checks`，其中包含与商店无关的项目。

```bash
mkdir -p gui/build
xcrun swiftc -swift-version 5 -import-objc-header region_locale.h \
  gui/Model.swift gui/TerminalIntegration.swift gui/Controller.swift \
  gui/ControllerTests.swift -framework AppKit -o gui/build/controller-tests &&
  ./gui/build/controller-tests
```
