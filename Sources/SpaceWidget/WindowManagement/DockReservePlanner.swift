import CoreGraphics
import Foundation

/// Bottom strip kept free for the widget bar while the Dock is always hidden.
enum DockReserve {
    /// Distance from the bottom of each display: the bar plus equal padding below and above it.
    static let height: CGFloat = SpaceBarConstants.barHeight + 2 * SpaceBarConstants.bottomPadding
    /// Windows that would end up shorter than this are left alone.
    static let minimumResultHeight: CGFloat = 100
    static let tolerance: CGFloat = 1

    static func isActive(dockMode: DockMode, widgetAutoHide: Bool) -> Bool {
        dockMode == .alwaysHide && !widgetAutoHide
    }
}

// All frames here use global top-left-origin coordinates, shared by
// CGDisplayBounds, kCGWindowBounds and the AX API.

struct ReserveDisplay: Equatable {
    let id: String
    let frame: CGRect
}

struct ReserveWindow: Equatable {
    let id: CGWindowID
    let pid: pid_t
    let frame: CGRect
    let layer: Int
    let alpha: Double
}

struct ReserveWindowState {
    var subrole: String?
    var minimized: Bool
    var fullscreen: Bool
    var sizeSettable: Bool
    var frame: CGRect
}

enum ReserveSkipReason: Equatable {
    case minimized
    case fullscreen
    case outsideReserve
    case notStandardWindow
    case notResizable

    /// Only lasting reasons may be remembered; remembering a temporary one would
    /// leave the window uncorrected after that state ends at the same frame.
    var isPermanent: Bool {
        switch self {
        case .notStandardWindow, .notResizable: return true
        case .minimized, .fullscreen, .outsideReserve: return false
        }
    }
}

enum ReserveDecision: Equatable {
    case skip(ReserveSkipReason)
    case shrink(height: CGFloat)
}

enum DockReservePlanner {
    static func parse(windowList: [[String: Any]]) -> [ReserveWindow] {
        windowList.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"],
                  let width = bounds["Width"], let height = bounds["Height"]
            else { return nil }
            return ReserveWindow(
                id: id,
                pid: pid,
                frame: CGRect(x: x, y: y, width: width, height: height),
                layer: layer,
                alpha: info[kCGWindowAlpha as String] as? Double ?? 1.0
            )
        }
    }

    /// The display showing the largest part of the frame.
    static func display(for frame: CGRect, in displays: [ReserveDisplay]) -> ReserveDisplay? {
        var best: ReserveDisplay?
        var bestArea: CGFloat = 0
        for display in displays {
            let overlap = display.frame.intersection(frame)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > bestArea {
                bestArea = area
                best = display
            }
        }
        return best
    }

    /// Height that lifts the frame's bottom edge out of the reserve, or nil when
    /// the frame should be left alone.
    static func targetHeight(
        for frame: CGRect,
        displays: [ReserveDisplay],
        excludedDisplays: Set<String>,
        inset: CGFloat
    ) -> CGFloat? {
        guard let display = display(for: frame, in: displays),
              !excludedDisplays.contains(display.id) else { return nil }
        let reserveTop = display.frame.maxY - inset
        guard frame.maxY > reserveTop + DockReserve.tolerance,
              // Hanging off the bottom means the user pushed it there on purpose.
              frame.maxY <= display.frame.maxY + DockReserve.tolerance else { return nil }
        let height = reserveTop - frame.minY
        return height >= DockReserve.minimumResultHeight ? height : nil
    }

    static func candidates(
        windows: [ReserveWindow],
        displays: [ReserveDisplay],
        excludedDisplays: Set<String>,
        excludedPIDs: Set<pid_t>,
        ownPID: pid_t,
        inset: CGFloat
    ) -> [(window: ReserveWindow, height: CGFloat)] {
        windows.compactMap { window in
            guard window.layer == 0,
                  window.pid != ownPID,
                  !excludedPIDs.contains(window.pid),
                  window.alpha > 0.1,
                  let height = targetHeight(
                      for: window.frame,
                      displays: displays,
                      excludedDisplays: excludedDisplays,
                      inset: inset
                  )
            else { return nil }
            return (window: window, height: height)
        }
    }

    static func decision(
        state: ReserveWindowState,
        displays: [ReserveDisplay],
        excludedDisplays: Set<String>,
        inset: CGFloat
    ) -> ReserveDecision {
        // Temporary reasons come first: a fullscreen or minimized window can also
        // report a different subrole or a fixed size until that state ends.
        if state.minimized { return .skip(.minimized) }
        if state.fullscreen { return .skip(.fullscreen) }
        guard let height = targetHeight(
            for: state.frame,
            displays: displays,
            excludedDisplays: excludedDisplays,
            inset: inset
        ) else { return .skip(.outsideReserve) }
        guard state.subrole == "AXStandardWindow" else { return .skip(.notStandardWindow) }
        guard state.sizeSettable else { return .skip(.notResizable) }
        return .shrink(height: height)
    }
}

/// Per-window history that stops repeated corrections when an app refuses or
/// undoes a resize. All times are seconds on one monotonic clock.
struct DockReserveMemo {
    static let revertWindow: TimeInterval = 2
    static let attemptWindow: TimeInterval = 10
    static let maxAttempts = 3

    private struct Outcome {
        let before: CGRect
        var after: CGRect
        let time: TimeInterval
        var reverted = false
    }

    private struct Entry {
        var outcome: Outcome?
        var attempts: [TimeInterval] = []
    }

    private var entries: [CGWindowID: Entry] = [:]
    private var displays: [ReserveDisplay] = []

    /// Call only with frames that are correction candidates: seeing `before` again
    /// soon after a successful shrink marks the window as reverted by its app, unless
    /// the user acted since that attempt and may have enlarged the window again.
    mutating func shouldAttempt(
        wid: CGWindowID,
        frame: CGRect,
        now: TimeInterval,
        lastUserInput: TimeInterval
    ) -> Bool {
        observe(wid: wid, frame: frame)
        guard let entry = entries[wid] else { return true }

        if let outcome = entry.outcome {
            if Self.isSettled(frame, outcome) { return false }
            if Self.matches(frame, outcome.before),
               now - outcome.time <= Self.revertWindow,
               lastUserInput <= outcome.time {
                entries[wid]?.outcome?.reverted = true
                return false
            }
        }
        return Self.limitRelease(of: entry, now: now) == nil
    }

    /// When the attempt limit stops holding this window back, or nil when the limit is
    /// not the only reason to skip it. Also nil without user input since the last attempt:
    /// retrying then would endlessly fight an app that slowly undoes each resize.
    /// Ask after `shouldAttempt` has refused the frame.
    func limitRelease(
        wid: CGWindowID,
        frame: CGRect,
        now: TimeInterval,
        lastUserInput: TimeInterval
    ) -> TimeInterval? {
        guard let entry = entries[wid], let lastAttempt = entry.attempts.last,
              lastUserInput > lastAttempt else { return nil }
        if let outcome = entry.outcome, Self.isSettled(frame, outcome) { return nil }
        return Self.limitRelease(of: entry, now: now)
    }

    /// Feed it every on-screen frame, including those outside the reserve. Clears the
    /// reverted mark once the window is seen at any other frame, and completes a record
    /// whose shrink the app applied only after we had read the frame back.
    mutating func observe(wid: CGWindowID, frame: CGRect) {
        guard var outcome = entries[wid]?.outcome, !Self.matches(frame, outcome.before) else { return }
        outcome.reverted = false
        if Self.matches(outcome.after, outcome.before), Self.isShortened(frame, from: outcome.before) {
            // Keep the time, so an app undoing the late shrink still counts as a revert.
            outcome.after = frame
        }
        entries[wid]?.outcome = outcome
    }

    mutating func record(wid: CGWindowID, before: CGRect, after: CGRect, now: TimeInterval) {
        addAttempt(wid: wid, now: now)
        entries[wid]?.outcome = Outcome(before: before, after: after, time: now)
    }

    /// Remembers the frame as "not a target" for lasting reasons only.
    mutating func recordSkip(wid: CGWindowID, frame: CGRect, reason: ReserveSkipReason, now: TimeInterval) {
        guard reason.isPermanent else { return }
        record(wid: wid, before: frame, after: frame, now: now)
    }

    /// The app did not answer: counts toward the attempt limit only.
    mutating func noteFailure(wid: CGWindowID, now: TimeInterval) {
        addAttempt(wid: wid, now: now)
    }

    mutating func prune(keeping ids: Set<CGWindowID>) {
        entries = entries.filter { ids.contains($0.key) }
    }

    mutating func removeAll() {
        entries.removeAll()
    }

    /// The same frame can reach into the reserve once the display layout changes.
    mutating func updateDisplays(_ displays: [ReserveDisplay]) {
        guard displays != self.displays else { return }
        self.displays = displays
        removeAll()
    }

    private mutating func addAttempt(wid: CGWindowID, now: TimeInterval) {
        var entry = entries[wid] ?? Entry()
        entry.attempts.removeAll { now - $0 >= Self.attemptWindow }
        entry.attempts.append(now)
        entries[wid] = entry
    }

    private static func limitRelease(of entry: Entry, now: TimeInterval) -> TimeInterval? {
        let recent = entry.attempts.filter { now - $0 < attemptWindow }
        guard recent.count >= maxAttempts else { return nil }
        return recent[recent.count - maxAttempts] + attemptWindow
    }

    /// Another attempt at this frame would only repeat the last result.
    private static func isSettled(_ frame: CGRect, _ outcome: Outcome) -> Bool {
        matches(frame, outcome.after) || (outcome.reverted && matches(frame, outcome.before))
    }

    /// Same position and width, only the height is smaller.
    private static func isShortened(_ frame: CGRect, from before: CGRect) -> Bool {
        let tolerance = DockReserve.tolerance
        return abs(frame.minX - before.minX) <= tolerance
            && abs(frame.minY - before.minY) <= tolerance
            && abs(frame.width - before.width) <= tolerance
            && before.height - frame.height > tolerance
    }

    private static func matches(_ a: CGRect, _ b: CGRect) -> Bool {
        let tolerance = DockReserve.tolerance
        return abs(a.minX - b.minX) <= tolerance
            && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance
            && abs(a.height - b.height) <= tolerance
    }
}
