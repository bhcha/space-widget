import CoreGraphics
import XCTest
@testable import SpaceWidget

final class ScreenGeometryTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    // MARK: - Cocoa to AX conversion (primary display 900pt high)

    func testConvertsPrimaryDisplay() {
        XCTAssertEqual(convert(CGRect(x: 0, y: 0, width: 1440, height: 900)),
                       CGRect(x: 0, y: 0, width: 1440, height: 900))
    }

    func testConvertsDisplayAbovePrimary() {
        XCTAssertEqual(convert(CGRect(x: 0, y: 900, width: 1920, height: 1080)),
                       CGRect(x: 0, y: -1080, width: 1920, height: 1080))
    }

    func testConvertsDisplayLeftOfPrimary() {
        XCTAssertEqual(convert(CGRect(x: -1920, y: -180, width: 1920, height: 1080)),
                       CGRect(x: -1920, y: 0, width: 1920, height: 1080))
    }

    // MARK: - Usable frame

    func testNoInsetKeepsVisibleFrame() {
        let visible = CGRect(x: 0, y: 25, width: 1440, height: 875)
        XCTAssertEqual(ScreenGeometry.usableFrame(visible: visible, screen: screen, bottomInset: 0), visible)
    }

    func testInsetCutsBottomWhenDockIsAbsent() {
        let visible = CGRect(x: 0, y: 25, width: 1440, height: 875)
        XCTAssertEqual(ScreenGeometry.usableFrame(visible: visible, screen: screen, bottomInset: 57),
                       CGRect(x: 0, y: 25, width: 1440, height: 818))
    }

    func testVisibleDockAlreadyLeavesMoreThanInset() {
        // Bottom at 900 - 83
        let visible = CGRect(x: 0, y: 25, width: 1440, height: 792)
        XCTAssertEqual(ScreenGeometry.usableFrame(visible: visible, screen: screen, bottomInset: 57), visible)
    }

    func testInsetOnDisplayAbovePrimary() {
        let above = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        XCTAssertEqual(
            ScreenGeometry.usableFrame(
                visible: CGRect(x: 0, y: -1055, width: 1920, height: 1055), screen: above, bottomInset: 57
            ),
            CGRect(x: 0, y: -1055, width: 1920, height: 998)
        )
        // Bottom at -83
        let withDock = CGRect(x: 0, y: -1055, width: 1920, height: 972)
        XCTAssertEqual(ScreenGeometry.usableFrame(visible: withDock, screen: above, bottomInset: 57), withDock)
    }

    // MARK: - Placement and correction agree

    func testPlacedWindowsEndAtReserveTopAndAreNotCorrectedAgain() {
        let usable = ScreenGeometry.usableFrame(
            visible: CGRect(x: 0, y: 25, width: 1440, height: 875), screen: screen, bottomInset: 57
        )
        let params = CalculationParams(
            windowFrame: CGRect(x: 10, y: 50, width: 400, height: 300), screenFrame: usable
        )
        let placed = [
            HalfCalculation().calculate(params, action: .leftHalf).rect,
            HalfCalculation().calculate(params, action: .rightHalf).rect,
            MaximizeCalculation().calculate(params, action: .maximize).rect
        ]
        for rect in placed {
            XCTAssertEqual(rect.maxY, 843)
            XCTAssertNil(DockReservePlanner.targetHeight(
                for: rect,
                displays: [ReserveDisplay(id: "main", frame: screen)],
                excludedDisplays: [],
                inset: 57
            ))
        }
    }

    private func convert(_ rect: CGRect) -> CGRect {
        ScreenGeometry.convertToAXCoordinates(rect, primaryHeight: 900)
    }
}
