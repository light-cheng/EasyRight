import SwiftUI

struct AdvancedSettingsView: View {
    private enum ResetKind: String, Identifiable {
        case actions
        case all

        var id: String { rawValue }
    }

    @State private var refreshID = UUID()
    @State private var pendingReset: ResetKind?

    private var advancedItems: [ActionItem] {
        ActionDispatcher.shared.allActions
            .filter { $0.settingsGroup == .advanced }
            .sorted { $0.localizedTitle < $1.localizedTitle }
            .map { ActionItem(id: $0.actionId, action: $0) }
    }

    var body: some View {
        Form {
            Section {
                ForEach(advancedItems) { item in
                    ActionRowView(action: item.action)
                }
            } header: {
                Text(L10n.tr("高级动作", "Advanced Actions"))
            } footer: {
                Text(L10n.tr("高级动作默认关闭，可能永久删除文件或改变系统状态；启用后仍会在执行前确认。", "Advanced actions are off by default and may permanently delete files or alter system state; they still ask for confirmation before running."))
            }
            .id(refreshID)

            Section(L10n.tr("外部工具", "External Tools")) {
                ExternalToolsManagerView()
            }

            Section {
                LabeledContent {
                    Button {
                        pendingReset = .actions
                    } label: {
                        Label(L10n.tr("恢复", "Reset"), systemImage: "arrow.counterclockwise")
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("恢复动作默认状态", "Reset Action Defaults"))
                        Text(L10n.tr("重置普通与高级动作开关，并切回精简档案。", "Reset standard and advanced action switches and revert to the Essential profile."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent {
                    Button(role: .destructive) {
                        pendingReset = .all
                    } label: {
                        Label(L10n.tr("全部恢复", "Reset All"), systemImage: "trash")
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("恢复全部默认设置", "Reset All Defaults"))
                        Text(L10n.tr("同时重置收藏、菜单布局、Finder 范围、提示、调试日志与静默启动。", "Also reset favorites, menu layout, Finder scope, HUD, debug logging, and silent launch."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(L10n.tr("恢复", "Reset"))
            } footer: {
                Text(L10n.tr("恢复操作不会卸载外部工具，也不会修改登录项状态。", "Resetting does not uninstall external tools or change Login Item settings."))
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            resetDialogTitle,
            isPresented: Binding(
                get: { pendingReset != nil },
                set: { if !$0 { pendingReset = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let pendingReset {
                Button(resetConfirmationTitle(pendingReset), role: .destructive) {
                    performReset(pendingReset)
                    self.pendingReset = nil
                }
            }
            Button(L10n.tr("取消", "Cancel"), role: .cancel) {
                pendingReset = nil
            }
        } message: {
            Text(resetDialogMessage)
        }
    }

    private var resetDialogTitle: String {
        pendingReset == .all
            ? L10n.tr("恢复全部默认设置？", "Reset All Defaults?")
            : L10n.tr("恢复动作默认状态？", "Reset Action Defaults?")
    }

    private var resetDialogMessage: String {
        switch pendingReset {
        case .actions:
            return L10n.tr("普通与高级动作的自定义开关会被清除，并恢复为精简档案；收藏和其他设置不变。", "Custom switches for standard and advanced actions will be cleared and restored to Essential; favorites and other preferences remain unchanged.")
        case .all:
            return L10n.tr("普通与高级动作、收藏、菜单布局、Finder 范围、提示、调试日志和静默启动都会恢复默认。此操作不可撤销。", "Actions, favorites, menu layout, Finder scope, HUD, debug logging, and silent launch will all be reset to defaults. This cannot be undone.")
        case .none:
            return ""
        }
    }

    private func resetConfirmationTitle(_ kind: ResetKind) -> String {
        kind == .all ? L10n.tr("确认全部恢复", "Confirm Reset All") : L10n.tr("确认恢复动作", "Confirm Reset Actions")
    }

    private func performReset(_ kind: ResetKind) {
        switch kind {
        case .actions: resetActionDefaults()
        case .all: resetAllDefaults()
        }
    }

    private func resetActionDefaults() {
        let actionKeys = ActionDispatcher.shared.allActions.map { "enable_action_\($0.actionId)" }
        guard SharedStorageManager.shared.applyConfigurationChanges(
            stringArrayValues: [
                SharedStorageManager.Keys.actionProfile: [ActionProfile.essential.rawValue]
            ],
            removingKeys: actionKeys
        ) else {
            showConfigurationSaveFailure("动作默认设置")
            return
        }
        finishReset(content: "普通与高级动作已恢复为精简档案")
    }

    private func resetAllDefaults() {
        let actionKeys = ActionDispatcher.shared.allActions.map { "enable_action_\($0.actionId)" }
        let preferenceKeys = [
            SharedStorageManager.Keys.cloudCompatibility,
            "enable_success_hud",
            SharedStorageManager.Keys.enableDebugLogging,
            SharedStorageManager.Keys.menuLayoutMode,
            SharedStorageManager.Keys.watchScope,
            SharedStorageManager.Keys.customAppActions,
            LaunchPresentationPolicy.silentLaunchKey
        ]
        let defaultDirectories = SharedStorageManager.defaultWatchedDirectoryPaths(
            homePath: NSHomeDirectory()
        )
        _ = SharedStorageManager.shared.removeValue(forKey: SharedStorageManager.Keys.customAppActions)
        guard SharedStorageManager.shared.applyConfigurationChanges(
            stringArrayValues: [
                SharedStorageManager.Keys.actionProfile: [ActionProfile.essential.rawValue],
                SharedStorageManager.Keys.favoriteActionIds: [],
                SharedStorageManager.Keys.watchedDirectoryPaths: defaultDirectories
            ],
            removingKeys: actionKeys + preferenceKeys
        ) else {
            showConfigurationSaveFailure("全部默认设置")
            return
        }

        finishReset(content: "动作、自定义应用、收藏、菜单与 Finder 设置均已重置")
    }

    private func finishReset(content: String) {
        postConfigChanged()
        refreshID = UUID()
        SharedHUDManager.show(title: "已恢复默认", content: content, isSuccess: true)
    }
}

struct ExternalToolsManagerView: View {
    @State private var brewPath: String?
    @State private var toolStates: [ManagedExternalTool: ExternalToolInstallationState] = [:]
    @State private var runningTool: ManagedExternalTool?
    @State private var isRefreshing = false
    @State private var inventoryError: String?
    @State private var refreshRequestID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(brewPath == nil ? L10n.tr("未检测到 Homebrew", "Homebrew Not Detected") : L10n.tr("Homebrew 已就绪", "Homebrew Ready"))
                    Text(inventoryError ?? brewPath ?? L10n.tr("安装 Homebrew 后可管理可选工具。", "Install Homebrew to manage optional tools."))
                        .font(.caption)
                        .foregroundStyle(inventoryError == nil ? Color.secondary : Color.orange)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 12)

                if brewPath == nil {
                    Button {
                        NSWorkspace.shared.open(ExternalToolManager.homebrewWebsiteURL)
                    } label: {
                        Label("Homebrew", systemImage: "safari")
                    }
                    Button(action: copyHomebrewInstallCommand) {
                        Label(L10n.tr("复制命令", "Copy Command"), systemImage: "doc.on.doc")
                    }
                } else {
                    Button(action: refresh) {
                        if isRefreshing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label(L10n.tr("重新检测", "Refresh"), systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(isRefreshing || runningTool != nil)
                }
            }

            ForEach(ManagedExternalTool.allCases) { tool in
                Divider()
                externalToolRow(tool)
            }
        }
        .padding(.vertical, 4)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func externalToolRow(_ tool: ManagedExternalTool) -> some View {
        let state = toolStates[tool] ?? .notInstalled
        let operation = state.recommendedOperation
        let isRunning = runningTool == tool

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(tool.displayName)
                Text(operationDetail(operation, tool: tool))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 12)

            Text(stateTitle(state))
                .font(.caption)
                .foregroundStyle(stateColor(state))

            if let operation {
                Button(action: { run(operation, for: tool) }) {
                    if isRunning {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 52)
                    } else {
                        Text(operation.title)
                            .frame(minWidth: 40)
                    }
                }
                .disabled(brewPath == nil || isRefreshing || runningTool != nil)
                .accessibilityLabel("\(operation.title) \(tool.displayName)")
            } else {
                Button(L10n.tr("打开", "Open")) {
                    openInstalledTool(tool)
                }
                .frame(minWidth: 52)
                .disabled(isRefreshing || runningTool != nil)
                .accessibilityLabel("\(L10n.tr("打开", "Open")) \(tool.displayName)")
            }
        }
        .padding(.vertical, 2)
    }

    private func refresh() {
        let requestID = UUID()
        refreshRequestID = requestID
        let detectedBrewPath = ExternalToolManager.homebrewExecutablePath()
        brewPath = detectedBrewPath
        inventoryError = nil
        InstalledAppRegistry.shared.invalidateAll()
        let appInstalledByTool = Dictionary(
            uniqueKeysWithValues: ManagedExternalTool.allCases.map { tool in
                (tool, ExternalToolManager.isInstalled(tool))
            }
        )

        guard let detectedBrewPath else {
            isRefreshing = false
            toolStates = appInstalledByTool.mapValues {
                $0 ? .installedOutsideHomebrew : .notInstalled
            }
            return
        }

        isRefreshing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let inventory = ExternalToolManager.loadInventory(
                brewExecutablePath: detectedBrewPath,
                appInstalledByTool: appInstalledByTool
            )
            DispatchQueue.main.async {
                guard refreshRequestID == requestID else { return }
                isRefreshing = false
                if inventory.isReliable {
                    toolStates = inventory.states
                } else {
                    toolStates = appInstalledByTool.mapValues {
                        $0 ? .installedOutsideHomebrew : .notInstalled
                    }
                    let standardError = inventory.commandResult.standardError
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    inventoryError = inventory.commandResult.errorDescription
                        ?? (standardError.isEmpty ? nil : standardError)
                        ?? "无法读取 Homebrew Cask 列表"
                }
            }
        }
    }

    private func copyHomebrewInstallCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ExternalToolManager.homebrewInstallCommand, forType: .string)
        SharedHUDManager.show(
            title: "已复制 Homebrew 安装命令",
            content: "请在终端中确认后执行",
            isSuccess: true
        )
    }

    private func run(_ operation: ExternalToolOperation, for tool: ManagedExternalTool) {
        guard let brewPath else {
            SharedHUDManager.show(
                title: "未检测到 Homebrew",
                content: "请先安装 Homebrew 后再安装或更新工具",
                isSuccess: false
            )
            return
        }

        runningTool = tool
        SharedHUDManager.show(
            title: "\(operation.title)\(tool.displayName)",
            content: "Homebrew 正在后台执行，请稍候",
            isSuccess: true
        )

        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = ExternalToolManager.perform(
                operation: operation,
                tool: tool,
                brewExecutablePath: brewPath
            )

            DispatchQueue.main.async {
                runningTool = nil
                refresh()

                SharedHUDManager.show(
                    title: outcome.isSuccess ? "\(operation.title)完成" : "\(operation.title)失败",
                    content: outcome.isSuccess
                        ? "\(tool.displayName) 已处理完成"
                        : operationErrorDescription(outcome),
                    isSuccess: outcome.isSuccess
                )
            }
        }
    }

    private func openInstalledTool(_ tool: ManagedExternalTool) {
        guard let appURL = InstalledAppRegistry.shared.url(for: tool.bundleIdentifier) else {
            SharedHUDManager.show(
                title: "无法打开 \(tool.displayName)",
                content: "应用位置已变化，请重新检测",
                isSuccess: false
            )
            refresh()
            return
        }
        NSWorkspace.shared.open(appURL)
    }

    private func operationDetail(
        _ operation: ExternalToolOperation?,
        tool: ManagedExternalTool
    ) -> String {
        guard let operation else { return "由应用自身管理更新" }
        let command: String
        switch operation {
        case .install: command = "install"
        case .update: return "brew upgrade --cask --greedy \(tool.caskName)"
        case .repair: command = "reinstall"
        }
        return "brew \(command) --cask \(tool.caskName)"
    }

    private func stateTitle(_ state: ExternalToolInstallationState) -> String {
        switch state {
        case .notInstalled: return L10n.tr("未安装", "Not Installed")
        case .installedOutsideHomebrew: return L10n.tr("独立安装", "Standalone")
        case .managedByHomebrew: return "Homebrew"
        case .managedByHomebrewMissingApp: return L10n.tr("待修复", "Needs Repair")
        }
    }

    private func stateColor(_ state: ExternalToolInstallationState) -> Color {
        switch state {
        case .notInstalled: return .secondary
        case .installedOutsideHomebrew, .managedByHomebrew: return .green
        case .managedByHomebrewMissingApp: return .orange
        }
    }

    private func operationErrorDescription(_ outcome: ExternalToolOperationOutcome) -> String {
        let stderr = outcome.commandResult.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stderr.isEmpty {
            return String(stderr.prefix(240))
        }
        return outcome.commandResult.errorDescription
            ?? "brew 返回码：\(outcome.commandResult.terminationStatus.map { String($0) } ?? "unknown")"
    }
}
