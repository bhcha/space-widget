import XCTest
@testable import SpaceWidget

/// Uses only the static function: creating a DockController runs `defaults`.
final class DockModeTests: XCTestCase {
    func testDockIsAlwaysShownWithoutAutoHide() {
        XCTAssertEqual(DockController.mode(autoHide: false, delay: nil), .alwaysShow)
        XCTAssertEqual(DockController.mode(autoHide: false, delay: 1_000_000), .alwaysShow)
    }

    func testAutoHideWithOrdinaryDelay() {
        XCTAssertEqual(DockController.mode(autoHide: true, delay: nil), .autoHide)
        XCTAssertEqual(DockController.mode(autoHide: true, delay: 0), .autoHide)
        XCTAssertEqual(DockController.mode(autoHide: true, delay: 999), .autoHide)
    }

    func testAutoHideWithLargeDelayIsAlwaysHidden() {
        XCTAssertEqual(DockController.mode(autoHide: true, delay: 1_000_000), .alwaysHide)
    }
}
