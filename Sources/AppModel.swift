import AppKit
import Combine
import Foundation
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var fps: Double = 30 {
        didSet { persist() }
    }
    @Published var isRunning = false
    @Published var status = "Stopped"
    @Published var hasAccessibility = Accessibility.isTrusted()
    @Published var hasInputMonitoring = InputMonitoring.canListen()
    @Published var fnTapAttached = false

    var fnReady: Bool { hasAccessibility && hasInputMonitoring && fnTapAttached }
    @Published var showHUD = true {
        didSet {
            persist()
            applyHUD()
        }
    }
    @Published var lockDisplay = true {
        didSet { persist() }
    }
    @Published var nativeHz: Double = 60
    @Published var hardwareRates: [Double] = []
    @Published var framesAllowed = 0
    @Published var keepOnTop = false {
        didSet {
            persist()
            applyWindowLevel()
        }
    }
    @Published var capMode: CapMode = .oneApp {
        didSet {
            persist()
            if isRunning { applyRunningTarget() }
        }
    }
    @Published var targetBundleID = "" {
        didSet {
            persist()
            if isRunning { applyRunningTarget() }
        }
    }
    @Published var runningApps: [ListedApp] = []

    var targetAppName: String {
        runningApps.first(where: { $0.bundleID == targetBundleID })?.name
            ?? (targetBundleID.isEmpty ? "an app" : targetBundleID)
    }

    var capDetail: String {
        capMode == .oneApp ? "Cap \(targetAppName) · Fn releases" : "Fn releases"
    }

    func currentTargets() -> [pid_t] {
        FrameEngine.collectTargets(mode: capMode, bundleID: targetBundleID)
    }

    func refreshAppList() {
        runningApps = FrameEngine.listedApps()
        if capMode == .oneApp, targetBundleID.isEmpty,
           let front = NSWorkspace.shared.frontmostApplication,
           let id = front.bundleIdentifier,
           runningApps.contains(where: { $0.bundleID == id }) {
            targetBundleID = id
        }
        if capMode == .oneApp, !targetBundleID.isEmpty,
           !runningApps.contains(where: { $0.bundleID == targetBundleID }) {
            runningApps.insert(
                ListedApp(bundleID: targetBundleID, name: targetAppName, pid: 0),
                at: 0
            )
        }
    }

    let engine = FrameEngine()
    let hotkeys = HotkeyMonitor()
    let displayCap = DisplayCap()
    let hud = OverlayHUD()

    private var didLoad = false
    private var targetTimer: Timer?
    private var trustTimer: Timer?
    private var activity: NSObjectProtocol?
    private var accessibilityObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []

    var intervalMs: Double {
        1000.0 / max(fps, 1)
    }

    var hardwareWillApply: Bool {
        lockDisplay && displayCap.hardwareCanCap
    }

    /// Same ceiling the slider uses: native Hz, but never below 60 and never above 240.
    var effectiveMaxFPS: Double {
        min(FrameEngine.maxFPS, max(nativeHz, 60))
    }

    func clampToDisplay(_ value: Double) -> Double {
        min(FrameEngine.clampFPS(value), effectiveMaxFPS)
    }

    func bootstrap() {
        guard !didLoad else {
            refreshTrust()
            refreshDisplay()
            return
        }
        Watchdog.installSignalTraps()
        loadSettings()
        didLoad = true
        wire()
        watchAccessibility()
        refreshTrust()
        startTrustPolling()
        refreshDisplay()
        refreshAppList()
        _ = hotkeys.start()
        Permissions.requestAll()
        applyWindowLevel()
        if !isRunning {
            status = "Ready"
        }
    }

    func refreshTrust() {
        hasAccessibility = Accessibility.isTrusted()
        hasInputMonitoring = InputMonitoring.canListen()
        if !hotkeys.isActive {
            _ = hotkeys.start()
        }
        fnTapAttached = hotkeys.isActive
    }

    func refreshDisplay() {
        nativeHz = displayCap.nativeHz
        hardwareRates = displayCap.availableRefreshRates()
        let maxAllowed = effectiveMaxFPS
        guard fps > maxAllowed else { return }
        fps = maxAllowed
        guard isRunning else { return }
        engine.stop(reason: nil)
        if lockDisplay {
            _ = displayCap.apply(maxFPS: fps)
            nativeHz = displayCap.nativeHz
        }
        engine.start(fps: fps, displayHz: nativeHz, mode: capMode, bundleID: targetBundleID)
        status = runningStatus(fps)
        hud.update(fps: Int(fps), limiting: true, detail: capDetail)
    }

    func promptAccessibility() {
        Permissions.requestAndReveal()
        startTrustPolling()
        refreshTrust()
    }

    private func startTrustPolling() {
        trustTimer?.invalidate()
        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                self?.refreshTrust()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        trustTimer = timer
    }

    func relaunch() {
        stopEverything(reason: "Stopped")
        Permissions.relaunchApp()
    }

    func startLimiter() {
        guard !isRunning else { return }
        refreshAppList()
        if capMode == .oneApp {
            if targetBundleID.isEmpty {
                status = "Pick an app"
                return
            }
            if currentTargets().isEmpty {
                status = "Open \(targetAppName) first"
                return
            }
        }
        _ = hotkeys.start()

        fps = clampToDisplay(fps)
        framesAllowed = 0

        var notes: [String] = []
        if lockDisplay, let message = displayCap.apply(maxFPS: fps) {
            notes.append(message)
        }
        refreshDisplay()
        let cap = fps

        engine.start(fps: cap, displayHz: nativeHz, mode: capMode, bundleID: targetBundleID)
        isRunning = true
        beginActivity()
        startTargetRefresh()

        status = runningStatus(cap, notes: notes)

        // HUD after this turn so we don't nest Auto Layout inside SwiftUI's display cycle.
        DispatchQueue.main.async { [weak self] in
            self?.applyHUD()
            self?.hud.update(fps: Int(cap), limiting: true, detail: self?.capDetail ?? "Fn releases")
        }
    }

    func stopEverything(reason: String) {
        engine.stop(reason: nil)
        displayCap.restore()
        stopTargetRefresh()
        endActivity()
        isRunning = false
        status = reason
        refreshDisplay()
        hud.update(fps: Int(fps), limiting: false, detail: "Released")
        if showHUD {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self, !self.isRunning else { return }
                self.hud.hide()
            }
        } else {
            hud.hide()
        }
    }

    func toggle() {
        if isRunning {
            stopEverything(reason: "Released")
        } else {
            startLimiter()
        }
    }

    func setFPS(_ value: Double) {
        guard !isRunning else { return }
        fps = clampToDisplay(value)
    }

    private func wire() {
        hotkeys.onFnStop = { [weak self] in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.stopEverything(reason: "Released by Fn")
            }
        }
        engine.onStatus = { [weak self] text in
            Task { @MainActor in
                self?.status = text
            }
        }
        engine.onFrame = { [weak self] count in
            Task { @MainActor in
                self?.framesAllowed = count
            }
        }
    }

    private func watchAccessibility() {
        if let accessibilityObserver {
            DistributedNotificationCenter.default().removeObserver(accessibilityObserver)
        }
        // Fires when the user toggles FrameLock in System Settings.
        // TCC is not instant — re-check a few times after the notice.
        accessibilityObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            for delay in [0.15, 0.6, 1.2, 2.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    self?.refreshTrust()
                }
            }
        }

        let workspace = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspace.removeObserver(observer)
        }
        workspaceObservers = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification
        ].map { name in
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.refreshTrust()
                    self?.refreshAppList()
                    if self?.isRunning == true {
                        self?.engine.updateTargets(self?.currentTargets() ?? [])
                    }
                }
            }
        }
    }

    private func startTargetRefresh() {
        stopTargetRefresh()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.engine.updateTargets(self.currentTargets())
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        targetTimer = timer
    }

    private func stopTargetRefresh() {
        targetTimer?.invalidate()
        targetTimer = nil
    }

    private func beginActivity() {
        endActivity()
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "FrameLock is capping frame rate"
        )
    }

    private func endActivity() {
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
        }
        activity = nil
    }

    private func applyRunningTarget() {
        engine.updateTargets(currentTargets())
        status = runningStatus(fps)
        hud.update(fps: Int(fps), limiting: true, detail: capDetail)
    }

    private func runningStatus(_ cap: Double, notes: [String] = []) -> String {
        var text = String(format: "%.0f FPS", cap)
        if capMode == .oneApp {
            text += " · \(targetAppName)"
        }
        if !notes.isEmpty {
            text += " · " + notes.joined(separator: " · ")
        }
        return text
    }

    private func applyHUD() {
        if showHUD, isRunning {
            hud.show()
            hud.update(fps: Int(fps), limiting: true, detail: capDetail)
        } else {
            hud.hide()
        }
    }

    private func applyWindowLevel() {
        for window in NSApp.windows {
            window.level = keepOnTop ? .floating : .normal
        }
    }

    private func persist() {
        guard didLoad else { return }
        let d = UserDefaults.standard
        d.set(fps, forKey: "fps")
        d.set(showHUD, forKey: "showHUD")
        d.set(lockDisplay, forKey: "lockDisplay")
        d.set(keepOnTop, forKey: "keepOnTop")
        d.set(capMode.rawValue, forKey: "capMode")
        d.set(targetBundleID, forKey: "targetBundleID")
    }

    private func loadSettings() {
        let d = UserDefaults.standard
        if d.object(forKey: "fps") != nil {
            fps = FrameEngine.clampFPS(d.double(forKey: "fps"))
        }
        if d.object(forKey: "showHUD") != nil {
            showHUD = d.bool(forKey: "showHUD")
        }
        if d.object(forKey: "lockDisplay") != nil {
            lockDisplay = d.bool(forKey: "lockDisplay")
        }
        if d.object(forKey: "keepOnTop") != nil {
            keepOnTop = d.bool(forKey: "keepOnTop")
        }
        if let raw = d.string(forKey: "capMode"), let mode = CapMode(rawValue: raw) {
            capMode = mode
        }
        if let id = d.string(forKey: "targetBundleID") {
            targetBundleID = id
        }
    }
}
