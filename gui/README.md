# Dolos

这是 dolos 的原生 macOS 界面，使用 SwiftUI 绘制页面、AppKit 提供系统文件选择窗口。当前构建支持 Apple Silicon，要求 macOS 13 或更高版本。

## 打开与使用

双击 [Dolos.app](../dist/Dolos.app)。

首次启动会生成并保存初始配置。之后每次打开都读取上次保存的值，不会自动重新生成。主板序列号、机型、主机名、磁盘 UUID 默认关闭；在界面中启用后才会传给引擎。

顶部导航栏右侧有**总开关**：关闭后所有 hook 失效，目标程序直接读到真实值；开启后按配置伪造。此开关随配置一起保存。

1. 在「设备标识」启用需要替换的字段。可编辑已有值，或生成单项、勾选项、全部启用项。
2. 在右侧设置长度、字符集和前后缀。点击「应用规则」保留已有值；点击「生成此字段」按新规则生成。格式不匹配时需修改值或重新生成后才能保存。
   在「区域伪装」中可分别开启进程时区、地区格式和首选语言；留空时跟随地区预设，手动输入可覆盖预设。只影响之后注入启动的目标进程，不修改本机设置。
3. 在「进程与启动」点击「选择程序…」，可逐个添加多个 .app 或可执行文件。每个程序在列表中独立保存名称、路径、参数、工作目录和启动开关。点击对应「注入启动」会只启动该程序；「启动已启用项」会注入启动所有勾选「自动注入启动」且尚未运行的程序。
4. 启动参数每行一项，空行忽略，含空格的参数不用加引号。参数直接传给进程，不经过 shell。
5. 「保存配置」只保存设置。「保存并启动」才会启动目标。编辑配置不会自动更新运行中的进程。
6. 「验证配置」使用内置探针验证当前启用字段的实际读取结果，不会启动用户选择的程序。

时区覆盖不仅设置 `TZ`，还会把目标进程读取的 `/etc/localtime` 定向到所选 IANA 时区对应的系统 zoneinfo。因此 `readlink /etc/localtime`、Python 直接读取该文件，以及清除 `TZ` 后调用 `tzset()` 都得到所选时区。语言和地区也覆盖 `defaults read -g` 的单键与导出读取，但不会改写系统偏好文件。当前版本不覆盖新版 Swift Foundation 的 `URL.resolvingSymlinksInPath()` 特殊路径。

「已有进程」使用 Frida。选择进程或输入 PID 后点击「核对 PID」，再点击「保存并连接」。每次重新打开应用后需要重新核对 PID。断开连接恢复原读取函数，不终止目标进程；目标退出时连接自动结束。

「停止本次进程」只向本次启动的目标发送终止信号，不结束同名的其他进程，也不保证其子进程一起退出。退出界面不会主动结束已启动的程序；已有进程的附加连接会断开。

## 在终端自动应用配置

交互式命令推荐使用「终端自动应用」页。GUI 负责编辑和保存标识，终端负责运行程序；启用一次后，不需要保持 GUI 打开。

1. 在「设备标识」设置需要启用的字段。
2. 打开「终端自动应用」，命令名填写 claude，实际程序选择 /opt/homebrew/bin/claude（以本机实际安装位置为准）。
3. 点击「保存配置并启用」。这会备份 .zshrc，并添加一个加载命令函数的管理区块。
4. 新开一个 zsh 终端，在项目目录中直接输入 claude。已有终端可以执行「复制当前终端生效命令」提供的命令。
5. 以后修改标识后只需保存；下一次运行 claude 就会读取新值。未保存的编辑和正在运行的进程不受影响。

所有启用字段以及「记录详细日志」开关都会生效。MAC 种子按网卡名稳定派生地址，单网卡配置优先。默认替换 IOKit 属性；普通进程网络 API 的返回值（包括 02:00:00:00:00:00）保持原样。可开启「替换 ifconfig 输出中的 MAC」，让 CLI 调用的 ifconfig 显示配置地址。终端入口保留当前工作目录、原始参数、输入输出、退出状态和 Ctrl-C，不使用「进程与启动」页中的程序、参数、目录或附加模式。全部字段关闭时直接运行原程序；配置丢失或损坏时报告错误，不自动生成或覆盖。

本机当前 Claude 是原生 ARM64 程序，即使它安装在 node_modules 中，也应直接选择实际程序。若其他工具确实是 JavaScript 脚本，可注册 node 的实际程序路径，并在终端命令后传入脚本路径及参数。

也可以通过应用内置的命令行入口注册：

~~~bash
"dist/Dolos.app/Contents/Resources/Engine/dolos-run" \
  --install claude /opt/homebrew/bin/claude
~~~

运行文件安装到以下固定位置，移动项目或关闭 GUI 不影响已经注册的命令：

~~~text
~/Library/Application Support/dolos/Terminal/
~~~

这里保存运行器、引擎、命令绑定和 commands.zsh；标识值仍在原有 config.json 中。应用升级后，重新点击「保存配置并启用」更新安装的运行器。安装时如需修改现有 .zshrc，会在它旁边生成权限为 0600 的 .zshrc.dolos-backup-* 备份；已存在的符号链接会保留。

在 GUI 中点击对应命令的「移除」，然后新开终端即可恢复正常调用。也可执行：

~~~bash
"$HOME/Library/Application Support/dolos/Terminal/dolos-run" --remove claude
unfunction claude
~~~

自动应用只覆盖已注册的 zsh 命令。绝对路径调用、command claude、Finder 双击、其他 shell 以及不加载该函数的脚本不会经过入口。它不改变系统范围的所有程序启动行为，也不会将 DYLD 变量全局导出到终端。

## 配置与日志

配置保存位置：

~~~text
~/Library/Application Support/dolos/config.json
~~~

日志在同目录的 Logs 中。配置与日志权限为 0600；配置通过同目录临时文件原子替换。读取失败的配置不会被默认值覆盖。

IOKit 的 local-mac-address、IOMACAddress、kIOMACAddress 经三个属性查询 API 统一处理。隐私占位值、全零、广播地址、未知类型和长度不改写。「验证配置」检查 IOKit 属性；找不到可验证属性时会报告未通过，而不会把保留的占位值当作已替换成功。

生成使用系统随机数。UUID 使用 v4；MAC 使用本地管理、单播地址。序列号和机型只保证配置的格式，不保证属于真实 Apple 设备。

## 构建

需要 Xcode 命令行工具与 Python 3。

~~~bash
cd dolos
bash gui/setup-frida.sh  # 可选：安装附加功能的专用环境
bash gui/build.sh
open "dist/Dolos.app"
~~~

构建结束会自动刷新已注册终端命令使用的 `dolos-run`、`spoofwrap` 和 `libspoof.dylib`；不会新增命令或修改 shell 配置。若尚未注册任何命令，则只完成构建。请使用本次构建出的 `dist/Dolos.app`，而不是其他位置的旧副本。正在运行的程序不会热更新引擎，需退出并重新启动。

新进程启动不需要 Python 或 Frida。附加功能使用 gui/.venv/bin/python3；移动仓库或更换机器后，重新运行安装和构建脚本，或在界面中重新选择装有 Frida 的 Python。

应用内置启动器、探针与两个引擎库。附加引擎在构建时从现有 spoof.c 生成，复用相同的字段转换逻辑，不修改原始 C 文件。附加配置只存放在库内，不修改目标进程环境变量。

## 测试

~~~bash
bash test.sh       # 原始引擎回归
bash gui/test.sh   # 模型、持久化、App 入口、启动集成、真实进程附加/断开
~~~

GUI 测试需要先安装 Frida 并构建，终端交互测试另需 PATH 中有 Node。终端测试使用临时配置，验证八字段、重读保存值、参数原样传递、真实终端输入和 Ctrl-C，以及 shell 配置的备份、幂等安装和卸载。附加测试仅操作临时构建的测试探针。原生界面冒烟测试使用独立配置目录：

~~~bash
TEST_DIR="$(mktemp -d /tmp/dolos-ui-test.XXXXXX)"
DOLOS_CONFIG="$TEST_DIR/config.json" \
  "dist/Dolos.app/Contents/MacOS/DolosApp" --smoke-test "$TEST_DIR"
cat "$TEST_DIR/result.json"
~~~

冒烟测试保存设备标识、进程配置、日志以及深色紧凑窗口截图，并通过界面控制器实际运行探针。

## 运行限制

系统保护、SIP、Hardened Runtime 或 Library Validation 可能拒绝注入或附加。应用显示实际错误，不会移除其他程序签名或修改系统安全设置。普通程序退出码为 0 不能单独证明注入生效，应结合探针与目标实际读取路径判断。

## 常见问题

**终端命令读到真机值**：先确认 `type codex`/`type claude` 显示 `shell function`；若不是，执行 `source "$HOME/Library/Application Support/dolos/Terminal/commands.zsh"` 或新开终端。

- **claude**：Claude Code 会缓存 shell 状态快照（`~/.claude/shell-snapshots/*.sh`），不会随 `.zshrc` 自动更新。终端注册的 claude 命令已内置快照清理（每次输入 `claude` 时自动 `rm -f ~/.claude/shell-snapshots/*.sh`），下次启动即可生效。如需立即生效：`rm -f ~/.claude/shell-snapshots/*.sh` 后退出 claude 重开。
- **codex**：codex 有常驻后台进程，旧进程不受 hook 注入影响。终端注册的 codex 命令已内置进程清理（每次输入 `codex` 时自动 `pkill -x codex`），确保每次启动的都是新进程。

**保存时报字段校验错误**：通常由字符集变更引起（如序列号去掉了 O/I），打开 GUI 会自动迁移不符合规则的字段值，或手动点「生成」。MAC 前缀、UUID/ECID 格式错误也会触发，按提示修改后即可。

**总开关关闭后仍有进程被 hook**：总开关只影响后续启动。已运行的进程（含常驻会话）不会被撤销，需退出重开。

**升级后终端命令仍用旧逻辑**：终端命令运行的是 `~/Library/Application Support/dolos/Terminal/` 里独立拷贝的 `dolos-run`，不随 `build.sh` 自动刷新。重新构建后需在「终端自动应用」页重新点「保存配置并启用」，或执行 `dolos-run --install <命令名> <程序路径>`。

**设置了东京时区、日语，Codex 仍报告新加坡或中文**：旧版只改 `TZ`、`LANG` 和 Foundation 读取，`/etc/localtime` 与 `defaults read -g` 的容器接口仍会返回真机值。先执行 `bash gui/build.sh` 刷新引擎，然后完全退出并重新启动 Codex。可以运行下面这组命令验证，预期分别为东京路径、`JST` 和 `ja_JP`；Python 清除 `TZ` 后输出 `None` 或重新得到 `Asia/Tokyo` 都可能，关键是 `time.tzname` 应为 `('JST', 'JST')`。

~~~bash
"$HOME/Library/Application Support/dolos/Terminal/dolos-run" -- /bin/zsh -f -c '
readlink /etc/localtime
python3 -c '"'"'import os,time; os.environ.pop("TZ",None); time.tzset(); print(time.tzname, os.getenv("TZ"))'"'"'
defaults read -g AppleLocale
defaults read -g AppleLanguages'
~~~

这些检查只影响当前启动的 Codex 及其成功继承注入环境的子进程，不修改系统时间、时区、语言或偏好。Linux 虚拟机、独立守护进程和已经运行的旧 Codex 会话不在这条链路中。

## 多网卡与 ifconfig

「网卡 MAC 种子」不再直接作为所有网卡的地址，而是结合网卡名稳定派生；相同配置下重复启动不会改变结果。派生保留规则中的固定前缀，单网卡字段可固定 en0 等接口的准确值。无法唯一确定网卡归属的 IOKit 属性保持原样。

在「终端自动应用」或「进程与启动」展开「各网卡 MAC 预览」查看实际分配。保存与启动前检查当前接口列表，若地址重复或产生保留地址，会提示修改种子、显式地址或缩短前缀；不自动改动保存值。

「替换 ifconfig 输出中的 MAC」默认关闭。需要时打开并保存，然后退出并重新运行 claude；它调用的 ifconfig 会在成功加载注入库时显示对应地址。该开关只允许 ifconfig 进程替换网络返回值中的占位 MAC，普通进程仍保留原值，也不会修改系统网卡。

附加模式不会让子进程继承私有的附加配置；需要覆盖 CLI 的 ifconfig 子进程时，使用终端自动应用或 spoofwrap 启动。
