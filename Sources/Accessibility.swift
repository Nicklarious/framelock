import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import IOKit

enum Accessibility {
    static func isTrusted() -> Bool {
        if AXIsProcessTrusted() { return true }
        let noPrompt: NSDictionary = [
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as NSString: kCFBooleanFalse as Any
        ]
        if AXIsProcessTrustedWithOptions(noPrompt) { return true }
        return canReadAXTree()
    }

    private static func canReadAXTree() -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedApplicationAttribute as CFString,
            &value
        )
        return error == .success
    }

    /// Inserts FrameLock into Privacy & Security → Accessibility.
    @discardableResult
    static func request() -> Bool {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue()
        let options = [promptKey: kCFBooleanTrue as CFBoolean] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        var focused: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(
            AXUIElementCreateSystemWide(),
            kAXFocusedApplicationAttribute as CFString,
            &focused
        )
        return isTrusted()
    }

    static func openSettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ]
        for string in urls {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
    }
}

enum InputMonitoring {
    private static var hidManager: IOHIDManager?

    static func canListen() -> Bool {
        if CGPreflightListenEventAccess() { return true }
        return IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    @discardableResult
    static func request() -> Bool {
        _ = CGRequestListenEventAccess()
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        openHIDManager()
        pokeHIDTap()
        return canListen()
    }

    private static func openHIDManager() {
        if hidManager != nil { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Int] = [
            kIOHIDDeviceUsagePageKey as String: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey as String: kHIDUsage_GD_Keyboard
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
        IOHIDManagerRegisterInputValueCallback(manager, { _, _, _, _ in }, nil)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        _ = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        hidManager = manager
    }

    static func pokeHIDTap() {
        let mask =
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, _, event, _ in Unmanaged.passUnretained(event) },
            userInfo: nil
        ) else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    static func openSettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        ]
        for string in urls {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
    }
}

enum Permissions {
    static func requestAll() {
        _ = Accessibility.request()
        _ = InputMonitoring.request()
    }

    static func requestAndReveal() {
        requestAll()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            Accessibility.openSettings()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            InputMonitoring.openSettings()
        }
    }

    static func relaunchApp() {
        let appPath = Bundle.main.bundlePath.replacingOccurrences(of: "'", with: "'\\''")
        _ = try? Process.run(
            URL(fileURLWithPath: "/bin/zsh"),
            arguments: ["-c", "sleep 0.8; /usr/bin/open '\(appPath)'"]
        )
        NSApp.terminate(nil)
    }
}
