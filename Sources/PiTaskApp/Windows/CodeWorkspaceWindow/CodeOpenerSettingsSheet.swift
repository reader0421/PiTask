import AppKit
import SwiftUI
import PiTaskCore
import PiTaskDesignSystem

/// Manages global Opener definitions (`config.json`) and global default opener from Code window.
struct CodeOpenerSettingsSheet: View {
    @Environment(PiTaskAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var editingID: String?
    @State private var idInput = ""
    @State private var nameInput = ""
    @State private var commandInput = "open"
    @State private var argsInput = "-a \"Visual Studio Code\" {{path}}"
    @State private var modeInput: OpenerMode = .gui
    @State private var showEditorForm = false

    private var canSaveForm: Bool {
        !idInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !nameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !commandInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Opener 设置")
                        .font(.headline)
                    Text("管理代码库的打开方式与全局默认 Opener（支持 `{{path}}` 占位符，存储于 pitask.json）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    appState.redetectInstalledOpeners()
                } label: {
                    Label("重新探测本机", systemImage: "arrow.clockwise")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
                Button {
                    startNewForm()
                } label: {
                    Label("新增 Opener", systemImage: "plus")
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.code.color))
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    let editorOpeners = appState.config.openers.filter { $0.mode == .gui }
                    let terminalOpeners = appState.config.openers.filter { $0.mode == .terminal }

                    if !editorOpeners.isEmpty {
                        Text(L10n.t("编辑器 / GUI 应用（默认编辑器）", "Editors / GUI Apps (Default Editor)"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        ForEach(editorOpeners) { opener in
                            openerRow(opener)
                        }
                    }

                    if !terminalOpeners.isEmpty {
                        Text(L10n.t("终端工具（默认终端）", "Terminals (Default Terminal)"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                        ForEach(terminalOpeners) { opener in
                            openerRow(opener)
                        }
                    }

                    if showEditorForm {
                        openerFormCard
                    }
                }
            }
            .frame(minHeight: 260, maxHeight: 440)

            Divider()

            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 660)
    }

    @ViewBuilder
    private func openerRow(_ opener: OpenerDefinition) -> some View {
        let isTerminal = opener.mode == .terminal
        let isDefault = isTerminal
            ? (appState.config.defaultTerminalOpenerId == opener.id)
            : (appState.config.defaultOpenerId == opener.id)
        let cmdPreview = ([opener.command] + opener.args).joined(separator: " ")
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(opener.name)
                        .font(.system(size: 13, weight: .semibold))
                    PiTaskStatusBadge(opener.id, tone: .neutral)
                    PiTaskStatusBadge(isTerminal ? L10n.t("终端", "Terminal") : "GUI", tone: isTerminal ? .neutral : .info)
                    if !opener.isAvailableOnCurrentMac() {
                        PiTaskStatusBadge(L10n.t("未安装", "Not Installed"), tone: .warn)
                    }
                    if isDefault {
                        PiTaskStatusBadge(isTerminal ? L10n.t("默认终端", "Default Terminal") : L10n.t("默认编辑器", "Default Editor"), tone: .ok, showDot: true)
                    }
                }
                Text(cmdPreview)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if !isDefault {
                Button(isTerminal ? L10n.t("设为默认终端", "Set Default Terminal") : L10n.t("设为默认编辑器", "Set Default Editor")) {
                    appState.setGlobalDefaultOpener(opener.id)
                }
                .buttonStyle(PiTaskGhostButtonStyle())
            }
            Button("编辑") {
                startEditForm(opener)
            }
            .buttonStyle(PiTaskGhostButtonStyle())
            Button(role: .destructive) {
                appState.removeOpener(id: opener.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(PiTaskGhostButtonStyle())
            .disabled(appState.config.openers.count <= 1)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isDefault ? PiTaskTheme.okColor.opacity(0.08) : PiTaskTheme.inputBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isDefault ? PiTaskTheme.okColor.opacity(0.35) : PiTaskTheme.subtleBorder, lineWidth: 1)
        )
    }

    private var openerFormCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(editingID == nil ? "新增 Opener" : "编辑 Opener · \(editingID ?? "")")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    pickApplication()
                } label: {
                    Label("选择 macOS 应用…", systemImage: "app.badge")
                }
                .buttonStyle(PiTaskGhostButtonStyle())
            }

            HStack(spacing: 12) {
                PiTaskFormField("ID", hint: "唯一标识") {
                    PiTaskTextField("如 phpstorm / zed / iterm", text: $idInput, monospaced: true)
                        .disabled(editingID != nil)
                }
                PiTaskFormField("模式") {
                    PiTaskSegmentedBar(
                        selection: $modeInput,
                        items: [
                            PiTaskSegmentedItem(OpenerMode.gui, title: "GUI"),
                            PiTaskSegmentedItem(OpenerMode.terminal, title: "终端"),
                        ],
                        compact: true
                    )
                }
                .frame(width: 130)
            }

            HStack(spacing: 12) {
                PiTaskFormField("名称") {
                    PiTaskTextField("如 PhpStorm / Zed / iTerm2", text: $nameInput)
                }
                PiTaskFormField("命令") {
                    PiTaskTextField("如 open 或 /usr/local/bin/code", text: $commandInput, monospaced: true)
                }
            }

            PiTaskFormField("参数", hint: "支持引号包裹与 {path} 占位符") {
                PiTaskTextField("如 -a \"PhpStorm\" {path}", text: $argsInput, monospaced: true)
            }

            HStack {
                Spacer()
                Button("取消") { showEditorForm = false }
                    .buttonStyle(PiTaskGhostButtonStyle())
                Button("保存") {
                    let cleanID = idInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanName = nameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanCmd = commandInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    let parsedArgs = Self.parseShellLikeArgs(argsInput)
                    let def = OpenerDefinition(
                        id: cleanID,
                        name: cleanName,
                        mode: modeInput,
                        command: cleanCmd,
                        args: parsedArgs.isEmpty ? ["{path}"] : parsedArgs
                    )
                    appState.saveOpener(def)
                    showEditorForm = false
                }
                .buttonStyle(PiTaskPrimaryButtonStyle(accent: PiTaskModuleAccent.code.color))
                .disabled(!canSaveForm)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(PiTaskTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(PiTaskModuleAccent.code.color.opacity(0.45), lineWidth: 1)
        )
    }

    private func startNewForm() {
        editingID = nil
        idInput = ""
        nameInput = ""
        commandInput = "open"
        argsInput = "-a \"\" {path}"
        modeInput = .gui
        showEditorForm = true
    }

    private func startEditForm(_ opener: OpenerDefinition) {
        editingID = opener.id
        idInput = opener.id
        nameInput = opener.name
        commandInput = opener.command
        argsInput = opener.args.map { arg in
            arg.contains(" ") ? "\"\(arg)\"" : arg
        }.joined(separator: " ")
        modeInput = opener.mode
        showEditorForm = true
    }

    private func pickApplication() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.application]
        if panel.runModal() == .OK, let url = panel.url {
            let appName = url.deletingPathExtension().lastPathComponent
            if editingID == nil {
                idInput = appName.lowercased()
                    .replacingOccurrences(of: " ", with: "-")
                    .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            }
            nameInput = appName
            commandInput = "open"
            argsInput = "-a \"\(appName)\" {path}"
            modeInput = .gui
        }
    }

    private static func parseShellLikeArgs(_ raw: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuote: Character?
        for ch in raw {
            if let q = inQuote {
                if ch == q {
                    inQuote = nil
                } else {
                    current.append(ch)
                }
            } else if ch == "\"" || ch == "'" {
                inQuote = ch
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }
}
