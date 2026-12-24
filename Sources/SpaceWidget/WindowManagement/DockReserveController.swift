import AppKit
import ApplicationServices
import Combine

/// Keeps the strip behind the widget bar free while the Dock is always hidden, by
/// shortening windows that reach into it.
///
/// Every trigger leads to one sweep over all on-screen windows. The window server
/// answers that query without contacting apps, so AX is only used for windows that
/// actually intrude, and only on `queue`: an unresponsive app must not block the
/// main thread.
final class DockReserveController {
    /// Values that can only be read on the main thread.
    private struct SweepContext {
        let reason: String
        let fullscreenDisplays: Set<String>
        let excludedPIDs: Set<pid_t>
    }

    private struct SweepResult {
        /// A drag started meanwhile and the sweep has to be repeated.
        var mouseWasDown = false
        /// Earliest time a window skipped only for the attempt limit may be tried again.
        var limitRelease: TimeInterval?
    }

    private static let messagingTimeout: Float = 0.5
    private static let mouseRetryDelay: TimeInterval = 0.2

    private let dockController: DockController
    private let autoHideManager: AutoHideManager
    private let spaceMonitor: SpaceMonitor
    private let ownPID = getpid()
    private var cancellables = Set<AnyCancellable>()

    // Main thread only
    private var isActive = false
    private var lastTrusted: Bool?
    private var isSweeping = false
    private var pendingSweepReason: String?
    private var isMouseRetryPending = false
    private var limitRetry: DispatchWorkItem?

    private let queue = DispatchQueue(label: "com.spacewidget.dockreserve", qos: .userInitiated)
    /// Touched on `queue` only.
    private var memo = DockReserveMemo()

    init(dockController: DockController, autoHideManager: AutoHideManager, spaceEngine: SpaceEngine) {
        self.dockController = dockController
        self.autoHideManager = autoHideManager
        self.spaceMonitor = spaceEngine.spaceMonitor
        observeTriggers()
        updateActivation()
    }

    // MARK: - Activation

    /// Re-evaluate whether the reserve applies. Call when the Dock mode changes.
    func updateActivation() {
        let active = DockReserve.isActive(
            dockMode: dockController.knownMode,
            widgetAutoHide: autoHideManager.isEnabled
        )
        guard active != isActive else { return }
        isActive = active
        ScreenGeometry.reservedBottomInset = active ? DockReserve.height : 0
        swLog("RESERVE", "active=\(active)")
        if active {
            requestSweep(after: 0.5, reason: "activated")
        } else {
            limitRetry?.cancel()
            limitRetry = nil
            queue.async { [weak self] in self?.memo.removeAll() }
        }
    }

    // MARK: - Triggers

    private func observeTriggers() {
        // @Published fires before the value is stored; hop so updateActivation reads the new one.
        autoHideManager.$isEnabled
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateActivation() }
            .store(in: &cancellables)

        // After SpaceLayoutBridge's automatic template (0.3s).
        spaceMonitor.$displaySpaces
            .dropFirst()
            .sink { [weak self] _ in self?.requestSweep(after: 0.5, reason: "space_changed") }
            .store(in: &cancellables)

        let workspace = NSWorkspace.shared.notificationCenter
        // WindowMoveObserver attaches 1.0s after launch and misses windows opened before that.
        sweep(on: NSWorkspace.didLaunchApplicationNotification, from: workspace, after: 1.5, reason: "app_launched")
        sweep(on: NSWorkspace.didActivateApplicationNotification, from: workspace, after: 0.3, reason: "app_activated")
        sweep(on: NSWorkspace.didUnhideApplicationNotification, from: workspace, after: 0.3, reason: "app_unhidden")
        // Let macOS finish moving windows between displays first.
        sweep(on: NSApplication.didChangeScreenParametersNotification, from: .default, after: 1.0, reason: "screens_changed")
    }

    private func sweep(on name: Notification.Name, from center: NotificationCenter, after delay: TimeInterval, reason: String) {
        center.publisher(for: name)
            .sink { [weak self] _ in self?.requestSweep(after: delay, reason: reason) }
            .store(in: &cancellables)
    }

    func requestSweep(after delay: TimeInterval, reason: String) {
        guard isActive else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.startSweep(reason: reason)
        }
    }

    // MARK: - Sweep (main thread)

    private func startSweep(reason: String) {
        guard isActive else { return }

        let trusted = AXIsProcessTrusted()
        if trusted != lastTrusted {
            lastTrusted = trusted
            swLog("RESERVE", "accessibility trusted=\(trusted)")
        }
        guard trusted else { return }

        guard !Self.isLeftMouseDown else {
            retryAfterMouseUp()
            return
        }
        guard !isSweeping else {
            pendingSweepReason = reason
            return
        }
        isSweeping = true

        // An app presenting without the Dock (slideshow) owns its display's bottom edge.
        let options = NSApp.currentSystemPresentationOptions
        var excludedPIDs: Set<pid_t> = []
        if options.contains(.hideDock) || options.contains(.autoHideDock),
           let frontmost = NSWorkspace.shared.frontmostApplication {
            excludedPIDs.insert(frontmost.processIdentifier)
        }
        let context = SweepContext(
            reason: reason,
            fullscreenDisplays: spaceMonitor.fullscreenDisplays,
            excludedPIDs: excludedPIDs
        )
        queue.async { [weak self] in
            guard let self else { return }
            let result = self.performSweep(context)
            DispatchQueue.main.async { [weak self] in
                self?.finishSweep(result)
            }
        }
    }

    private func finishSweep(_ result: SweepResult) {
        isSweeping = false
        if result.mouseWasDown { retryAfterMouseUp() }
        if let release = result.limitRelease { retryAfterLimit(at: release) }
        if let reason = pendingSweepReason {
            pendingSweepReason = nil
            startSweep(reason: reason)
        }
    }

    private func retryAfterMouseUp() {
        guard !isMouseRetryPending else { return }
        isMouseRetryPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.mouseRetryDelay) { [weak self] in
            self?.isMouseRetryPending = false
            self?.startSweep(reason: "mouse_released")
        }
    }

    /// Without this, a window the user kept enlarging would stay in the reserve until
    /// some other event. A newer sweep has seen every window, so its time replaces the old one.
    private func retryAfterLimit(at release: TimeInterval) {
        guard isActive else { return }
        limitRetry?.cancel()
        let retry = DispatchWorkItem { [weak self] in
            self?.limitRetry = nil
            self?.startSweep(reason: "limit_released")
        }
        limitRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, release - Self.now), execute: retry)
    }

    private static var isLeftMouseDown: Bool {
        CGEventSource.buttonState(.combinedSessionState, button: .left)
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Input that can resize a window: a click or drag ending, or a shortcut's modifier key.
    /// Plain typing is left out, or an app undoing the resize while the user types would
    /// be fought over and over.
    private static var lastUserInput: TimeInterval {
        let elapsed = [CGEventType.leftMouseUp, .flagsChanged].map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }
        return now - (elapsed.min() ?? .infinity)
    }

    // MARK: - Sweep (queue)

    private func performSweep(_ context: SweepContext) -> SweepResult {
        var result = SweepResult()
        let displays = Self.activeDisplays()
        memo.updateDisplays(displays)
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return result }
        let windows = DockReservePlanner.parse(windowList: list)

        // Before the early exit: windows outside the reserve clear their reverted mark.
        for window in windows {
            memo.observe(wid: window.id, frame: window.frame)
        }

        let candidates = DockReservePlanner.candidates(
            windows: windows,
            displays: displays,
            excludedDisplays: context.fullscreenDisplays,
            excludedPIDs: context.excludedPIDs,
            ownPID: ownPID,
            inset: DockReserve.height
        )
        guard !candidates.isEmpty else { return result }

        memo.prune(keeping: Set(windows.map(\.id)))
        let now = Self.now
        let lastUserInput = Self.lastUserInput
        var targets: [ReserveWindow] = []
        for window in candidates.map(\.window) {
            if memo.shouldAttempt(wid: window.id, frame: window.frame, now: now, lastUserInput: lastUserInput) {
                targets.append(window)
            } else if let release = memo.limitRelease(
                wid: window.id, frame: window.frame, now: now, lastUserInput: lastUserInput
            ) {
                result.limitRelease = min(release, result.limitRelease ?? release)
            }
        }
        for (pid, appWindows) in Dictionary(grouping: targets, by: \.pid) {
            if correct(appWindows, pid: pid, displays: displays, context: context) {
                result.mouseWasDown = true
                break
            }
        }
        return result
    }

    /// Returns true when it stopped because the mouse button went down.
    private func correct(
        _ windows: [ReserveWindow],
        pid: pid_t,
        displays: [ReserveDisplay],
        context: SweepContext
    ) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        ensureAXEnabled(app)

        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let elements = windowsRef as? [AXUIElement] else {
            for window in windows {
                memo.noteFailure(wid: window.id, now: Self.now)
            }
            return false
        }
        var elementsByID: [CGWindowID: AXUIElement] = [:]
        for element in elements {
            var wid: CGWindowID = 0
            guard _AXUIElementGetWindow(element, &wid) == .success else { continue }
            elementsByID[wid] = element
        }

        for window in windows {
            guard let element = elementsByID[window.id] else { continue }
            AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
            if correct(window, element: element, displays: displays, context: context) {
                return true
            }
        }
        return false
    }

    /// Returns true when it stopped because the mouse button went down.
    private func correct(
        _ window: ReserveWindow,
        element: AXUIElement,
        displays: [ReserveDisplay],
        context: SweepContext
    ) -> Bool {
        guard let state = Self.readState(of: element) else {
            memo.noteFailure(wid: window.id, now: Self.now)
            return false
        }

        let height: CGFloat
        switch DockReservePlanner.decision(
            state: state,
            displays: displays,
            excludedDisplays: context.fullscreenDisplays,
            inset: DockReserve.height
        ) {
        case .skip(let reason):
            memo.recordSkip(wid: window.id, frame: state.frame, reason: reason, now: Self.now)
            return false
        case .shrink(let target):
            height = target
        }

        var size = CGSize(width: state.frame.width, height: height)
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        guard !Self.isLeftMouseDown else { return true }
        // Taken before the write, so input during a slow reply counts as after the attempt.
        let writeStarted = Self.now
        let status = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)

        let after = Self.readFrame(of: element)
        // A timed-out write that changed nothing says nothing about the window; keep it retryable.
        if let after, !(status == .cannotComplete && after == state.frame) {
            memo.record(wid: window.id, before: state.frame, after: after, now: writeStarted)
        } else {
            memo.noteFailure(wid: window.id, now: Self.now)
        }

        let result: String
        if let after, after.height <= height + DockReserve.tolerance {
            result = "ok"
        } else {
            result = status == .success && after != nil ? "clamped" : "failed"
        }
        let display = DockReservePlanner.display(for: state.frame, in: displays)?.id ?? "none"
        let resulting = after.map { "\($0.height)" } ?? "unknown"
        swLog("RESERVE", "shrink wid=\(window.id) pid=\(window.pid) display=\(display) h=\(state.frame.height)->\(height)->\(resulting) result=\(result) reason=\(context.reason)")
        return false
    }

    // MARK: - System queries (queue)

    private static func activeDisplays() -> [ReserveDisplay] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).compactMap { id in
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(id),
                  let uuidString = CFUUIDCreateString(nil, uuid.takeRetainedValue()) as String?
            else { return nil }
            return ReserveDisplay(id: uuidString, frame: CGDisplayBounds(id))
        }
    }

    /// Nil when the app did not answer or the window is gone. An attribute the window
    /// simply lacks is not a failure: only a real answer may lead to a lasting
    /// "not a target" record.
    private static func readState(of element: AXUIElement) -> ReserveWindowState? {
        var subrole: CFTypeRef?
        var minimized: CFTypeRef?
        var fullscreen: CFTypeRef?
        guard readOptional(kAXSubroleAttribute, of: element, into: &subrole),
              readOptional(kAXMinimizedAttribute, of: element, into: &minimized),
              readOptional("AXFullScreen", of: element, into: &fullscreen),
              let frame = readFrame(of: element) else { return nil }

        var settable: DarwinBoolean = false
        let status = AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable)
        guard status == .success || isMissing(status) else { return nil }

        return ReserveWindowState(
            subrole: subrole as? String,
            minimized: minimized as? Bool ?? false,
            fullscreen: fullscreen as? Bool ?? false,
            sizeSettable: status == .success && settable.boolValue,
            frame: frame
        )
    }

    private static func readOptional(_ attribute: String, of element: AXUIElement, into value: inout CFTypeRef?) -> Bool {
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return status == .success || isMissing(status)
    }

    private static func isMissing(_ status: AXError) -> Bool {
        status == .noValue || status == .attributeUnsupported
    }

    private static func readFrame(of element: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let position = readValue(kAXPositionAttribute, of: element),
              AXValueGetValue(position, .cgPoint, &origin),
              let extent = readValue(kAXSizeAttribute, of: element),
              AXValueGetValue(extent, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func readValue(_ attribute: String, of element: AXUIElement) -> AXValue? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        return (ref as! AXValue)
    }
}
