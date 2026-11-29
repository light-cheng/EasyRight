import XCTest
@testable import EasyRightCore

final class ContainerScopeVerificationTest: XCTestCase {
    func testContainerScopeActionAvailability() {
        let terminalAction = TerminalOpenAction(type: .terminal)
        let testContainerURL = URL(fileURLWithPath: "/tmp")

        XCTAssertTrue(terminalAction.isAvailable(for: [testContainerURL], isContainer: true))
        XCTAssertTrue(terminalAction.isAvailable(for: [], isContainer: true))

        let copyPathAction = FileManageAction(type: .copyPath)
        XCTAssertTrue(copyPathAction.isAvailable(for: [testContainerURL], isContainer: true))

        let cutAction = FileManageAction(type: .cut)
        XCTAssertFalse(cutAction.isAvailable(for: [testContainerURL], isContainer: true))

        let shellCopyAction = PathCopyAction(kind: .shellEscaped)
        XCTAssertTrue(shellCopyAction.isAvailable(for: [testContainerURL], isContainer: true))
    }
}
