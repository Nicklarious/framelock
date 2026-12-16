import AppKit
import CoreGraphics
import Foundation

/// Fn / Globe. Fires on a tap (press + release with no other key), so
/// Fn+brightness / Fn+volume chords do not release the limiter. A bare
/// Fn press still always gets you out, even when another app is focused.
enum HaltFn {
    static let keyCode: Int64 = 63
    static let label = "Fn"
}

final class HotkeyMonitor: @unchecked Sendable {
    var onFnStop: (() -> Void)?

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var fnWasDown = false
    private var chorded = false
    private var useHIDTap = false
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var livenessTimer: Timer?
    private var lastTapEvent: CFTimeInterval = 0
    private var lastNSEvent: CFTimeInterval = 0
    private var lastRebuild: CFTimeInterval = 0
    private var lastStop: CFTimeInterval = 0
    private var silentDeaths = 0

    /// True only when the session tap exists and is enabled. `isTrusted()`
    /// can be true before this is, so callers must retry `start()`.
    var isActive: Bool {
        guard let tap else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    @discardableResult
    func start() -> Bool {
        installLocalMonitor()
        if isActive {
            installGlobalMonitor()
            startLivenessTimer()
            return true
        }
        stopTapOnly()
        installGlobalMonitor()

        let mask =
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.tapDisabledByTimeout.rawValue) |
            (1 << CGEventType.tapDisabledByUserInput.rawValue)

        let locations: [CGEventTapLocation] = useHIDTap
            ? [.cghidEventTap, .cgSessionEventTap]
            : [.cgSessionEventTap, .cghidEventTap]

        var created: CFMachPort?
        for location in locations {
            created = CGEvent.tapCreate(
                tap: location,
                place: .headInsertEventTap,
                options: .listenOnly,
                eventsOfInterest: CGEventMask(mask),
                callback: { _, type, event, _ in
                    HotkeyHub.shared.handle(type: type, event: event)
                    return Unmanaged.passUnretained(event)
                },
                userInfo: nil
            )
            if created != nil { break }
        }
        guard let tap = created else {
            startLivenessTimer()
            return false
        }

        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        runLoopSource = source
        HotkeyHub.shared.monitor = self
        lastTapEvent = 0
        lastRebuild = CFAbsoluteTimeGetCurrent()
        installLocalMonitor()
        startLivenessTimer()
        return CGEvent.tapIsEnabled(tap: tap)
    }

    func stop() {
        stopTapOnly()
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        localMonitor = nil
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        globalMonitor = nil
        livenessTimer?.invalidate()
        livenessTimer = nil
        fnWasDown = false
        chorded = false
        silentDeaths = 0
    }

    private func stopTapOnly() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        tap = nil
        runLoopSource = nil
    }

    private func installLocalMonitor() {
        if localMonitor != nil { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            self?.handleNSEvent(event)
            return event
        }
    }

    private func installGlobalMonitor() {
        if globalMonitor != nil { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            self?.handleNSEvent(event)
        }
    }

    private func startLivenessTimer() {
        if livenessTimer != nil { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.checkLiveness()
        }
        RunLoop.main.add(timer, forMode: .common)
        livenessTimer = timer
    }

    /// CGEvent taps can come back non-nil and "enabled" after a re-sign /
    /// Launch Services launch, then never deliver a callback. If NSEvent
    /// sees key/flag traffic the tap does not, rebuild the tap. Prefer HID
    /// after two silent deaths.
    private func checkLiveness() {
        let now = CFAbsoluteTimeGetCurrent()
        if let tap, !CGEvent.tapIsEnabled(tap: tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
            if !CGEvent.tapIsEnabled(tap: tap) {
                rebuildTap(now: now)
            }
            return
        }
        if tap == nil {
            rebuildTap(now: now)
            return
        }
        guard lastNSEvent > 0 else { return }
        let tapSeen = lastTapEvent > lastRebuild
        let nsAfterRebuild = lastNSEvent > lastRebuild + 0.2
        if nsAfterRebuild, !tapSeen, now - lastRebuild > 1.2 {
            silentDeaths += 1
            if silentDeaths >= 2 { useHIDTap = true }
            rebuildTap(now: now)
        }
    }

    private func rebuildTap(now: CFTimeInterval) {
        guard now - lastRebuild > 1.5 else { return }
        lastRebuild = now
        _ = start()
    }

    private func handleNSEvent(_ event: NSEvent) {
        lastNSEvent = CFAbsoluteTimeGetCurrent()
        if event.type == .keyDown {
            if fnWasDown { chorded = true }
            return
        }
        guard event.type == .flagsChanged else { return }
        guard Int64(event.keyCode) == HaltFn.keyCode else {
            if fnWasDown { chorded = true }
            return
        }
        noteFnFlag(down: event.modifierFlags.contains(.function))
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) {
        lastTapEvent = CFAbsoluteTimeGetCurrent()

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }

        if type == .keyDown {
            if fnWasDown { chorded = true }
            return
        }

        guard type == .flagsChanged else { return }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard keyCode == HaltFn.keyCode else {
            if fnWasDown { chorded = true }
            return
        }
        noteFnFlag(down: event.flags.contains(.maskSecondaryFn))
    }

    private func noteFnFlag(down: Bool) {
        defer { fnWasDown = down }
        if down && !fnWasDown {
            chorded = false
            return
        }
        guard !down, fnWasDown, !chorded else { return }
        fireStop()
    }

    private func fireStop() {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastStop > 0.25 else { return }
        lastStop = now
        DispatchQueue.main.async { [weak self] in
            self?.onFnStop?()
        }
    }
}

private final class HotkeyHub {
    static let shared = HotkeyHub()
    weak var monitor: HotkeyMonitor?

    func handle(type: CGEventType, event: CGEvent) {
        monitor?.handle(type: type, event: event)
    }
}
