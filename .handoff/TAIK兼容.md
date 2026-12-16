# dolos + TAIK 兼容（Wrapper 方式）

- **任务名**：TAIK 兼容
- **生成时间**：2026-12-15 22:38
- **分支**：main
- **最新提交**：dc3c910 — 增加配置历史：分页查看、切换、多选/全部删除
- **任务状态**：待验证

## 任务目标

让 TAIK（Mac 桌面 AI CLI 套壳应用）启动的 codex/claude 能通过 dolos-run 注入 hook。原本 TAIK 用 `pty.spawn()` 直接启动二进制，完全不经过 shell function，导致 hook 不生效。

## 当前进度

已完成的改动在另一个仓库 `~/Desktop/AI分析/AI CLI套壳/`（TAIK 项目）：

1. **`src/shared/types.ts`**：`AppSettings` 加了 `claudeWrapper` / `codexWrapper` 两个可选 string 字段，默认空串
2. **`src/main/metaStore.ts`**：`getSettings()` 里兼容旧配置（缺了就当空串）
3. **`src/main/ptyManager.ts`**：`spawn()` 里检查 wrapper 路径：如果配置了且文件存在，通过它启动 CLI（参数 `-- <cli> <args...>`）；未配置时走原逻辑
4. **`src/renderer/src/components/Dialogs.tsx`**：设置页「启动」页给 claude/codex 各加了一个 "Wrapper 程序" 输入框
5. **`README.md`**：设置页说明里补了 Wrapper 的描述

已编译打包：`~/Desktop/AI分析/AI CLI套壳/dist/mac-arm64/TAIK.app`

## 下一步

1. 打开新打包的 TAIK.app（`dist/mac-arm64/TAIK.app`）
2. ⌘, → 启动页 → 在 claude/codex 的「Wrapper 程序」输入框填：`/Users/wangzhihai/Library/Application Support/dolos/Terminal/dolos-run`
3. 保存设置后新开一个 codex 标签，让它执行 `system_profiler SPHardwareDataType | grep -i serial`，确认返回的是配置里的伪值而非真机值

## 关键决策

- **方案选择**：否决了「修改 `/opt/homebrew/bin/codex` symlink」方案——brew upgrade 会覆盖、且往 `/opt/homebrew/bin` 放非 symlink 文件不合适。最终采用「TAIK 加 wrapper 配置项」方案，不改系统路径，对 TAIK 自身的侵入最小。
- **参数格式**：wrapper 参数传入方式为 `wrapper -- <cli二进制> <cli原有参数>`，兼容 dolos-run 的 `--` 分隔符。
- **所有代码和文档中不出现 Dolos/spoof/DYLD 等字样**，仅作为通用的 "Wrapper 程序" 功能存在。

## 改动的文件

- **TAIK 项目（`~/Desktop/AI分析/AI CLI套壳/`）**：
  - `src/shared/types.ts`
  - `src/main/metaStore.ts`
  - `src/main/ptyManager.ts`
  - `src/renderer/src/components/Dialogs.tsx`
  - `README.md`
- **dolos 项目**：未提交的新文件 `docs/`（不影响功能）

## 踩过的坑

- 第一次尝试 wrapper 时，`install-wrappers.sh` 用 `cat > symlink` 会跟随链接覆盖 cask 真二进制，导致 codex/claude 被破坏，需要 `brew reinstall` 恢复。后续所有 wrapper 相关代码已回退。
- 此前的 `claude()` shell function wrapper 在 `.zshrc` 里用 `command claude` 绕过了 dolos-run，根源是 `source commands.zsh` 后立即 `command` 前缀绕行。已删除该 wrapper。

## 待确认问题

- TAIK 的 wrapper 功能还未实际验证——需要配置好包装器路径后打开 codex 标签，确认 hook 生效。
- wrapper 需要通过 `pty.spawn()` 启动，需要确认 dolos-run 在 pty 环境下的输出是否正常。

## 关键索引

- dolos 项目：`/Users/wangzhihai/Desktop/AI分析/设备指纹/dolos/`
- TAIK 项目：`/Users/wangzhihai/Desktop/AI分析/AI CLI套壳/`
- dolos-run：`~/Library/Application Support/dolos/Terminal/dolos-run`
- 配置文件：`~/Library/Application Support/dolos/config.json`

## 给接手 AI 的说明

这份文档写给任何接手的 AI（Claude Code、Codex、Cursor 等）。请按以下步骤执行：

1. 读取本文件，理解任务目标、当前进度和关键决策。
2. 从「下一步」的第 1 条开始执行。
3. 「关键决策」中已否决的方案不要重新尝试，除非用户明确要求。
4. 「待确认问题」里的内容需要逐一确认，不能跳过。
5. 遇到新问题或完成阶段性工作后，更新本文件（归档旧版、更新状态和下一步）。
