import XCTest
import AppKit
@testable import EasyRightCore

final class CanvasMenuVerificationTest: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDir = dir
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
            ActionTagMapper.resetForTesting()
        }
    }

    func testMenuCanvasItemModelAndCodable() throws {
        let sepUUID = UUID()
        let subUUID = UUID()
        let items: [MenuCanvasItem] = [
            .action(actionId: "new_file_txt"),
            .separator(id: sepUUID),
            .submenu(id: subUUID, title: "开发工具", actionIds: ["open_terminal", "open_vscode"])
        ]

        XCTAssertTrue(items[0].isAction)
        XCTAssertEqual(items[0].actionId, "new_file_txt")
        XCTAssertEqual(items[0].id, "action:new_file_txt")
        XCTAssertFalse(items[0].isSeparator)
        XCTAssertFalse(items[0].isSubmenu)

        XCTAssertTrue(items[1].isSeparator)
        XCTAssertEqual(items[1].uuid, sepUUID)
        XCTAssertEqual(items[1].id, "separator:\(sepUUID.uuidString)")
        XCTAssertFalse(items[1].isAction)

        XCTAssertTrue(items[2].isSubmenu)
        XCTAssertEqual(items[2].title, "开发工具")
        XCTAssertEqual(items[2].actionIds, ["open_terminal", "open_vscode"])
        XCTAssertEqual(items[2].uuid, subUUID)
        XCTAssertEqual(items[2].id, "submenu:\(subUUID.uuidString)")

        let encodedData = try JSONEncoder().encode(items)
        let decodedItems = try JSONDecoder().decode([MenuCanvasItem].self, from: encodedData)
        XCTAssertEqual(decodedItems, items)
    }

    func testSharedStoragePersistenceAndBackwardCompatibility() {
        let storage = SharedStorageManager(sharedContainerURLOverride: tempDir)

        let defaults = storage.defaultCanvasItems()
        XCTAssertFalse(defaults.isEmpty)
        XCTAssertNil(storage.getCanvasItems())
        XCTAssertEqual(storage.canvasItems, defaults)

        storage.setBool(true, forKey: "enable_action_custom_test")
        storage.setStringArray(["favorite_1"], forKey: SharedStorageManager.Keys.favoriteActionIds)

        let customCanvas: [MenuCanvasItem] = [
            .action(actionId: "custom_test"),
            .separator(id: UUID()),
            .submenu(id: UUID(), title: "自定义", actionIds: ["fav_1", "fav_2"])
        ]

        let saved = storage.saveCanvasItems(customCanvas, postNotification: false)
        XCTAssertTrue(saved)
        XCTAssertEqual(storage.getCanvasItems(), customCanvas)
        XCTAssertEqual(storage.canvasItems, customCanvas)
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.actionConfigURL.path))
        XCTAssertTrue(storage.getBool(forKey: "enable_action_custom_test"))
        XCTAssertEqual(storage.getStringArray(forKey: SharedStorageManager.Keys.favoriteActionIds), ["favorite_1"])
    }

    func testActionTagMapperRoundTrip() {
        ActionTagMapper.resetForTesting()
        let tag1 = ActionTagMapper.getTag(for: "action_a", invocationKind: .items)
        let tag2 = ActionTagMapper.getTag(for: "action_b", invocationKind: .items)
        let tag1Again = ActionTagMapper.getTag(for: "action_a", invocationKind: .items)
        let tag1Container = ActionTagMapper.getTag(for: "action_a", invocationKind: .container)

        XCTAssertEqual(tag1, tag1Again)
        XCTAssertNotEqual(tag1, tag2)
        XCTAssertNotEqual(tag1, tag1Container)

        let sel1 = ActionTagMapper.getSelection(for: tag1)
        XCTAssertEqual(sel1?.actionId, "action_a")
        XCTAssertEqual(sel1?.invocationKind, .items)
    }

    func testMenuLayoutNativeNSMenuConstructionAndFallback() throws {
        ActionTagMapper.resetForTesting()
        let allActions = DefaultActionRegistry.makeActions()
        XCTAssertGreaterThanOrEqual(allActions.count, 3)

        let act1 = allActions[0].actionId
        let act2 = allActions[1].actionId
        let act3 = allActions[2].actionId

        let testCanvas: [MenuCanvasItem] = [
            .separator(),
            .action(actionId: act1),
            .separator(),
            .separator(),
            .action(actionId: act2),
            .submenu(title: "子菜单测试", actionIds: [act3]),
            .separator()
        ]

        let menu = FinderMenuLayoutBuilder.buildNSMenu(
            title: "TestMenu",
            canvasItems: testCanvas,
            actions: allActions,
            isEnabled: { _ in true },
            isFavorite: { _ in false },
            isAvailable: { _ in true },
            itemFactory: { action in
                let item = NSMenuItem(title: action.localizedTitle, action: nil, keyEquivalent: "")
                item.tag = ActionTagMapper.getTag(for: action.actionId, invocationKind: .items)
                return item
            }
        )

        XCTAssertEqual(menu.items.count, 4)
        XCTAssertFalse(menu.items[0].isSeparatorItem)
        XCTAssertTrue(menu.items[1].isSeparatorItem)
        XCTAssertFalse(menu.items[2].isSeparatorItem)
        XCTAssertTrue(menu.items[3].hasSubmenu)
        XCTAssertEqual(menu.items[3].submenu?.items.count, 1)

        let sel = ActionTagMapper.getSelection(for: menu.items[0].tag)
        XCTAssertEqual(sel?.actionId, act1)

        let fallbackMenu = FinderMenuLayoutBuilder.buildNSMenu(
            title: "FallbackMenu",
            canvasItems: nil,
            actions: allActions,
            mode: .flat,
            isEnabled: { _ in true },
            isFavorite: { _ in false },
            isAvailable: { _ in true }
        )
        XCTAssertFalse(fallbackMenu.items.isEmpty)
    }
}
