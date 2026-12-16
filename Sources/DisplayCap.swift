import CoreGraphics
import Foundation

/// Locks each display to the highest refresh rate that is still at or
/// below the requested cap, without changing resolution. Restored on
/// stop, and also by macOS if this process exits (`kCGConfigureForApp`).
final class DisplayCap: @unchecked Sendable {
    struct Snapshot {
        var displayID: CGDirectDisplayID
        var mode: CGDisplayMode
        var hz: Double
        var width: Int
        var height: Int
        var pixelWidth: Int
        var pixelHeight: Int
    }

    private var originals: [CGDirectDisplayID: CGDisplayMode] = [:]
    private let lock = NSLock()

    func current(display: CGDirectDisplayID = CGMainDisplayID()) -> Snapshot? {
        guard let mode = CGDisplayCopyDisplayMode(display) else { return nil }
        return snapshot(display: display, mode: mode)
    }

    /// Distinct refresh rates available at the current pixel size.
    func availableRefreshRates(display: CGDirectDisplayID = CGMainDisplayID()) -> [Double] {
        guard let current = current(display: display) else { return [] }
        let modes = allModes(display: display)
        var rates = Set<Int>()
        for mode in modes {
            guard mode.pixelWidth == current.pixelWidth,
                  mode.pixelHeight == current.pixelHeight,
                  mode.isUsableForDesktopGUI()
            else { continue }
            let hz = effectiveHz(mode)
            if hz > 0 { rates.insert(Int(hz.rounded())) }
        }
        return rates.sorted().map(Double.init)
    }

    var nativeHz: Double {
        current()?.hz ?? 60
    }

    var hardwareCanCap: Bool {
        let native = Int(nativeHz.rounded())
        return availableRefreshRates().contains { Int($0.rounded()) < native }
    }

    /// Apply a cap. Returns a short status, or nil if nothing changed.
    @discardableResult
    func apply(maxFPS: Double) -> String? {
        restore()
        var count: UInt32 = 16
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return nil }

        var changed = 0
        var lowest = maxFPS
        for i in 0..<Int(count) {
            let id = ids[i]
            guard let cur = current(display: id) else { continue }
            guard let target = bestMode(display: id, current: cur, maxFPS: maxFPS) else { continue }
            let targetHz = effectiveHz(target)
            if abs(targetHz - cur.hz) < 0.4 { continue }
            if setMode(display: id, mode: target, remembering: cur.mode) {
                changed += 1
                lowest = min(lowest, targetHz)
            }
        }
        if changed == 0 { return nil }
        return String(format: "Display locked to %.0f Hz", lowest)
    }

    func restore() {
        lock.lock()
        let copy = originals
        originals.removeAll()
        lock.unlock()
        guard !copy.isEmpty else { return }
        for (id, mode) in copy {
            guard CGDisplayIsActive(id) != 0 else { continue }
            _ = setMode(display: id, mode: mode, remembering: nil)
        }
    }

    private func bestMode(display: CGDirectDisplayID, current: Snapshot, maxFPS: Double) -> CGDisplayMode? {
        let modes = allModes(display: display)
        var best: CGDisplayMode?
        var bestHz: Double = -1
        for mode in modes {
            guard mode.pixelWidth == current.pixelWidth,
                  mode.pixelHeight == current.pixelHeight,
                  mode.isUsableForDesktopGUI()
            else { continue }
            let hz = effectiveHz(mode)
            guard hz > 0, hz <= maxFPS + 0.25 else { continue }
            if hz > bestHz {
                bestHz = hz
                best = mode
            }
        }
        return best
    }

    private func allModes(display: CGDirectDisplayID) -> [CGDisplayMode] {
        let options: CFDictionary = [
            kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue as Any
        ] as CFDictionary
        let withDup = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []
        if !withDup.isEmpty { return withDup }
        return CGDisplayCopyAllDisplayModes(display, nil) as? [CGDisplayMode] ?? []
    }

    private func effectiveHz(_ mode: CGDisplayMode) -> Double {
        let hz = mode.refreshRate
        return hz > 0.5 ? hz : 60
    }

    private func snapshot(display: CGDirectDisplayID, mode: CGDisplayMode) -> Snapshot {
        Snapshot(
            displayID: display,
            mode: mode,
            hz: effectiveHz(mode),
            width: mode.width,
            height: mode.height,
            pixelWidth: mode.pixelWidth,
            pixelHeight: mode.pixelHeight
        )
    }

    private func setMode(display: CGDirectDisplayID, mode: CGDisplayMode, remembering original: CGDisplayMode?) -> Bool {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        let err = CGConfigureDisplayWithDisplayMode(config, display, mode, nil)
        if err != .success {
            CGCancelDisplayConfiguration(config)
            return false
        }
        let complete = CGCompleteDisplayConfiguration(config, .forAppOnly)
        if complete == .success, let original {
            lock.lock()
            originals[display] = original
            lock.unlock()
        }
        return complete == .success
    }
}
