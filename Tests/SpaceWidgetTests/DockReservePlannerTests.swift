import CoreGraphics
import XCTest
@testable import SpaceWidget

final class DockReservePlannerTests: XCTestCase {
    private let main = ReserveDisplay(id: "main", frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    private let above = ReserveDisplay(id: "above", frame: CGRect(x: 0, y: -1080, width: 1920, height: 1080))
    private let left = ReserveDisplay(id: "left", frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080))
    private let ownPID: pid_t = 300

    // MARK: - Reserve

    func testReserveHeight() {
        XCTAssertEqual(DockReserve.height, 57)
    }

    func testActiveOnlyWhenDockAlwaysHiddenAndWidgetAlwaysShown() {
        XCTAssertTrue(DockReserve.isActive(dockMode: .alwaysHide, widgetAutoHide: false))
        XCTAssertFalse(DockReserve.isActive(dockMode: .alwaysHide, widgetAutoHide: true))
        for mode in [DockMode.autoHide, .alwaysShow] {
            XCTAssertFalse(DockReserve.isActive(dockMode: mode, widgetAutoHide: false))
            XCTAssertFalse(DockReserve.isActive(dockMode: mode, widgetAutoHide: true))
        }
    }

    // MARK: - Target height

    func testWindowTouchingBottomShrinksToReserveTop() {
        // 843 - 25
        XCTAssertEqual(target(x: 0, top: 25, width: 1440, bottom: 900), 818)
    }

    func testBottomEdgeInsideReserveShrinks() {
        XCTAssertEqual(target(x: 100, top: 200, width: 800, bottom: 870), 643)
        XCTAssertEqual(target(x: 100, top: 200, width: 800, bottom: 844.5), 643)
    }

    func testBottomEdgeAboveReserveOrWithinToleranceIsLeftAlone() {
        for bottom in [600, 843, 843.5] as [CGFloat] {
            XCTAssertNil(target(x: 100, top: 200, width: 800, bottom: bottom))
        }
    }

    func testWindowHangingOffBottomIsLeftAlone() {
        XCTAssertNil(target(x: 100, top: 200, width: 800, bottom: 950))
    }

    func testWindowThatWouldBecomeTooShortIsLeftAlone() {
        XCTAssertNil(target(x: 100, top: 744, width: 800, bottom: 900))
        XCTAssertEqual(target(x: 100, top: 743, width: 800, bottom: 900), 100)
    }

    func testDisplayAboveMainUsesNegativeCoordinates() {
        // Reserve top is -57; -57 - (-1055)
        XCTAssertEqual(target(x: 0, top: -1055, width: 1920, bottom: 0, displays: [main, above]), 998)
    }

    func testSideBySideDisplaysUseTheirOwnBottom() {
        let displays = [main, left]
        XCTAssertEqual(target(x: -1900, top: 100, width: 800, bottom: 1080, displays: displays), 923)
        // Inside the main display's strip range but well above the left display's bottom.
        XCTAssertNil(target(x: -1900, top: 100, width: 800, bottom: 900, displays: displays))
        XCTAssertEqual(target(x: 100, top: 100, width: 800, bottom: 900, displays: displays), 743)
    }

    func testSpanningWindowUsesDisplayWithLargerOverlap() {
        let displays = [main, left]
        // 700pt on main, 100pt on left
        XCTAssertEqual(target(x: -100, top: 100, width: 800, bottom: 900, displays: displays), 743)
        // 100pt on main, 700pt on left
        XCTAssertNil(target(x: -700, top: 100, width: 800, bottom: 900, displays: displays))
    }

    func testWindowOutsideEveryDisplayIsLeftAlone() {
        XCTAssertNil(target(x: 5000, top: 100, width: 800, bottom: 900))
    }

    // MARK: - Candidates

    func testParseReadsWindowListAndSkipsIncompleteEntries() {
        // The window server returns CFNumbers, which bridge to NSNumber.
        let list: [[String: Any]] = [
            [
                kCGWindowNumber as String: NSNumber(value: 7),
                kCGWindowOwnerPID as String: NSNumber(value: 100),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 0.5),
                kCGWindowBounds as String: [
                    "X": NSNumber(value: 10), "Y": NSNumber(value: -20),
                    "Width": NSNumber(value: 300), "Height": NSNumber(value: 400)
                ]
            ],
            [
                kCGWindowNumber as String: NSNumber(value: 8),
                kCGWindowOwnerPID as String: NSNumber(value: 100),
                kCGWindowLayer as String: NSNumber(value: 0)
            ]
        ]
        XCTAssertEqual(DockReservePlanner.parse(windowList: list), [
            ReserveWindow(id: 7, pid: 100, frame: CGRect(x: 10, y: -20, width: 300, height: 400), layer: 0, alpha: 0.5)
        ])
    }

    func testCandidatesKeepOnlyOrdinaryWindowsOfOtherApps() {
        let bottomOfMain = CGRect(x: 0, y: 100, width: 800, height: 800)
        let bottomOfAbove = CGRect(x: 0, y: -900, width: 800, height: 900)
        let result = DockReservePlanner.candidates(
            windows: [
                ReserveWindow(id: 1, pid: 100, frame: bottomOfMain, layer: 0, alpha: 1),
                ReserveWindow(id: 2, pid: 100, frame: bottomOfAbove, layer: 0, alpha: 1),
                ReserveWindow(id: 3, pid: 200, frame: bottomOfMain, layer: 0, alpha: 1),
                ReserveWindow(id: 4, pid: ownPID, frame: bottomOfMain, layer: 0, alpha: 1),
                ReserveWindow(id: 5, pid: 100, frame: bottomOfMain, layer: 3, alpha: 1),
                ReserveWindow(id: 6, pid: 100, frame: bottomOfMain, layer: 0, alpha: 0.1),
                ReserveWindow(id: 7, pid: 100, frame: CGRect(x: 0, y: 100, width: 800, height: 500), layer: 0, alpha: 1)
            ],
            displays: [main, above],
            excludedDisplays: ["above"],
            excludedPIDs: [200],
            ownPID: ownPID,
            inset: 57
        )
        XCTAssertEqual(result.map(\.window.id), [1])
        XCTAssertEqual(result.map(\.height), [743])
    }

    // MARK: - AX state

    func testStandardWindowInReserveShrinks() {
        XCTAssertEqual(decide { _ in }, .shrink(height: 743))
    }

    func testIneligibleStatesAreSkipped() {
        XCTAssertEqual(decide { $0.subrole = "AXDialog" }, .skip(.notStandardWindow))
        XCTAssertEqual(decide { $0.subrole = nil }, .skip(.notStandardWindow))
        XCTAssertEqual(decide { $0.minimized = true }, .skip(.minimized))
        XCTAssertEqual(decide { $0.fullscreen = true }, .skip(.fullscreen))
        XCTAssertEqual(decide { $0.sizeSettable = false }, .skip(.notResizable))
        XCTAssertEqual(decide { $0.frame.size.height = 500 }, .skip(.outsideReserve))
    }

    func testTemporaryReasonWinsOverLastingOne() {
        XCTAssertEqual(decide { $0.fullscreen = true; $0.sizeSettable = false }, .skip(.fullscreen))
        XCTAssertEqual(decide { $0.minimized = true; $0.subrole = "AXDialog" }, .skip(.minimized))
    }

    // MARK: - Memo

    private let before = CGRect(x: 0, y: 25, width: 1440, height: 875)
    private let after = CGRect(x: 0, y: 25, width: 1440, height: 818)
    private let other = CGRect(x: 50, y: 25, width: 1000, height: 875)

    func testFirstSightingIsAttempted() {
        var memo = DockReserveMemo()
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: before, now: 0))
    }

    func testFrameLeftByLastAttemptIsNotRetried() {
        var memo = shrunkMemo()
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: after, now: 100))
    }

    func testWindowThatDidNotShrinkIsNotRetriedAtSameFrame() {
        var memo = DockReserveMemo()
        memo.record(wid: 1, before: before, after: before, now: 0)
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 1))
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 100))
    }

    func testRevertedWindowStaysSkippedUntilFrameChanges() {
        var memo = shrunkMemo()
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 1))
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 100))
        // The user shrank it out of the reserve, then maximized it again.
        memo.observe(wid: 1, frame: CGRect(x: 0, y: 25, width: 1440, height: 400))
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: before, now: 110))
    }

    func testObservingSameFrameKeepsRevertedMark() {
        var memo = shrunkMemo()
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 1))
        memo.observe(wid: 1, frame: before)
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 100))
    }

    func testObservingPreviousFrameDoesNotMarkRevert() {
        var memo = shrunkMemo()
        memo.observe(wid: 1, frame: before)
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: before, now: 3))
    }

    func testRemaximizedWindowIsAttemptedAgain() {
        var memo = shrunkMemo()
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: after, now: 0.3))
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: before, now: 2.1))
        memo.record(wid: 1, before: before, after: after, now: 2.1)
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: before, now: 20))
    }

    func testRemaximizedByUserWithinTwoSecondsIsAttempted() {
        var memo = shrunkMemo()
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: before, now: 1.5, lastUserInput: 1.3))
    }

    func testInputBeforeAttemptDoesNotExcuseRevert() {
        var memo = DockReserveMemo()
        memo.record(wid: 1, before: before, after: after, now: 10)
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 11.5, lastUserInput: 9.8))
    }

    func testLaterInputDoesNotClearRevertedMark() {
        var memo = shrunkMemo()
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 1))
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 1.8, lastUserInput: 1.5))
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 100, lastUserInput: 99))
    }

    func testLateShrinkThenRemaximizeIsAttempted() {
        var memo = unshrunkMemo()
        memo.observe(wid: 1, frame: after)
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: before, now: 3))
    }

    func testLateShrinkUndoneWithinTwoSecondsIsRevert() {
        var memo = unshrunkMemo()
        memo.observe(wid: 1, frame: after)
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 1.5))
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 100))
    }

    func testLateShrinkStoppingInsideReserveIsNotRetried() {
        var memo = unshrunkMemo()
        // Bottom at 870, still inside the reserve
        let partial = CGRect(x: 0, y: 25, width: 1440, height: 845)
        memo.observe(wid: 1, frame: partial)
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: partial, now: 0.5))
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: partial, now: 100))
    }

    func testMovingUnshrunkWindowIsAttempted() {
        var memo = unshrunkMemo()
        // Shorter as well, so only the changed position tells it from a late shrink.
        let moved = CGRect(x: 0, y: 100, width: 1440, height: 800)
        memo.observe(wid: 1, frame: moved)
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: moved, now: 1))
        // The record itself is unchanged: back at `before` it is still known not to shrink.
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 100))
    }

    func testTemporarySkipIsNotRemembered() {
        for reason in [ReserveSkipReason.minimized, .fullscreen, .outsideReserve] {
            var memo = DockReserveMemo()
            memo.recordSkip(wid: 1, frame: before, reason: reason, now: 0)
            XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: before, now: 0.1))
        }
    }

    func testLastingSkipIsRememberedForThatFrame() {
        for reason in [ReserveSkipReason.notStandardWindow, .notResizable] {
            var memo = DockReserveMemo()
            memo.recordSkip(wid: 1, frame: before, reason: reason, now: 0)
            XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 100))
            XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: other, now: 100))
        }
    }

    func testFramesWithinOnePointAreTheSame() {
        var memo = shrunkMemo()
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: after.offsetBy(dx: 1, dy: -1), now: 100))
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: after.offsetBy(dx: 1.5, dy: 0), now: 100))
    }

    func testDifferentFrameIsAttempted() {
        var memo = shrunkMemo()
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: other, now: 0.5))
    }

    func testFourthAttemptWithinTenSecondsIsBlocked() {
        var memo = DockReserveMemo()
        memo.noteFailure(wid: 1, now: 0)
        memo.noteFailure(wid: 1, now: 1)
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: before, now: 2))
        memo.record(wid: 1, before: before, after: after, now: 2)
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: other, now: 9.9))
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: other, now: 10))
    }

    func testLimitReleaseIsTenSecondsAfterOldestCountedAttempt() {
        var memo = DockReserveMemo()
        for time in [1, 3, 4] as [TimeInterval] {
            memo.record(wid: 1, before: before, after: after, now: time)
        }
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 5, lastUserInput: 4.8))
        XCTAssertEqual(memo.limitRelease(wid: 1, frame: before, now: 5, lastUserInput: 4.8), 11)
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: before, now: 11, lastUserInput: 4.8))
        XCTAssertNil(memo.limitRelease(wid: 1, frame: before, now: 11, lastUserInput: 4.8))
    }

    func testNoLimitReleaseWithoutUserInputSinceLastAttempt() {
        // An app that slowly undoes each resize: the last attempt was at 6.
        var memo = DockReserveMemo()
        for time in [0, 3, 6] as [TimeInterval] {
            memo.record(wid: 1, before: before, after: after, now: time)
        }
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: before, now: 9, lastUserInput: 5.5))
        XCTAssertNil(memo.limitRelease(wid: 1, frame: before, now: 9, lastUserInput: 5.5))
        XCTAssertEqual(memo.limitRelease(wid: 1, frame: before, now: 9, lastUserInput: 6.5), 10)
    }

    func testNoLimitReleaseWhenSkippedForAnotherReason() {
        // Each memo is at the attempt limit as well.
        var reverted = DockReserveMemo()
        var unshrunk = DockReserveMemo()
        for time in [1, 3, 4] as [TimeInterval] {
            reverted.record(wid: 1, before: before, after: after, now: time)
            unshrunk.record(wid: 1, before: before, after: before, now: time)
        }
        XCTAssertFalse(reverted.shouldAttempt(wid: 1, frame: after, now: 5))
        XCTAssertNil(reverted.limitRelease(wid: 1, frame: after, now: 5, lastUserInput: 4.8))
        XCTAssertFalse(reverted.shouldAttempt(wid: 1, frame: before, now: 5))
        XCTAssertNil(reverted.limitRelease(wid: 1, frame: before, now: 5, lastUserInput: 4.8))
        XCTAssertFalse(unshrunk.shouldAttempt(wid: 1, frame: before, now: 5))
        XCTAssertNil(unshrunk.limitRelease(wid: 1, frame: before, now: 5, lastUserInput: 4.8))
    }

    func testNoLimitReleaseBelowLimit() {
        let memo = shrunkMemo()
        XCTAssertNil(memo.limitRelease(wid: 1, frame: other, now: 1, lastUserInput: 0.5))
        XCTAssertNil(memo.limitRelease(wid: 2, frame: other, now: 1, lastUserInput: 0.5))
    }

    func testFailureDoesNotExtendRevertDetection() {
        var memo = shrunkMemo()
        memo.noteFailure(wid: 1, now: 3)
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: before, now: 4))
    }

    func testPruneAndRemoveAllForgetWindows() {
        var memo = DockReserveMemo()
        memo.record(wid: 1, before: before, after: before, now: 0)
        memo.record(wid: 2, before: before, after: before, now: 0)
        memo.prune(keeping: [2])
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: before, now: 1))
        XCTAssertFalse(memo.shouldAttempt(wid: 2, frame: before, now: 1))
        memo.removeAll()
        XCTAssertTrue(memo.shouldAttempt(wid: 2, frame: before, now: 1))
    }

    func testDisplayChangeForgetsWindows() {
        var memo = DockReserveMemo()
        memo.updateDisplays([main])
        memo.record(wid: 1, before: before, after: after, now: 0)
        memo.updateDisplays([main])
        XCTAssertFalse(memo.shouldAttempt(wid: 1, frame: after, now: 100))
        let shorter = ReserveDisplay(id: "main", frame: CGRect(x: 0, y: 0, width: 1440, height: 864))
        memo.updateDisplays([shorter])
        XCTAssertTrue(memo.shouldAttempt(wid: 1, frame: after, now: 100))
    }

    // MARK: - Helpers

    /// Window 1 was shrunk from `before` to `after` at time 0.
    private func shrunkMemo() -> DockReserveMemo {
        var memo = DockReserveMemo()
        memo.record(wid: 1, before: before, after: after, now: 0)
        return memo
    }

    /// Window 1 still had its old frame right after the attempt at time 0.
    private func unshrunkMemo() -> DockReserveMemo {
        var memo = DockReserveMemo()
        memo.record(wid: 1, before: before, after: before, now: 0)
        return memo
    }

    private func target(
        x: CGFloat,
        top: CGFloat,
        width: CGFloat,
        bottom: CGFloat,
        displays: [ReserveDisplay]? = nil
    ) -> CGFloat? {
        DockReservePlanner.targetHeight(
            for: CGRect(x: x, y: top, width: width, height: bottom - top),
            displays: displays ?? [main],
            excludedDisplays: [],
            inset: 57
        )
    }

    private func decide(_ change: (inout ReserveWindowState) -> Void) -> ReserveDecision {
        var state = ReserveWindowState(
            subrole: "AXStandardWindow",
            minimized: false,
            fullscreen: false,
            sizeSettable: true,
            frame: CGRect(x: 0, y: 100, width: 800, height: 800)
        )
        change(&state)
        return DockReservePlanner.decision(state: state, displays: [main], excludedDisplays: [], inset: 57)
    }
}

private extension DockReserveMemo {
    /// No user input since any recorded attempt.
    mutating func shouldAttempt(wid: CGWindowID, frame: CGRect, now: TimeInterval) -> Bool {
        shouldAttempt(wid: wid, frame: frame, now: now, lastUserInput: -.infinity)
    }
}
