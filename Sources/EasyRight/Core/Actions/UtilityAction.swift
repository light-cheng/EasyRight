import Foundation
import AppKit
import ApplicationServices
import CryptoKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

// MARK: - 二维码面板生命周期持有者
/// 文件作用域强引用：QRCodePanelController 内部的 NSPanel 不会被 UI 框架自动持有，
/// 一旦控制器随 dispatch closure 退栈即析构，面板会瞬间消失。这里用 fileprivate 单
/// 变量持有最近一次打开的控制器，再次生成时旧实例自动被替换并随面板关闭一起释放。
nonisolated(unsafe) fileprivate var activeQRController: QRCodePanelController?

/// 实用小工具类型
public enum UtilityType: String, Codable, Sendable {
    case calculateMD5 = "calculateMD5"
    case calculateSHA256 = "calculateSHA256"
    case toggleHiddenFiles = "toggleHiddenFiles"
    case textToQRCode = "textToQRCode"
    case convertToPNG = "convertToPNG"
    case convertToJPEG = "convertToJPG"
}

public final class UtilityAction: MenuAction, Sendable {
    public let actionId: String
    public var localizedTitle: String {
        switch utilityType {
        case .calculateMD5:
            return L10n.tr("获取文件 MD5 校验码", "Calculate MD5 Checksum")
        case .calculateSHA256:
            return L10n.tr("获取文件 SHA256 校验码", "Calculate SHA256 Checksum")
        case .toggleHiddenFiles:
            return L10n.tr("切换显示隐藏文件", "Toggle Hidden Files")
        case .textToQRCode:
            return L10n.tr("从剪贴板生成二维码", "Generate QR Code from Clipboard")
        case .convertToPNG:
            return L10n.tr("转换为 PNG 格式", "Convert to PNG")
        case .convertToJPEG:
            return L10n.tr("转换为 JPEG 格式", "Convert to JPEG")
        }
    }
    public let iconName: String?
    public let category: ActionCategory = .utility
    
    public let utilityType: UtilityType
    private let imageConverter: any ImageConverterProtocol

    private static let hashRunner = BackgroundActionRunner(
        actionLabel: "utility.hash",
        ioQueueLabel: "com.easyright.app.utility-hash-io"
    )
    private static let imageConversionRunner = BackgroundActionRunner(
        actionLabel: "utility.image-conversion",
        ioQueueLabel: "com.easyright.app.utility-image-conversion-io"
    )

    public var tier: ActionTier {
        switch utilityType {
        case .calculateSHA256, .textToQRCode:
            return .essential
        case .calculateMD5, .convertToPNG, .convertToJPEG:
            return .professional
        case .toggleHiddenFiles:
            return .advanced
        }
    }

    public var isHighRisk: Bool {
        return tier == .advanced
    }

    public var requiresExistingTargets: Bool {
        switch utilityType {
        case .toggleHiddenFiles, .textToQRCode:
            return false
        case .calculateMD5, .calculateSHA256, .convertToPNG, .convertToJPEG:
            return true
        }
    }

    public var isEnabledByDefault: Bool {
        return tier == .essential
    }

    public var riskDescription: String? {
        if utilityType == .toggleHiddenFiles {
            return L10n.tr(
                "切换 Finder 隐藏文件显示；授予辅助功能权限后可无感即时切换，无需重启 Finder。",
                "Toggles hidden files in Finder; switches instantly with Accessibility permission without restarting Finder."
            )
        }
        return nil
    }
    
    public init(type: UtilityType, imageConverter: any ImageConverterProtocol = DefaultImageConverter()) {
        self.utilityType = type
        self.imageConverter = imageConverter
        self.actionId = "easyright.action.utility.\(type.rawValue)"
        
        switch type {
        case .calculateMD5:
            self.iconName = "number.square"
        case .calculateSHA256:
            self.iconName = "number.square.fill"
        case .toggleHiddenFiles:
            self.iconName = "eye.slash"
        case .textToQRCode:
            self.iconName = "qrcode"
        case .convertToPNG:
            self.iconName = "photo"
        case .convertToJPEG:
            self.iconName = "photo.fill"
        }
    }
    
    public func isAvailable(for targetURLs: [URL]) -> Bool {
        return isAvailable(for: targetURLs, isContainer: false)
    }
    
    public func isAvailable(for targetURLs: [URL], isContainer: Bool) -> Bool {
        if isContainer {
            // 右键空白背景 (Container) 时：
            switch utilityType {
            case .toggleHiddenFiles, .textToQRCode:
                return true // 切换隐藏文件与二维码无需选中文件也极其有用
            case .calculateMD5, .calculateSHA256, .convertToPNG, .convertToJPEG:
                return false // 哈希校验和图片格式转换在空白背景下毫无意义，直接隐藏
            }
        } else {
            // 正常选中项目 (Items) 时：
            switch utilityType {
            case .toggleHiddenFiles:
                return true // 依然可以切换
            case .calculateMD5, .calculateSHA256:
                // 必须选中且只操作单个文件（非目录）
                guard targetURLs.count == 1, let first = targetURLs.first else { return false }
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir) && !isDir.boolValue
            case .textToQRCode:
                return true // 文本生成二维码依然可用
            case .convertToPNG, .convertToJPEG:
                // 必须选中了至少一个项目，且选中的每一个项目都必须是物理文件（绝非目录）且为受支持的图片格式
                guard !targetURLs.isEmpty else { return false }
                let supportedExts = ["png", "jpg", "jpeg", "webp", "heic", "tiff", "gif", "bmp"]
                for url in targetURLs {
                    var isDir: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue else {
                        return false // 如果其中有任何一个是目录，则此格式转换动作不适用
                    }
                    let ext = url.pathExtension.lowercased()
                    guard supportedExts.contains(ext) else {
                        return false // 如果其中有任何一个不是受支持的图片格式，则不适用
                    }
                }
                return true
            }
        }
    }
    
    public func execute(targetURLs: [URL]) -> Bool {
        submit(targetURLs: targetURLs, completion: { _ in }) == .accepted
    }

    public func submit(
        targetURLs: [URL],
        completion: @escaping @Sendable (ActionCompletionStatus) -> Void
    ) -> ActionSubmission {
        switch utilityType {
        case .calculateMD5, .calculateSHA256:
            guard let first = targetURLs.first else {
                completion(.failed)
                return .rejected
            }
            submitHash(for: first, completion: completion)
            return .accepted

        case .toggleHiddenFiles:
            return submitToggleHiddenFiles(completion: completion)

        case .textToQRCode:
            DispatchQueue.main.async { [self] in
                completion(generateQRCodeFromClipboard() ? .succeeded : .failed)
            }
            return .accepted

        case .convertToPNG, .convertToJPEG:
            guard !targetURLs.isEmpty else {
                SharedHUDManager.show(
                    title: "转换无效",
                    content: "未选中任何有效的图片文件进行转换",
                    isSuccess: false
                )
                completion(.failed)
                return .rejected
            }

            let isPNG = (utilityType == .convertToPNG)
            let formatStr = isPNG ? "PNG" : "JPEG"
            let urls = targetURLs
            let converter = imageConverter
            Self.imageConversionRunner.submit({
                Self.convertImages(urls, toFormat: formatStr, using: converter)
            }, completion: completion)
            return .accepted
        }
    }

    // runOnMainThread/confirmToggleHiddenFiles 已退役：
    // 全部走 InteractiveActionRunner（toggleHiddenRunner），
    // 主线程负责 prompt，后台负责 perform。
    
    // MARK: - 1. 流式哈希计算
    private func submitHash(
        for url: URL,
        completion: @escaping @Sendable (ActionCompletionStatus) -> Void
    ) {
        let algorithm: HashAlgorithm = utilityType == .calculateSHA256 ? .sha256 : .md5
        let label = utilityType == .calculateSHA256 ? "SHA256" : "MD5"
        // 大文件哈希可能耗时较长，提前展示"正在计算"让用户感知进度。
        SharedHUDManager.show(title: "正在计算 \(label)", content: url.lastPathComponent, isSuccess: true)
        Self.hashRunner.submit {
            do {
                let hashString = try FileHashCalculator.hashFile(at: url, algorithm: algorithm)
                Task { @MainActor in
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(hashString, forType: .string)
                    SharedHUDManager.show(
                        title: "\(label) 计算完成",
                        content: "已复制到剪贴板",
                        isSuccess: true
                    )
                    completion(.succeeded)
                }
            } catch {
                let description = error.localizedDescription
                AppLog.error("流式计算 \(label) 失败: \(description)", category: .action)
                Task { @MainActor in
                    SharedHUDManager.show(
                        title: "\(label) 计算失败",
                        content: description,
                        isSuccess: false
                    )
                    completion(.failed)
                }
            }
        }
    }

    private static func convertImages(
        _ urls: [URL],
        toFormat format: String,
        using converter: any ImageConverterProtocol
    ) -> ActionCompletionStatus {
        var successCount = 0
        var failureCount = 0
        var lastErrorMessage = "未知错误"
        let totalCount = urls.count

        for (index, url) in urls.enumerated() {
            if totalCount > 1 {
                SharedHUDManager.show(
                    title: "正在转换图片",
                    content: "进度: \(index + 1) / \(totalCount)",
                    isSuccess: true
                )
            }

            switch converter.convert(url: url, toFormat: format) {
            case .success(let destinationURL):
                successCount += 1
                AppLog.info("图片转换成功: \(destinationURL.path)", category: .action)
            case .failure(let error):
                failureCount += 1
                lastErrorMessage = error.localizedDescription
                AppLog.error("图片转换失败: \(lastErrorMessage)", category: .action)
            }
        }

        let title: String
        let content: String
        let isSuccess: Bool
        if failureCount == 0 {
            title = "批量转换完成"
            content = "已成功将 \(successCount) 张图片转换为 \(format) 格式"
            isSuccess = true
        } else if successCount == 0 {
            title = "批量转换失败"
            content = "转换失败。原因：\(lastErrorMessage)"
            isSuccess = false
        } else {
            title = "转换部分成功"
            content = "成功转换 \(successCount) 张，失败 \(failureCount) 张。最近错误：\(lastErrorMessage)"
            isSuccess = false
        }

        Task { @MainActor in
            SharedHUDManager.show(title: title, content: content, isSuccess: isSuccess)
        }
        return failureCount == 0 ? .succeeded : .failed
    }
    
    // MARK: - 2. 显示/隐藏隐藏文件
    /// 进通用 InteractiveActionRunner：
    /// - prompt 主线程检测辅助功能权限：已授权则零弹窗走原生快捷键 `⌘⇧.` 无感切换；未授权时引导授权或兜底重启 Finder；
    /// - perform 在后台串行队列触发 `CGEvent` 或 `defaults write + killall Finder`。
    private func submitToggleHiddenFiles(
        completion: @escaping @Sendable (ActionCompletionStatus) -> Void
    ) -> ActionSubmission {
        let outcome = UtilityAction.toggleHiddenRunner.run(
            prompt: { () -> ToggleHiddenExecutionPlan? in
                UtilityAction.resolveToggleHiddenExecutionPlan()
            },
            perform: { plan in
                UtilityAction.performToggleHiddenFiles(plan: plan)
            },
            completion: completion
        )
        return outcome == .accepted ? .accepted : .rejected
    }

    // MARK: - 3. 生成二维码
    @MainActor
    private func generateQRCodeFromClipboard() -> Bool {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            SharedHUDManager.show(
                title: "生成二维码失败",
                content: "剪贴板中未检测到有效文本，请先拷贝文本后再试",
                isSuccess: false
            )
            return false
        }
        
        guard let data = text.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            SharedHUDManager.show(
                title: "生成二维码失败",
                content: "系统二维码生成滤镜 CIFilter 初始化失败",
                isSuccess: false
            )
            return false
        }
        
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("H", forKey: "inputCorrectionLevel") // 高纠错
        
        guard let ciImage = filter.outputImage else {
            SharedHUDManager.show(
                title: "生成二维码失败",
                content: "未能从 CIFilter 生成目标 CIImage",
                isSuccess: false
            )
            return false
        }
        
        // 放大二维码，避免高清晰度下像素模糊
        let transform = CGAffineTransform(scaleX: 10, y: 10)
        let scaledImage = ciImage.transformed(by: transform)
        
        let rep = NSCIImageRep(ciImage: scaledImage)
        let nsImage = NSImage(size: rep.size)
        nsImage.addRepresentation(rep)
        
        // 把 NSPanel 装配 / 保存 PNG / 拷贝图片三件事交给 QRCodePanelController。
        let controller = QRCodePanelController(image: nsImage, text: text)
        activeQRController = controller
        controller.show()
        SharedHUDManager.show(
            title: "二维码已生成",
            content: "剪贴板内容已转为二维码",
            isSuccess: true
        )
        return true
    }
    

}
public extension Data {
    struct HexEncodingOptions: OptionSet, Sendable {
        public let rawValue: Int
        public static let upperCase = HexEncodingOptions(rawValue: 1 << 0)
        public init(rawValue: Int) {
            self.rawValue = rawValue
        }
    }
}

// MARK: - 5. 图片格式转换接口与默认实现
/// 图像转换服务协议，方便后续灵活变更转换实现或支持更多格式
public protocol ImageConverterProtocol: Sendable {
    func convert(url: URL, toFormat format: String) -> Result<URL, Error>
}

/// 默认的图像转换器实现
public final class DefaultImageConverter: ImageConverterProtocol {
    public init() {}
    
    public func convert(url: URL, toFormat format: String) -> Result<URL, Error> {
        let normalizedFormat = format.lowercased()
        guard normalizedFormat == "png" || normalizedFormat == "jpeg" || normalizedFormat == "jpg" else {
            return .failure(NSError(domain: "com.easyright.ImageConverter", code: 400, userInfo: [NSLocalizedDescriptionKey: "不支持的目标转换格式：\(format)"]))
        }
        
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else {
            return .failure(NSError(domain: "com.easyright.ImageConverter", code: 404, userInfo: [NSLocalizedDescriptionKey: "无法读取或解析输入图片文件"]))
        }
        
        let destExt = normalizedFormat == "png" ? "png" : "jpg"
        let destURL = url.deletingPathExtension().appendingPathExtension(destExt)
        
        // 自动重名处理
        var finalDestURL = destURL
        var counter = 1
        while FileManager.default.fileExists(atPath: finalDestURL.path) {
            finalDestURL = url.deletingPathExtension().deletingLastPathComponent()
                .appendingPathComponent("\(url.deletingPathExtension().lastPathComponent) \(counter)")
                .appendingPathExtension(destExt)
            counter += 1
        }
        
        let destinationType = normalizedFormat == "png" ? UTType.png : UTType.jpeg
        guard let destination = CGImageDestinationCreateWithURL(
            finalDestURL as CFURL,
            destinationType.identifier as CFString,
            1,
            nil
        ) else {
            return .failure(NSError(domain: "com.easyright.ImageConverter", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法创建目标图像编码器"]))
        }

        let properties: CFDictionary? = normalizedFormat == "png"
            ? nil
            : [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
        CGImageDestinationAddImageFromSource(destination, source, 0, properties)

        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: finalDestURL)
            return .failure(NSError(domain: "com.easyright.ImageConverter", code: 500, userInfo: [NSLocalizedDescriptionKey: "生成目标图像文件失败"]))
        }
        return .success(finalDestURL)
    }
}

// MARK: - toggleHiddenFiles 公共支持（InteractiveActionRunner 拆出的纯函数）
extension UtilityAction {

    enum ToggleHiddenExecutionPlan: Sendable {
        case nativeShortcut
        case relaunchFinder
    }

    /// 与 transferRunner 通过 InteractiveActionGate 共享 modal 互斥。
    /// toggleHiddenRunner 自带串行 IO 队列：多次切换不会并发抢 Finder。
    static let toggleHiddenRunner = InteractiveActionRunner(
        actionLabel: "utility.toggleHidden",
        ioQueueLabel: "com.easyright.app.utility-toggle-hidden-io"
    )

    static func parseShowAllFilesValue(_ raw: String) -> Bool {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "yes" || normalized == "1" || normalized == "true"
    }

    /// 主线程：检测是否具备辅助功能权限。
    /// - 已授权：直接走原生 `⌘⇧.` 无感切换，不弹确认窗、不重启 Finder。
    /// - 未授权：弹窗引导授予辅助功能权限，或允许用户选择重启 Finder（保留窗口）作为临时兜底。
    @MainActor
    static func resolveToggleHiddenExecutionPlan() -> ToggleHiddenExecutionPlan? {
        dispatchPrecondition(condition: .onQueue(.main))
        if AXIsProcessTrusted() {
            return .nativeShortcut
        }

        let alert = NSAlert()
        alert.messageText = L10n.tr(
            "无感切换需要辅助功能权限",
            "Accessibility Required for Instant Toggle"
        )
        alert.informativeText = L10n.tr(
            "授予辅助功能权限后，EasyRight 可直接触发 Finder 原生快捷键（⌘⇧.），无需重启或关闭任何 Finder 窗口。\n\n你也可以暂时选择重启 Finder 来生效（会自动恢复已打开的窗口）。",
            "With Accessibility permission, EasyRight triggers Finder's native shortcut (⌘⇧.) instantly without restarting or closing any windows.\n\nYou can also choose to relaunch Finder instead (open windows will be restored automatically)."
        )
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.tr("前往授权辅助功能（推荐）", "Grant Accessibility (Recommended)"))
        alert.addButton(withTitle: L10n.tr("重启 Finder 切换", "Relaunch Finder to Toggle"))
        alert.addButton(withTitle: L10n.tr("取消", "Cancel"))
        alert.window.level = .modalPanel
        alert.window.orderFrontRegardless()

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            return nil
        case .alertSecondButtonReturn:
            return .relaunchFinder
        default:
            return nil
        }
    }

    static func performToggleHiddenFiles(plan: ToggleHiddenExecutionPlan) -> ActionCompletionStatus {
        switch plan {
        case .nativeShortcut:
            return performNativeShortcutToggle()
        case .relaunchFinder:
            return performDefaultsRelaunchToggle()
        }
    }

    /// 通过触发 Finder 原生 `⌘⇧.` 快捷键即时切换隐藏文件，不关闭或重启任何 Finder 窗口。
    private static func performNativeShortcutToggle() -> ActionCompletionStatus {
        let wasShowing = readShowAllFilesPreference()

        let finderActivatedSynchronously: Bool = DispatchQueue.main.sync {
            guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
                return false
            }
            let alreadyActive = finder.isActive
            if !alreadyActive {
                if #available(macOS 14.0, *) {
                    finder.activate()
                } else {
                    finder.activate(options: .activateIgnoringOtherApps)
                }
            }
            return alreadyActive
        }

        if !finderActivatedSynchronously {
            Thread.sleep(forTimeInterval: 0.1)
        }

        let source = CGEventSource(stateID: .hidSystemState)
        let periodKeyCode: CGKeyCode = 0x2F // '.'
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: periodKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: periodKeyCode, keyDown: false) else {
            AppLog.error("无法创建 Cmd+Shift+. CGEvent 事件", category: .action)
            SharedHUDManager.show(
                title: L10n.tr("切换失败", "Toggle Failed"),
                content: L10n.tr("无法构造系统快捷键事件，请检查辅助功能权限", "Failed to synthesize shortcut event. Check Accessibility permissions."),
                isSuccess: false
            )
            return .failed
        }

        let flags: CGEventFlags = [.maskCommand, .maskShift]
        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)

        Thread.sleep(forTimeInterval: 0.15)
        let nowShowing = readShowAllFilesPreference()
        let content: String
        if nowShowing != wasShowing {
            let stateText = nowShowing ? L10n.tr("显示", "Shown") : L10n.tr("隐藏", "Hidden")
            content = L10n.tr(
                "已即时切换隐藏文件为：【\(stateText)】（无需重启 Finder）",
                "Hidden files toggled to: \(stateText) (no Finder restart)"
            )
        } else {
            content = L10n.tr(
                "已触发 Finder 原生显示/隐藏切换（⌘⇧.）",
                "Triggered Finder native hidden files toggle (⌘⇧.)"
            )
        }

        SharedHUDManager.show(
            title: L10n.tr("已切换隐藏文件", "Hidden Files Toggled"),
            content: content,
            isSuccess: true
        )
        return .succeeded
    }

    /// 无辅助功能权限时的兜底方案：写 `AppleShowAllFiles` 并通过 `killall Finder` 让 launchd 拉回，保留已打开窗口。
    private static func performDefaultsRelaunchToggle() -> ActionCompletionStatus {
        do {
            let currentShowing = readShowAllFilesPreference()
            let nextShowing = !currentShowing

            let write = Process()
            write.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
            write.arguments = ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", nextShowing ? "true" : "false"]
            try write.run()
            write.waitUntilExit()
            try requireSuccessfulExit(write, label: L10n.tr("写入 Finder 偏好", "Write Finder preferences"))

            let restart = Process()
            restart.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            restart.arguments = ["Finder"]
            try restart.run()
            restart.waitUntilExit()
            try requireSuccessfulExit(restart, label: L10n.tr("重启 Finder", "Relaunch Finder"))

            let stateText = nextShowing ? L10n.tr("显示", "Shown") : L10n.tr("隐藏", "Hidden")
            SharedHUDManager.show(
                title: L10n.tr("系统配置更新成功", "Finder Preference Updated"),
                content: L10n.tr("已切换系统隐藏文件状态为：【\(stateText)】", "Hidden files are now: \(stateText)"),
                isSuccess: true
            )
            return .succeeded
        } catch {
            AppLog.error("切换显示隐藏文件失败: \(error.localizedDescription)", category: .action)
            SharedHUDManager.show(
                title: L10n.tr("切换状态失败", "Toggle Failed"),
                content: L10n.tr(
                    "在调用系统指令 defaults 或重启 Finder 时发生错误：\(error.localizedDescription)",
                    "Error updating defaults or relaunching Finder: \(error.localizedDescription)"
                ),
                isSuccess: false
            )
            return .failed
        }
    }

    private static func readShowAllFilesPreference() -> Bool {
        let read = Process()
        read.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        read.arguments = ["read", "com.apple.finder", "AppleShowAllFiles"]
        let pipe = Pipe()
        read.standardOutput = pipe
        read.standardError = Pipe()
        do {
            try read.run()
            read.waitUntilExit()
            guard read.terminationStatus == 0 else { return false }
            let raw = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: raw, encoding: .utf8) ?? ""
            return parseShowAllFilesValue(text)
        } catch {
            return false
        }
    }

    private static func requireSuccessfulExit(_ process: Process, label: String) throws {
        guard process.terminationStatus == 0 else {
            throw NSError(
                domain: "com.easyright.UtilityAction",
                code: Int(process.terminationStatus),
                userInfo: [
                    NSLocalizedDescriptionKey: L10n.tr(
                        "\(label)失败，退出码 \(process.terminationStatus)",
                        "\(label) failed with exit code \(process.terminationStatus)"
                    )
                ]
            )
        }
    }
}
