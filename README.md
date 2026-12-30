# dolos

在 macOS 上替换**指定进程**通过已覆盖 API 读取的硬件/系统标识。普通进程的网络 API MAC 返回值与隐私占位值保持原样；可单独启用 ifconfig 的输出替换。
只改目标进程自己看到的结果，不改系统、不改注册表、不需要重启。

## 文件

| 文件 | 作用 |
|---|---|
| `spoof.c` → `libspoof.dylib` | 核心注入库，用 dyld `__DATA,__interpose` 替换 API |
| `spoof_objc.m` | ObjC 运行时钩子（CoreWLAN、MDM、NSXPCConnection 等） |
| `spoofwrap.c` → `spoofwrap` | 启动器，把 dylib 注入 `DYLD_INSERT_LIBRARIES` 后 exec 目标 |
| `tests/region_probe.c` → `region_probe` | 供 GUI 与独立区域回归使用的只读探针 |
| `probe.c` → `probe` | 探针，把所有读指纹的路径各走一遍 |
| `test.sh` | 端到端回归（含网络原值保留与 IOKit 属性） |
| `frida/spoof.js` | 给已经在运行的进程用（attach / spawn） |
| `gui/` | Dolos 原生 macOS 应用（SwiftUI + AppKit） |

## 快速开始

图形界面：双击「dist/Dolos.app」。支持规则生成、配置持久化、系统程序选择器、新进程启动与已有进程附加。「终端自动应用」可注册 claude、codex 等 zsh 命令：以后照常在终端输入命令，自动使用保存的标识，GUI 无需保持运行。「调用日志」按日期记录进程名、最终调用程序、PID、API 方法、指纹字段和替换后的返回字段，支持搜索，静默保存到配置目录的 `CallLogs`，不污染目标控制台，也不记录替换前的真实值。工具栏可在 Finder 中定位当前配置。侧栏底部有**总开关**（关闭并保存后新启动的程序直接运行）和**外观切换**（日间/夜间/跟随系统）。升级与使用方式见 [GUI 说明](gui/README.md)，另有 [原生截图和离线交互稿](docs/Dolos-UI/README.md)。

```bash
make          # 构建 dylib + 启动器 + 探针
./test.sh     # 引擎回归

# 一行注入所有字段
./spoofwrap \
  -u 7E3A9C10-4B2D-4F58-9A61-0C5D2E8F1B33 \
  -s C02XFAKE1234 \
  -b FAKEMLB0001 \
  -o MacFakeXX1 \
  -n fake.local \
  -d AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE \
  -m 02:11:22:33:44:55 \
  -- /path/to/tool args...
```

也可以直接 export 环境变量：

```bash
export SPOOF_UUID=...
export SPOOF_SERIAL=...
export SPOOF_MLB=...
export SPOOF_MODEL=MacFakeXX1
export SPOOF_HOSTNAME=fake.local
export SPOOF_DISK_UUID=AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE
export SPOOF_MAC=02:11:22:33:44:55
export DYLD_INSERT_LIBRARIES=$PWD/libspoof.dylib
./your-tool
```

## 构建应用

需要 Xcode Command Line Tools 与 Python 3。在 `dolos` 目录下执行：

```bash
bash gui/build.sh               # 构建引擎 + GUI，输出到 dist/Dolos.app
```

构建只生成项目里的 `dist/Dolos.app`。启动新版应用时，Dolos 会检查已有终端注册，按文件内容和权限同步 `dolos-run`、`spoofwrap`、`libspoof.dylib` 和 `StorefrontProbe.app`。没有已注册命令时跳过同步。自动同步保留配置、命令绑定、`commands.zsh` 和 `.zshrc`。请重新启动相关命令，已运行的进程会继续使用原有设置。

若需重新生成命令函数或重试同步，在「终端自动应用」点击「刷新终端组件」，或在仓库根目录执行以下命令，然后新开终端。手动刷新保留原有绑定和 `.zshrc`。

~~~bash
"dist/Dolos.app/Contents/Resources/Engine/dolos-run" --refresh-engine
~~~

旧终端窗口保留已加载的旧函数。新版函数不会结束其他会话或删除 shell 快照。

附加模式所需的 Frida 会在应用启动时自动安装到 `~/Library/Application Support/dolos/Frida`，无需手动执行安装脚本或填写 Python 路径。首次准备需要联网和本机 Python 3；界面显示检测 Python、创建环境、下载、安装和验证五个步骤，下载阶段按实际接收字节显示大小与百分比，失败时可一键重试。已有可用的自定义 Python 会继续使用。

`gui/setup-frida.sh` 仅保留给源码测试使用，它仍会在 `gui/.venv` 中安装 Frida。

应用内置启动器、探针与两个引擎库。附加引擎在构建时从 `spoof.c` 和 `spoof_objc.m` 自动生成，不修改原始文件。运行限制详见 [GUI 说明](gui/README.md#运行限制)。

在仓库根目录运行 `make storefront`，可对照已保存的地区与 Dolos 测试进程实际读到的国家码和商店 ID。安装了新版终端组件后，也可直接执行：

```bash
"$HOME/Library/Application Support/dolos/Terminal/dolos-run" --storefront
```

`configured_*` 表示已保存的有效设置，`storekit1_*` 和 `storekit2_*` 来自独立的 StoreKit 测试应用。结果不一致或缺失时命令以非零状态退出。系统命令 `defaults read` 查询的是当前用户的商店缓存，可能仍显示美国。

主配置 `config.json` 中的 `region.presetID` 决定测试进程通过 StoreKit 1、StoreKit 2 读到的国家码和商店 ID。保存时生成的 `storeKit` 对象与地区一起写入主配置，Xcode 测试文件可按需导出。Apple 账户、系统商店缓存和网络请求保持原值。12 个地区的启动与附加实测见 [App Store 国家码检测方法与结果](docs/App%20Store%20国家码检测方法与结果.md)，复测命令为 `make test-storefront`。

## 区域诊断与回归

在「区域与语言」页点击「运行诊断」。内置探针使用当前编辑的区域配置，无需保存，也不启动选中的应用。面板分别显示各项的预期值和读取结果。切换配置后需重新诊断。

在仓库根目录执行 `make test-region` 可单独运行区域回归。该命令使用临时配置测试 GUI 启动方案、终端启动方案和命令行参数，检查语言顺序、POSIX 地区、时区偏移和异常退出处理。文件探针分别使用东京和 UTC，直接对照目标 zoneinfo 的设备号、inode 和文件内容。`make test` 也包含这些测试。

区域诊断区分 `CFLocaleCopyCurrent()` 和偏好中的 `AppleLocale`。两者可能不同。例如，本机日本预设下前者返回 `en_US`，后者返回 `ja_JP`。日本用例会检验诊断能否正确标出差异，测试通过不代表所有框架都返回同一地区。删除当前进程的 `TZ` 后调用 `tzset()` 与清空环境后启动新进程是不同情形，后者未验证。系统城市记录和原始偏好文件保留系统值。

## spoofwrap 参数

区域预设除销售地区与 Wi-Fi 信道外，还可单独启用进程时区、AppleLocale 和首选语言。终端自动应用与新进程启动均只改变目标进程及其成功继承环境的子进程，不修改本机时区、系统语言或 `/etc/localtime`。关闭这些选项时保留原值。

- GUI、终端自动应用和 `spoofwrap` 共用 POSIX 地区转换规则。启用地区格式时优先采用解析后的 Locale，否则采用首选语言第一项。语言和地区转换为 `语言_地区.UTF-8`，例如 `zh-Hant-TW` 转为 `zh_TW.UTF-8`。两项均关闭时保留原来的 `LANG` 和 `LC_ALL`。实际可用地区取决于本机安装情况，诊断会检查 `setlocale()`。
- Foundation / CoreFoundation 的 `Locale.current`、`TimeZone.current`、`CFPreferencesCopyAppValue`、`CFLocaleCopyPreferredLanguages` 等读取由引擎覆盖。`defaults read -g` 使用的批量、单键容器偏好接口也覆盖 `AppleLocale` 和 `AppleLanguages`。
- 开启时区后，`/etc/localtime` 在目标进程内映射到系统已安装的对应 zoneinfo。`readlink`、常见 `realpath`、`open`、`stat` 和 `*at` 变体保持一致，Python 直接解析 TZif 文件、清除 `TZ` 后执行 `tzset()` 也不会回退到真实系统时区。`unsetenv("TZ")` 仍按 POSIX 语义生效；随后 `tzset()` 可以恢复目标 `TZ`，不能据此判断系统配置泄漏。
- Swift Foundation 的 `URL.resolvingSymlinksInPath()` 在新版 macOS 中不经过 libc `realpath` 或 Objective-C 的同名接口，目前不承诺覆盖这一条特殊路径。
- 时区使用 IANA 标识，例如 `America/New_York`；Locale 使用 `en_US`；语言使用有序 BCP 47 列表，例如 `en-US,zh-Hans-US`。
- 已运行的进程必须重新启动；其他守护进程、直接系统调用、未注入 Helper，以及明确读取真实 `/var/db/timezone/zoneinfo/...` 路径的结果不在覆盖范围内。

| 参数 | 环境变量 | 作用 |
|---|---|---|
| `-u UUID` | `SPOOF_UUID` | IOPlatformUUID / gethostuuid |
| `-s SERIAL` | `SPOOF_SERIAL` | IOPlatformSerialNumber（CFString + CFData 两种形态） |
| `-b MLB` | `SPOOF_MLB` | mlb-serial-number（主板序列号） |
| `-o MODEL` | `SPOOF_MODEL` | hw.model / hw.machine / IOKit model |
| `-n HOSTNAME` | `SPOOF_HOSTNAME` | gethostname / kern.hostname |
| `-d DISK_UUID` | `SPOOF_DISK_UUID` | IOMedia UUID / getattrlist(ATTR_VOL_UUID) |
| `-m MAC` | `SPOOF_MAC` | 各网卡 MAC 的稳定派生种子，不再给所有网卡分配同一地址 |
| `-i IF=MAC` | `SPOOF_MAC_<if>` | 单网卡显式地址，可重复多次；优先于派生值 |
| `--timezone ID` | `SPOOF_TIMEZONE`、`TZ` | 目标进程的 IANA 时区 |
| `--locale ID` | `SPOOF_LOCALE`、`LANG`、`LC_ALL` | 地区格式和 POSIX 地区 |
| `--languages LIST` | `SPOOF_LANGUAGES` | 逗号分隔的有序语言列表。未指定 `--locale` 时按首项设置 `LANG` 和 `LC_ALL` |
| `--storefront-country CODE` | `SPOOF_STOREFRONT_COUNTRY_CODE` | StoreKit 1 / 2 的三字母 App Store 国家码。12 个预设同步模拟商店 ID，如 `SGP` 对应 `143464` |
| `-v` | `SPOOF_VERBOSE=1` | 每次改写打到 stderr |
| — | `SPOOF_CALL_LOG_DIR` | GUI / 终端 / Frida 附加自动传入；按天静默写 JSONL 调用记录，不输出到目标控制台 |
| — | `SPOOF_CALL_CONSOLE=1` | 可选调试开关，向 stderr 输出 `[dolos]`；默认关闭 |
| — | `SPOOF_CALLER` | 自动记录 Dolos 原始目标程序；附加模式使用 PID 对应的程序路径；未设置时，shell 和系统工具在库加载时沿父进程链缓存实际调用命令，避免中间父进程提前退出后丢失来源 |

## hook 覆盖范围

| 符号 | 覆盖内容 |
|---|---|
| `IORegistryEntryCreateCFProperty` | UUID、序列号（CFString）、mlb/model/diskUUID（CFData ASCII）、IOMACAddress / local-mac-address |
| `IORegistryEntrySearchCFProperty` | 同上（部分工具走此重载） |
| `IORegistryEntryCreateCFProperties` | 一次性取全部属性时的改写 |
| `getifaddrs` | 不改写，保留原始返回值 |
| `sysctl(NET_RT_IFLIST)` | 不改写网卡列表 |
| `sysctl(NET_RT_IFLIST2)` | 不改写网卡列表 |
| `sysctl(CTL_HW/HW_MODEL)` | hw.model / hw.machine |
| `sysctl(CTL_KERN/KERN_HOSTNAME)` | kern.hostname |
| `sysctlbyname` | hw.model / hw.machine / kern.hostname（字符串形式） |
| `gethostuuid` | 硬件 UUID |
| `gethostname` | 主机名 |
| `getattrlist(ATTR_VOL_UUID)` | 卷/分区 UUID |
| `CFPreferencesCopyValue / CopyMultiple` 及对应容器变体 | `AppleLocale`、`AppleLanguages` 的单键与枚举读取；不写入用户偏好 |
| `StoreKit.Storefront.countryCode/id`、`SKStorefront.countryCode/identifier` | 所选地区的三字母国家码和商店编号，保留旧接口的附加信息 |
| `readlink / readlinkat / realpath` | `/etc/localtime` 的目标 zoneinfo 路径 |
| `open / fopen / stat / fstatat / access` 及已覆盖变体 | `/etc/localtime` 的只读 TZif 内容与元数据；修改型打开返回 `EROFS`，不碰系统文件 |
| `tzset()` | 清除 `TZ` 后仍使用虚拟 localtime，避免回退真实时区 |

### 覆盖的 IOKit key 一览

| Key | 类型 | 对应参数 |
|---|---|---|
| `IOPlatformUUID` | CFString | `-u` |
| `IOPlatformSerialNumber` | CFString | `-s` |
| `serial-number` | CFData (ASCII) | `-s` |
| `mlb-serial-number` | CFData (ASCII) | `-b` |
| `model` | CFData (ASCII) | `-o` |
| `UUID`（IOMedia） | CFString | `-d` |
| IOMACAddress / kIOMACAddress / local-mac-address | CFData 6 字节；前两者兼容明确的长度前缀编码 | -m / -i |

## 对已运行进程（frida）

```bash
brew install frida
frida -p <pid> -l frida/spoof.js                       # attach
frida -f /path/to/app -l frida/spoof.js --no-pause     # 由 frida 拉起
```

值写在 `frida/spoof.js` 顶部的 `CFG` 对象里。

先用 frida-trace 确认目标实际调了哪些函数再决定要不要补：

```bash
frida-trace -f /path/to/tool \
  -i 'IORegistryEntry*' -i getifaddrs -i sysctl \
  -i gethostuuid -i gethostname -i getattrlist -i sysctlbyname
```

## 已知问题与解决方法

### 总开关（enabled 字段）

GUI 侧栏底部有「总开关」。关闭后所有 `SPOOF_*` 环境变量和 `DYLD_INSERT_LIBRARIES` 都不会注入，目标程序直接读到真实值。终端命令（claude、codex 等）同样不再注入。旧配置文件没有 `enabled` 字段时默认开启。

### 终端命令不生效（显示真机值）

**症状**：在终端输入 `codex` 或 `claude`，它执行的命令读到的仍然是真机序列号/UUID。

**排查步骤**：

1. `type codex` 应输出 `codex is a shell function`。如果是绝对路径（如 `codex is /opt/homebrew/bin/codex`），说明 shell function 未加载。执行：
   ```bash
   source "$HOME/Library/Application Support/dolos/Terminal/commands.zsh"
   ```
   或新开终端。

2. 更新应用后，打开新版 Dolos 完成组件同步，保存工作后重新启动相关命令。如果命令函数仍是旧版，在「终端自动应用」点击「刷新终端组件」并新开终端。

### codex/Claude Code 的 MCP/Code Mode 子进程

codex 或 Claude Code 的 `code-mode-host` 是常驻 gRPC 进程，由 IDE/插件直接拉起，不经过 shell function。它读到的硬件标识是真机值。security-review 等命令调用的子进程同样不经过终端注入链路。**目前不支持对这些常驻守护进程注入 hook**，只能通过新起终端会话的方式使用。

### hardened runtime 应用需要退出重进

带 hardened runtime 签名的程序（如 codex 的 `flags=0x10002(runtime)`）本身可以被 DYLD 注入，但其 **fork 出的子进程是否继承 hook 取决于 macOS 版本和 AMFI 策略**。本机 macOS 27 上已验证子进程正常继承，但旧版本可能存在差异。如果子进程读到真值：
- 先退出所有相关进程，重新通过终端启动。
- 确认目标程序没有被系统保护（如 SIP）阻止注入。
- 用 `SPOOF_VERBOSE=1` 前缀运行，观察 stderr 中是否有 `[spoof] 已注入` 字样。

### 保存时校验报错

- **「当前值不符合长度、前后缀或字符集规则」**：通常是字符集变更导致（如序列号去掉了 O/I）。应用保留原值。按提示修改规则、手动编辑值或点击「生成」，确认后保存。
- **「MAC 前缀应为 1–5 组十六进制字节」**：检查 MAC 种子或单网卡字段的前缀格式是否正确，如 `02` 或 `02:AA`。
- **「配置文件版本或字段结构不正确」**：请用「在 Finder 中显示配置」定位并备份当前文件，检查版本和字段结构，必要时从同目录的 History 中恢复有效快照。

### 已运行进程的注入

通过 `spoofwrap` 或 dolos-run 只能在**进程启动时**注入 hook。对已运行的进程，需使用 GUI 的「已有进程」附加模式（基于 Frida），或手动：
```bash
frida -p <pid> -l frida/spoof.js
```
附加模式不会让子进程自动继承 hook。

### 其他限制

1. **hardened runtime / App Store 应用**带 `CS_RESTRICT` / library validation，dyld 忽略注入。需拷副本去签名：`codesign --remove-signature Foo`，或改用 frida。
2. **dylib 必须含 arm64e slice**（已在 Makefile 中用 `-arch arm64 -arch arm64e` 双架构构建），否则注入 `/usr/bin`、`/usr/sbin` 等系统工具时 dyld 报 `incompatible architecture` 并终止进程。
3. **程序直接发 `syscall()`** 绕过 libSystem 符号——用户态 hook 拦不到。
4. **目标清洗了环境变量**时，它 fork 出的子进程不再被 hook。
5. **只影响用户态 API**，内核侧值本身不变；任何绕过库直接读文件/设备的路径不在覆盖范围内。
6. `hw.machine` 受调用方 buffer 大小限制，超长 model 值会被截断到调用方分配的长度。

## 验证

```bash
./probe                    # 真实值
./spoofwrap -u <UUID> -m <MAC> -o <MODEL> -d <DISK_UUID> ./probe   # 伪造值
./test.sh                  # 42 项断言
```

## MAC 返回值策略

02:00:00:00:00:00 是部分系统 API 使用的隐私占位值，不代表真实网卡地址，也不是所有 macOS API 的固定结果。默认保留 getifaddrs、sysctl NET_RT_IFLIST 和 NET_RT_IFLIST2 的原始结果。只有显式启用 --ifconfig-mac 或保存 GUI 中的对应开关后，ifconfig 进程才会把显示的 MAC（包括该占位值）替换为配置地址；普通进程保持原样。

默认 MAC 替换针对已存在的 IOKit 属性：local-mac-address、IOMACAddress、kIOMACAddress。CreateCFProperty、SearchCFProperty、CreateCFProperties 三条路径均处理；单独启用 MAC 也生效，不依赖 UUID 配置。IOKit 内的 02:00:00:00:00:00、全零和广播地址同样保留。

六字节 CFData 按 MAC 处理；IOMACAddress 的已识别长度前缀编码保留长度与其他字节。未知类型、未知长度、八字节 local-mac-address（可能为 EUI-64）以及缺失属性保持原样，不猜测格式或添加属性。

单网卡覆盖优先使用节点的 BSD Name，也可通过 IONetworkInterface 的原始属性值确定归属；只有唯一匹配时才替换，无法确定归属的属性保持原样。独立 Frida 示例也使用稳定派生，但完整字段与显式单网卡覆盖应使用 GUI 附加模式。

运行 make test 可执行真实 API 回归和带 AddressSanitizer/UndefinedBehaviorSanitizer 的 MAC 边界测试。GUI 的验证也已改为检查 IOKit 属性，不再要求网络占位值变化。

## 每张网卡的地址与 ifconfig 子进程

-m 现在表示 MAC 种子。相同的种子、固定前缀和网卡名始终得到相同的地址，不在每次启动时重新随机；不同网卡不再直接复用种子值。-i en0=... 仍表示 en0 的准确地址，不参与派生。改变种子会改变未被显式覆盖的网卡地址；插拔其他网卡不会改变已有名字的派生结果，网卡被系统重新命名则会变化。

GUI 的「终端自动应用」和「进程与启动」中可展开「各网卡 MAC 预览」。生成沿用 MAC 种子字段设置的固定前缀。GUI 与 dolos-run 会检查当前已发现接口的派生结果；碰撞、与显式地址重复或产生保留地址时会拒绝保存/启动，提示更换种子或缩短前缀，不会悄悄生成新值。直接调用 spoofwrap 不执行 GUI 的接口列表碰撞检查，使用很长的前缀时应自行检查结果。

命令行示例（只影响本次启动及成功继承注入环境的子进程）：

~~~bash
./spoofwrap --ifconfig-mac \
  -m '02:11:22:33:44:55' \
  -i 'en0=06:AA:BB:CC:DD:EE' \
  -- /opt/homebrew/bin/claude
~~~

也可以先用同样的参数运行 /sbin/ifconfig en0 检查显示值。GUI 开关默认关闭，兼容此前保留全部网络占位值的设置。启用并保存后，终端注册的 claude 下次启动会自动带上该设置；无需再次注册命令。

这只是目标进程看到的返回值，不执行 ifconfig ether，不改变系统网卡地址或网络连接。已运行的 Claude 需要退出重开。GUI 的附加模式配置只作用于被附加进程，不向它未来启动的子进程注入；要覆盖 CLI 调用的 ifconfig，请通过终端自动应用或 spoofwrap 启动 CLI。

本机已验证 Node 的 execFile('/sbin/ifconfig', ['en0']) 和通过 shell 调用的路径。若其他机器的系统保护或目标主动清理 DYLD 环境导致子进程不加载引擎，该子进程仍会显示系统值；工具不关闭系统保护。单纯地址不同或一致不能证明第三方 CLI 是否采用某种检测逻辑。
