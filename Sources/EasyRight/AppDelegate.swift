import Cocoa
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    
    fileprivate static var instance: AppDelegate?

    var window: NSWindow?
    private var folderMonitor: SharedFolderMonitor?
    private var menuBarController: MenuBarController?

    /// 专用串行队列：所有 processPendingAction 的真实工作都跑在这里。
    /// 必须用串行队列（不是 .global）：
    /// - 天然保证消费循环的串行性，无需额外锁；
    /// - 同名右键动作短时间内突发 N 次时，按 FIFO 顺序消费，避免 ActionConfigCache /
    ///   NSPasteboard / HUD 在并发 dispatch 路径上互相踩踏；
    /// - 不挂主线程：避免 applicationDidFinishLaunching 阶段第一笔 dispatch
    ///   触发 cfprefsd XPC 同步等待时把 main runloop 锁死（压测捕获的 P0 死锁）。
    private let pendingActionDispatchQueue = DispatchQueue(
        label: "com.easyright.app.pending-dispatch",
        qos: .userInitiated
    )
    
    func applicationDidFinishLaunching(_ aNotification: Notification) {
        // 0. 前置灾难自愈检测：检查是否需要从持久化备份自动还原配置（如重装后沙盒容器被清理）
        let didRestore = SharedStorageManager.shared.checkAndRestoreBackupIfNeeded()
        if didRestore {
            SharedHUDManager.show(
                title: L10n.tr("配置已自动恢复", "Configuration Restored"),
                content: L10n.tr("已为您无感还原先前的右键菜单配置", "Your previous context menu settings have been restored"),
                iconName: "arrow.counterclockwise.circle",
                isSuccess: true
            )
        }

        // 1. 初始化并注册系统自带的右键菜单动作
        registerDefaultActions()
        NSApp.servicesProvider = FinderServicesProvider.shared
        FinderQuickServiceManager.shared.start()
        
        // 2. 监听来自 Extension 的纯信号通知（双保险机制一：分布式空信号通知，强制指定 suspensionBehavior: .deliverImmediately）
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleExtensionActionSignal(_:)),
            name: Notification.Name("com.easyright.app.triggerActionSignal"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )

        // P1-2：先把上次进程崩溃前未 ack 的 InFlight 孤儿事件搬回 PendingActions，
        // 再启动 folder-monitor。这样 reclaim 出来的事件会被本轮 processPendingAction 自然消费。
        SharedStorageManager.shared.reclaimAbandonedInFlightActions()
        
        // 3. 挂载 DispatchSource 动作队列监听服务。
        let pendingActionsURL = SharedStorageManager.shared.pendingActionsDirectoryURL
        let monitor = SharedFolderMonitor(folderURL: pendingActionsURL)
        monitor.onFolderChanged = { [weak self] in
            guard let self = self else { return }
            self.processPendingAction()
        }
        monitor.start()
        self.folderMonitor = monitor
        
        // 【关键修复】：启动后立刻检查并消费一次可能早已落盘的中介动作，彻底根治冷启动下拉起主程序却丢失首次点击事件的 Bug！
        self.processPendingAction()
        
        // 4. 设置窗口改为按需懒加载：静默后台常驻时不创建 NSWindow 或 SwiftUI 视图树，避免空闲时占用资源。
        // 主程序默认保持安静的菜单栏形态；是否展示设置页由启动来源决定。
        NSApp.setActivationPolicy(.accessory)
        menuBarController = MenuBarController(onOpenSettings: { [weak self] in
            self?.showSettingsWindow()
        })
        showSettingsWindowIfNeededForLaunch()
        handlePermissionRefreshLaunchIfNeeded()
        
        AppLog.info("[App] EasyRight宿主程序启动并初始化完成 (双保险中介链路就绪)", category: .host)
    }
    
    @objc private func handleExtensionActionSignal(_ notification: Notification) {
        AppLog.debug("[App] 收到 Extension 代理执行信号通知 (分布式信号渠道触发)", category: .host)
        processPendingAction()
    }
    
    /// PendingActions 消费的对外入口。任何线程都可以调用，立即返回，
    /// 不会阻塞调用者（applicationDidFinishLaunching、kqueue 回调、分布式通知都是合法入口）。
    ///
    /// 设计原因（压测捕获的 P0 死锁复盘）：
    /// - 旧实现：在 applicationDidFinishLaunching 主线程上同步消费 PendingActions；
    ///   reclaim 把孤儿搬回 Pending 后，第一笔 dispatch 一旦走到 SharedHUDManager.show
    ///   → SharedStorageManager.getBool → cfprefsd XPC 同步等待，main runloop 还没起来，
    ///   cfprefsd 的回应没人接，进程永久 __ulock_wait 死锁；
    /// - 修复：消费循环全部下沉到 pendingActionDispatchQueue，主线程 0 阻塞。
    private func processPendingAction() {
        pendingActionDispatchQueue.async { [weak self] in
            self?.drainPendingActions()
        }
    }

    /// 真正的消费循环（只在串行队列 pendingActionDispatchQueue 上跑）。
    private func drainPendingActions() {
        // P1-2：lease 形式拿事件——文件已搬到 InFlight/<pid>/，dispatcher 跑完才 ack 删除。
        // 中途崩溃/强退都会被下次启动的 reclaim 救回。
        let leases = SharedStorageManager.shared.consumePendingActionLeases()
        guard !leases.isEmpty else { return }

        SharedStorageManager.shared.writeLog("[App] [processPendingAction] 开始消费动作队列，事件数: \(leases.count)")

        for lease in leases {
            let event = lease.event
            SharedStorageManager.shared.writeLog("[App] [processPendingAction] 成功解析动作: \(event.actionId), 目标路径总数: \(event.paths.count), eventId: \(event.id)")

            let urls = event.paths.map { URL(fileURLWithPath: $0) }

            // 【线程性能优化】：移除外层强制主线程分发，直接在 SharedFolderMonitor 的高特权后台并发队列中同步执行 I/O 和计算。
            // 这彻底释放了主线程，消除 UI 线程卡顿引起的动作延迟。涉及到 UI 的悬浮 HUD 和二维码窗口在 UtilityAction 内部已安全包装了 DispatchQueue.main.async。
            SharedStorageManager.shared.writeLog("[App] [processPendingAction] 即将由 ActionDispatcher 分发动作 \(event.actionId)...")
            let submission = ActionDispatcher.shared.submit(
                actionId: event.actionId,
                targetURLs: urls,
                invocationKind: event.invocationKind
            ) { status in
                SharedStorageManager.shared.writeLog(
                    "[App] [processPendingAction] 动作 \(event.actionId) 到达终态: \(String(describing: status))"
                )
                SharedStorageManager.shared.acknowledge(lease)
            }
            if submission == .rejected {
                SharedStorageManager.shared.writeLog(
                    "[App] [processPendingAction] 动作 \(event.actionId) 未被接管，已按失败终态确认",
                    level: .error
                )
            }
        }
    }
    
    func applicationWillTerminate(_ aNotification: Notification) {
        folderMonitor?.stop()
        FinderQuickServiceManager.shared.stop()
    }
    
    /// 注册默认的一套右键快捷操作
    private func registerDefaultActions() {
        let actions = DefaultActionRegistry.registerAll()
        SharedStorageManager.shared.migrateSettingsIfNeeded(actions: actions)
        ActionConfigCache.shared.preheat()
        AppLog.info("[App] 已成功注册 \(actions.count) 个核心右键动作", category: .host)
    }
    
    private var isSilentLaunchEnabled: Bool {
        SharedStorageManager.shared.getBool(
            forKey: LaunchPresentationPolicy.silentLaunchKey,
            defaultValue: true
        )
    }

    private func showSettingsWindowIfNeededForLaunch() {
        evaluateLaunchPresentation()

        // LSUIElement app 在 didFinishLaunching 时可能还没来得及成为 active/frontmost。
        // 延迟做一次二次判断，避免用户从启动台/Applications 主动打开却看不到窗口。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.evaluateLaunchPresentation()
        }
    }

    private func ensureSettingsWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let mainWindowView = MainActor.assumeIsolated {
            MainWindowView()
        }
        let newWindow = NSWindow(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: DesignTokens.Layout.windowIdealWidth,
                height: DesignTokens.Layout.windowIdealHeight
            ),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newWindow.minSize = NSSize(
            width: DesignTokens.Layout.windowMinWidth,
            height: DesignTokens.Layout.windowMinHeight
        )
        newWindow.titlebarAppearsTransparent = true
        newWindow.titleVisibility = .hidden
        // 【关键修复】：必须显式禁用全窗口背景移动，否则 AppKit 会将列表项、画布拖拽排序手柄及子菜单的
        // 拖拽手势（.onDrag）错误拦截为移动整个主窗口，导致用户拖拽动作重排时把窗口拖跑了！
        // 窗口移动能力由 MainWindowView 顶部工具栏专属的 WindowDragArea 提供。
        newWindow.isMovableByWindowBackground = false
        // ARC 下关闭窗口后需手动释放引用，避免 AppKit 自动二次释放导致崩溃。
        newWindow.isReleasedWhenClosed = false
        newWindow.delegate = self
        newWindow.title = "EasyRight"
        newWindow.center()
        newWindow.setFrameAutosaveName("MainWindow")
        newWindow.contentView = NSHostingView(rootView: mainWindowView)
        self.window = newWindow
        return newWindow
    }

    private func evaluateLaunchPresentation() {
        guard !(window?.isVisible ?? false) else { return }

        let context = LaunchPresentationPolicy.context(
            arguments: CommandLine.arguments,
            appIsActive: NSApp.isActive,
            frontmostBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            ownBundleIdentifier: Bundle.main.bundleIdentifier
        )

        if LaunchPresentationPolicy.shouldShowSettingsWindowOnLaunch(
            silentLaunchEnabled: isSilentLaunchEnabled,
            context: context
        ) {
            showSettingsWindow()
        }
    }

    private func handlePermissionRefreshLaunchIfNeeded() {
        guard CommandLine.arguments.contains(LaunchPresentationPolicy.permissionRefreshArgument) else {
            return
        }

        SystemReloader.postConfigChanged()
        SharedHUDManager.show(
            title: L10n.tr("正在刷新 Finder", "Refreshing Finder"),
            content: L10n.tr("已重新打开 EasyRight，正在让 Finder 按新权限加载右键菜单", "Relaunched EasyRight; reloading Finder context menu with updated permissions"),
            isSuccess: true
        )

        DispatchQueue.global(qos: .userInitiated).async {
            let result = SystemReloader.restartFinder()
            DispatchQueue.main.async {
                guard !result.isSuccess else { return }
                SharedHUDManager.show(
                    title: L10n.tr("Finder 重启失败", "Failed to Restart Finder"),
                    content: result.errorDescription ?? L10n.tr("请手动重启 Finder 或重新登录后再试", "Please restart Finder manually or log out and back in"),
                    isSuccess: false
                )
            }
        }
    }
    
    @objc func showSettingsWindow() {
        let settingsWindow = ensureSettingsWindow()
        // 转换激活策略为 .regular 模式（显示 Dock 图标并置顶）
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if settingsWindow.isMiniaturized {
            settingsWindow.deminiaturize(nil)
        }
        settingsWindow.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
    
    // MARK: - NSWindowDelegate (常驻后台静默运行生命周期拦截与激活策略切换)
    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow else { return }

        // 关闭窗口前冲刷防抖队列中的画布改动，避免未落盘修改丢失
        MainActor.assumeIsolated {
            AppMenuStateCoordinator.shared.flushPendingSave()
        }

        // 彻底卸载 SwiftUI 视图树并释放窗口资源
        closingWindow.contentView = nil
        closingWindow.delegate = nil
        if window === closingWindow {
            window = nil
        }

        // 转换激活策略回 .accessory 模式，移除 Dock 图标常驻后台
        NSApp.setActivationPolicy(.accessory)
        SharedStorageManager.shared.writeLog("[App] 偏好设置窗口已关闭并卸载视图树，宿主程序降级为 .accessory 常驻后台运行")
    }

    func windowDidMiniaturize(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        SharedStorageManager.shared.writeLog("[App] 偏好设置窗口已最小化，宿主程序自动降级为 .accessory 模式")
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        SharedStorageManager.shared.writeLog("[App] 偏好设置窗口从最小化恢复，宿主程序提升为 .regular 模式")
    }
    
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettingsWindow()
        return true
    }
}

// MARK: - 纯代码 AppKit 生命周期终极托管入口
@main
struct AppMain {
    static func main() {
        AppLog.info("[AppMain] 纯代码自定义入口启动...", category: .host)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        AppDelegate.instance = delegate
        app.delegate = delegate
        AppLog.debug("[AppMain] 手动绑定 Delegate 成功，即将通过 app.run() 启动事件循环...", category: .host)
        app.run()
    }
}
