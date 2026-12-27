import SwiftUI

struct ProcessPresentation {
    let title: String
    let icon: NSImage?

    init(_ entry: ProcessEntry) {
        let app = Int32(entry.pid).flatMap { $0 > 0 ? NSRunningApplication(processIdentifier: $0) : nil }
        let path = entry.name
        let bundle = path.range(of: ".app/Contents/MacOS/", options: .backwards)
            .map { String(path[..<$0.lowerBound]) + ".app" }
        let fallback = bundle.map { LaunchProgram(program: $0).displayName } ?? (path as NSString).lastPathComponent
        title = app?.localizedName ?? (fallback.isEmpty ? "未知进程" : fallback)
        icon = app?.icon ?? (path.hasPrefix("/") ? NSWorkspace.shared.icon(forFile: bundle ?? path) : nil)
    }
}

struct ProcessAction: View {
    enum Style { case normal, primary, destructive, selected }
    let symbol: String
    let title: String
    let style: Style
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    init(_ symbol: String, _ title: String, _ style: Style = .normal, action: @escaping () -> Void) {
        self.symbol = symbol
        self.title = title
        self.style = style
        self.action = action
    }

    private var tint: Color {
        switch style {
        case .primary: return .white
        case .selected: return .accentColor
        case .destructive: return hovered ? .red : .secondary
        case .normal: return hovered ? .primary : .secondary
        }
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(style == .primary ? Color.accentColor.opacity(hovered ? 0.82 : 1) :
                    tint.opacity(hovered && enabled ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.42)
        .onHover { hovered = $0 }
        .help(title).accessibilityLabel(title)
    }
}

private struct TargetCard<Actions: View>: View {
    let title: String
    let icon: NSImage?
    let subtitle: String
    let status: String
    let active: Bool
    let selected: Bool
    let select: () -> Void
    @ViewBuilder let actions: () -> Actions

    private var identity: some View {
        Button(action: select) {
            HStack(spacing: 10) {
                if let icon {
                    Image(nsImage: icon).resizable().scaledToFit().frame(width: 42, height: 42)
                } else {
                    Image(systemName: "terminal.fill").font(.system(size: 27))
                        .foregroundStyle(.secondary).frame(width: 42, height: 42)
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Text(title).font(.system(size: 14, weight: .semibold))
                            .lineLimit(1).truncationMode(.middle)
                        Text(status).font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(active ? Color.green : .secondary)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background((active ? Color.green : .secondary).opacity(0.10), in: Capsule())
                            .fixedSize()
                    }
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
            .help(title + "\n" + subtitle)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                identity.frame(minWidth: 220, idealWidth: 220, maxWidth: .infinity)
                HStack(spacing: 3, content: actions).fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) {
                identity
                HStack(spacing: 3) { Spacer(); actions() }
            }
        }
        .padding(12)
        .background(panelColor, in: RoundedRectangle(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13)
                .stroke(selected ? Color.accentColor.opacity(0.7) : Color.secondary.opacity(0.18),
                        lineWidth: selected ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.035), radius: 3, y: 1)
    }
}

struct LaunchCard: View {
    @ObservedObject var store: StudioController
    @Binding var program: LaunchProgram
    let editArguments: () -> Void

    var body: some View {
        let id = program.id
        let running = store.isProgramRunning(id)
        let hasLog = store.runLogs.contains { $0.id == id }
        let status = store.programPID(id).map { "PID \($0)" } ?? (running ? "运行中" : hasLog ? "已结束" : "未启动")
        TargetCard(title: program.displayName,
                   icon: program.program.isEmpty ? nil : NSWorkspace.shared.icon(forFile: program.program),
                   subtitle: program.program.isEmpty ? "请选择程序" : program.program,
                   status: status, active: running, selected: store.selectedProgramID == id,
                   select: { store.selectedProgramID = id }) {
            ProcessAction(program.autoStart ? "checkmark.square.fill" : "square",
                          program.autoStart ? "从批量启动中取消勾选" : "加入批量启动",
                          program.autoStart ? .selected : .normal) { program.autoStart.toggle() }
                .disabled(program.program.isEmpty)
                .accessibilityValue(program.autoStart ? "已勾选" : "未勾选")
            ProcessAction("slider.horizontal.3", "编辑启动参数（\(program.argumentList.count) 项）",
                          program.argumentList.isEmpty ? .normal : .selected, action: editArguments)
                .accessibilityIdentifier("edit-arguments-\(id)")
            ProcessAction("arrow.triangle.2.circlepath", "更换程序") { store.selectProgram(replacing: id) }
                .disabled(running)
            if hasLog {
                ProcessAction("doc.text", "查看运行日志") { store.showLog(id) }
            }
            ProcessAction("trash", running ? "从列表移除，保留运行中的进程" : "从列表移除", .destructive) {
                store.removeProgram(id)
            }
            Divider().frame(height: 16).padding(.horizontal, 4)
            if running {
                ProcessAction("stop.fill", "停止本次进程", .selected) { store.stopProgram(id) }
            } else {
                ProcessAction("play.fill", store.dirty ? "保存并启动" : "启动程序", .primary) { store.startProgram(id) }
                    .disabled(program.program.isEmpty || store.loadFailure != nil)
            }
        }
    }
}

struct ExistingProcessCard: View {
    @ObservedObject var store: StudioController
    let entry: ProcessEntry
    let edit: () -> Void

    var body: some View {
        let selected = store.config.target.pid == entry.pid
        let verified = selected && store.hasVerifiedSelection
        let info = ProcessPresentation(entry)
        TargetCard(title: info.title, icon: info.icon, subtitle: verified ? "已核对 PID" : "待核对 PID",
                   status: "PID " + (entry.pid.isEmpty ? "未填写" : entry.pid),
                   active: verified, selected: selected,
                   select: { store.selectProcessEntry(entry.pid) }) {
            ProcessAction(selected ? "checkmark.circle.fill" : "circle", selected ? "当前选中" : "选择此进程",
                          selected ? .selected : .normal) { store.selectProcessEntry(entry.pid) }
            ProcessAction("pencil", "编辑目标 PID") { edit() }
            ProcessAction("trash", "从列表移除，不结束进程", .destructive) { store.removeProcessEntry(entry.pid) }
        }
    }
}

struct ArgumentEditor: View {
    @ObservedObject var store: StudioController
    let program: LaunchProgram
    @State private var draft: String
    @Environment(\.dismiss) private var dismiss

    init(store: StudioController, program: LaunchProgram) {
        self.store = store
        self.program = program
        _draft = State(initialValue: program.arguments)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: program.program))
                    .resizable().frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text("编辑启动参数").font(.title3.bold())
                    Text(program.displayName).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Text("每行一个参数，空行会忽略。含空格的参数无需加引号。")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $draft)
                .font(.system(.body, design: .monospaced))
                .padding(8).background(panelColor, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
                .accessibilityLabel("启动参数")
            HStack {
                Text("下次启动时生效").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).help("放弃本次编辑")
                Button("应用") {
                    if let index = store.config.programs.firstIndex(where: { $0.id == program.id }) {
                        store.config.programs[index].arguments = draft
                    }
                    dismiss()
                }.keyboardShortcut(.defaultAction).help("应用到当前配置草稿")
            }
        }.padding(22).frame(width: 490, height: 335)
    }
}
