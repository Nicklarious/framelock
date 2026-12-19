import AppKit
import Darwin
import Foundation

enum CapMode: String, CaseIterable, Identifiable {
    case oneApp
    case wholeMac
    var id: String { rawValue }
    var title: String {
        switch self {
        case .oneApp: return "One app"
        case .wholeMac: return "Whole Mac"
        }
    }
}

struct ListedApp: Identifiable, Hashable {
    var id: String { bundleID }
    let bundleID: String
    let name: String
    let pid: pid_t
}

/// System-wide software frame cap. Regular GUI apps are given one display
/// slice of runtime per output frame, then SIGSTOP'd until the next slot.
/// WindowServer, the Dock, and FrameLock itself stay running so Fn and the
/// HUD still work. Freezes are sliced at 35 ms so WindowServer never waits
/// on a stopped app for long.
final class FrameEngine: @unchecked Sendable {
    static let minFPS: Double = 8
    static let maxFPS: Double = 240

    var onStatus: ((String) -> Void)?
    var onFrame: ((Int) -> Void)?

    private let lock = NSLock()
    private var running = false
    private var targets: [pid_t] = []
    private var timebase = mach_timebase_info_data_t()
    private var worker: Thread?

    static let denyBundleIDs: Set<String> = [
        "com.framelock.app",
        "com.apple.dock",
        "com.apple.loginwindow",
        "com.apple.systemuiserver",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.WindowServer",
        "com.apple.Spotlight",
        "com.apple.wallpaper.agent",
        "com.apple.UserNotificationCenter",
        "com.apple.dock.extra",
        "com.apple.HIToolbox.HIDEventSource",
        "com.apple.AccessibilityVisualsAgent",
        "com.apple.universalaccessd",
        "com.apple.mediaremoteagent"
    ]

    init() {
        mach_timebase_info(&timebase)
    }

    static func clampFPS(_ value: Double) -> Double {
        min(max(value.rounded(), minFPS), maxFPS)
    }

    func isRunning() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    func start(fps: Double, displayHz: Double, mode: CapMode = .wholeMac, bundleID: String? = nil) {
        stopInternal(resume: true)
        lock.lock()
        running = true
        lock.unlock()

        Emergency.clear()
        Watchdog.start(parentPid: getpid())
        updateTargets(Self.collectTargets(mode: mode, bundleID: bundleID))

        let thread = Thread { [weak self] in
            self?.run(fps: Self.clampFPS(fps), displayHz: max(displayHz, 30))
        }
        thread.qualityOfService = .userInteractive
        thread.name = "FrameLock.Pacer"
        worker = thread
        thread.start()
    }

    func stop(reason: String?) {
        stopInternal(resume: true)
        Watchdog.stop()
        Emergency.clear()
        if let reason {
            DispatchQueue.main.async { [weak self] in
                self?.onStatus?(reason)
            }
        }
    }

    func updateTargets(_ pids: [pid_t]) {
        lock.lock()
        let previous = Set(targets)
        let next = Set(pids)
        let dropped = previous.subtracting(next)
        targets = pids
        lock.unlock()
        for pid in dropped { kill(pid, SIGCONT) }
        Emergency.writePids(pids)
    }

    private static func isExcluded(_ id: String?) -> Bool {
        guard let id else { return false }
        return denyBundleIDs.contains(id)
            || id.hasPrefix("com.apple.accessibility")
            || id.hasPrefix("com.apple.wallpaper")
    }

    static func listedApps() -> [ListedApp] {
        let selfPid = getpid()
        var seen = Set<String>()
        var result: [ListedApp] = []
        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            guard pid > 1, pid != selfPid else { continue }
            guard app.activationPolicy == .regular else { continue }
            guard let id = app.bundleIdentifier, !id.isEmpty else { continue }
            if isExcluded(id) { continue }
            guard seen.insert(id).inserted else { continue }
            let name = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(ListedApp(
                bundleID: id,
                name: (name?.isEmpty == false ? name! : id),
                pid: pid
            ))
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func collectTargets(mode: CapMode = .wholeMac, bundleID: String? = nil) -> [pid_t] {
        let selfPid = getpid()
        let frontPid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var seen = Set<pid_t>()
        var result: [pid_t] = []
        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            guard pid > 1, pid != selfPid else { continue }
            if isExcluded(app.bundleIdentifier) { continue }
            if mode == .oneApp {
                guard let bundleID, !bundleID.isEmpty, app.bundleIdentifier == bundleID else { continue }
            }
            let include: Bool
            switch app.activationPolicy {
            case .regular:
                include = true
            case .accessory:
                include = mode == .wholeMac && pid == frontPid
            default:
                include = false
            }
            guard include, seen.insert(pid).inserted else { continue }
            result.append(pid)
        }
        return result
    }

    private func stopInternal(resume: Bool) {
        lock.lock()
        running = false
        let pids = targets
        lock.unlock()
        if resume {
            for pid in pids { kill(pid, SIGCONT) }
        }
    }

    private func nanosToAbs(_ nanos: UInt64) -> UInt64 {
        let numer = UInt64(timebase.numer)
        let denom = UInt64(timebase.denom)
        if numer == 0 || denom == 0 { return nanos }
        return nanos * denom / numer
    }

    private func run(fps: Double, displayHz: Double) {
        let intervalNanos = UInt64((1_000_000_000.0 / fps).rounded())
        let displayNanos = UInt64((1_000_000_000.0 / displayHz).rounded())
        // One vsync of work per output frame, minus a 1.5 ms present margin.
        let runNanos = min(intervalNanos, displayNanos > 1_500_000 ? displayNanos - 1_500_000 : displayNanos)
        let freezeNanos = intervalNanos > runNanos ? intervalNanos - runNanos : 0
        let sliceNanos: UInt64 = 35_000_000
        let yieldNanos: UInt64 = 200_000

        var next = mach_absolute_time()
        var localFrames = 0

        while isRunning() {
            Emergency.touchBeat()

            // Run window — apps render and present one frame.
            resumeTargets()
            next += nanosToAbs(runNanos)
            waitUntil(next)

            guard isRunning() else { break }

            if freezeNanos > 0 {
                var remaining = freezeNanos
                while remaining > 0, isRunning() {
                    let chunk = min(remaining, sliceNanos)
                    suspendTargets()
                    Emergency.touchBeat()
                    let wake = mach_absolute_time() + nanosToAbs(chunk)
                    waitUntil(wake)
                    remaining -= chunk
                    if remaining > 0, isRunning() {
                        // Tiny CONT so WindowServer can finish any IPC.
                        resumeTargets()
                        waitUntil(mach_absolute_time() + nanosToAbs(yieldNanos))
                    }
                }
            }

            next = mach_absolute_time()
            localFrames += 1
            if localFrames % 8 == 0 {
                let count = localFrames
                DispatchQueue.main.async { [weak self] in
                    self?.onFrame?(count)
                }
            }
        }

        resumeTargets()
        DispatchQueue.main.async { [weak self] in
            self?.onFrame?(localFrames)
        }
    }

    private func waitUntil(_ absTime: UInt64) {
        let now = mach_absolute_time()
        if absTime > now {
            mach_wait_until(absTime)
        }
    }

    private func suspendTargets() {
        lock.lock()
        let pids = targets
        let active = running
        lock.unlock()
        guard active else { return }
        for pid in pids { kill(pid, SIGSTOP) }
        Emergency.writePids(pids)
    }

    private func resumeTargets() {
        lock.lock()
        let pids = targets
        lock.unlock()
        for pid in pids { kill(pid, SIGCONT) }
    }
}
