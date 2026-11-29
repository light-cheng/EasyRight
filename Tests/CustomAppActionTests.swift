import XCTest
import AppKit
@testable import EasyRightCore

final class CustomAppActionTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDir = dir
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
            InstalledAppRegistry.shared.overrideResolverForTesting = nil
        }
    }

    @MainActor
    func testCustomAppTargetFilterLocalization() {
        let previousLanguage = AppLanguageManager.shared.language
        defer { AppLanguageManager.shared.language = previousLanguage }

        AppLanguageManager.shared.language = .zhHans
        XCTAssertEqual(CustomAppTargetFilter.all.displayName, "全部文件与文件夹")
        XCTAssertEqual(CustomAppTargetFilter.directoriesOnly.displayName, "仅文件夹")
        XCTAssertEqual(CustomAppTargetFilter.filesOnly.displayName, "仅文件")
        XCTAssertTrue(CustomAppTargetFilter.extensions(["zip", "7z", "RAR"]).displayName.contains("zip"))

        AppLanguageManager.shared.language = .en
        XCTAssertEqual(CustomAppTargetFilter.all.displayName, "All Files & Folders")
        XCTAssertEqual(CustomAppTargetFilter.directoriesOnly.displayName, "Folders Only")
        XCTAssertEqual(CustomAppTargetFilter.filesOnly.displayName, "Files Only")
    }

    func testCustomAppActionCodableAndPersistence() throws {
        let testAction = CustomAppAction(
            name: "使用 Keka 压缩/解压",
            bundleIdentifier: "com.aone.keka",
            appPath: "/Applications/Keka.app",
            targetFilter: .extensions(["zip", "7z", "rar", "tar", "gz"]),
            isEnabled: true
        )

        let data = try JSONEncoder().encode(testAction)
        let decoded = try JSONDecoder().decode(CustomAppAction.self, from: data)
        XCTAssertEqual(decoded.id, testAction.id)
        XCTAssertEqual(decoded.name, testAction.name)
        XCTAssertEqual(decoded.bundleIdentifier, "com.aone.keka")
        XCTAssertEqual(decoded.targetFilter, testAction.targetFilter)
        XCTAssertTrue(decoded.isEnabled)

        let storage = SharedStorageManager(sharedContainerURLOverride: tempDir)
        XCTAssertTrue(storage.getCustomAppActions().isEmpty)
        XCTAssertTrue(storage.saveCustomAppActions([testAction], postNotification: false))

        let loaded = storage.getCustomAppActions()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.bundleIdentifier, "com.aone.keka")
    }

    func testCustomAppOpenActionFilteringAndRegistryIntegration() {
        let testAction = CustomAppAction(
            name: "使用 Keka 压缩/解压",
            bundleIdentifier: "com.aone.keka",
            appPath: "/Applications/Keka.app",
            targetFilter: .extensions(["zip", "7z", "rar"]),
            isEnabled: true
        )

        InstalledAppRegistry.shared.overrideResolverForTesting = { bundleId in
            bundleId == "com.aone.keka" ? URL(fileURLWithPath: "/Applications/Keka.app") : nil
        }

        let menuAction = CustomAppOpenAction(customApp: testAction)
        XCTAssertEqual(menuAction.actionId, "easyright.action.customapp.\(testAction.id.uuidString)")
        XCTAssertEqual(menuAction.localizedTitle, "使用 Keka 压缩/解压")
        XCTAssertEqual(menuAction.category, .terminal)
        XCTAssertEqual(menuAction.tier, .professional)
        XCTAssertEqual(menuAction.associatedBundleIdentifier, "com.aone.keka")

        let zipFile = tempDir.appendingPathComponent("sample_archive.zip")
        let txtFile = tempDir.appendingPathComponent("sample_document.txt")
        FileManager.default.createFile(atPath: zipFile.path, contents: Data())
        FileManager.default.createFile(atPath: txtFile.path, contents: Data())

        XCTAssertTrue(menuAction.isAvailable(for: [zipFile]))
        XCTAssertFalse(menuAction.isAvailable(for: [txtFile]))

        let storage = SharedStorageManager(sharedContainerURLOverride: tempDir)
        XCTAssertTrue(storage.saveCustomAppActions([testAction], postNotification: false))
        XCTAssertEqual(DefaultActionRegistry.makeActions().count, 30)

        let allActions = DefaultActionRegistry.makeAllActions(storage: storage)
        XCTAssertEqual(allActions.count, 31)
        XCTAssertTrue(allActions.contains { $0.actionId == menuAction.actionId })
    }
}
