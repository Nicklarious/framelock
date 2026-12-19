import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        let id = Bundle.main.bundleIdentifier
        let others = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == id && $0.processIdentifier != getpid()
        }
        if let existing = others.first {
            existing.activate(options: [.activateIgnoringOtherApps])
            exit(0)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Must run in the live GUI process so TCC inserts FrameLock under
        // Privacy & Security → Input Monitoring.
        Permissions.requestAll()
        if !Accessibility.isTrusted() || !InputMonitoring.canListen() {
            Permissions.requestAndReveal()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct FrameLockApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .onAppear { model.bootstrap() }
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 440, height: 520)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Limiter") {
                Button(model.isRunning ? "Release" : "Start") {
                    model.toggle()
                }
                .keyboardShortcut("r", modifiers: [.command])
                Button("Release (Fn)") {
                    model.stopEverything(reason: "Released")
                }
                .keyboardShortcut(".", modifiers: [.command])
            }
        }

        MenuBarExtra("FrameLock", systemImage: model.isRunning ? "speedometer" : "gauge") {
            Text(model.isRunning ? "\(Int(model.fps)) FPS" : "Idle")
            Divider()
            Button(model.isRunning ? "Release" : "Start") { model.toggle() }
            Button("Permissions") { model.promptAccessibility() }
            Divider()
            Button("Quit FrameLock") { NSApp.terminate(nil) }
        }

        Settings {
            SettingsPane()
                .environmentObject(model)
                .frame(width: 380)
                .padding()
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            rateCard
            optionsCard
            statusRow
            controls
        }
        .padding(18)
        .frame(width: 440)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshTrust()
            model.refreshDisplay()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            model.refreshTrust()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            model.stopEverything(reason: "Stopped")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            model.refreshDisplay()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "viewfinder")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.teal)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text("FrameLock")
                    .font(.title2.weight(.semibold))
                Text(model.capMode == .oneApp ? "One app · Fn releases" : "Whole Mac · Fn releases")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            PermissionStatusChip()
            Circle()
                .fill(model.isRunning ? Color.teal : Color.secondary.opacity(0.35))
                .frame(width: 10, height: 10)
                .help(model.isRunning ? "Capping" : "Idle")
        }
    }

    private var rateCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(Int(model.fps))")
                        .font(.system(size: 48, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("FPS")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(String(format: "%.0f Hz display", model.nativeHz))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.1f ms / frame", model.intervalMs))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }

                Slider(
                    value: Binding(
                        get: { model.fps },
                        set: { model.setFPS($0) }
                    ),
                    in: FrameEngine.minFPS...model.effectiveMaxFPS,
                    step: 1
                )
                .disabled(model.isRunning)

                HStack {
                    Text("\(Int(FrameEngine.minFPS))")
                    Spacer()
                    Text("Native \(Int(model.nativeHz)) Hz")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    ForEach(presetValues, id: \.self) { value in
                        Button("\(value)") { model.setFPS(Double(value)) }
                            .buttonStyle(.bordered)
                            .tint(Int(model.fps) == value ? .teal : nil)
                            .controlSize(.small)
                            .disabled(model.isRunning)
                    }
                }
            }
            .padding(8)
        } label: {
            Label("Cap", systemImage: "speedometer")
        }
    }

    private var presetValues: [Int] {
        let native = Int(model.nativeHz.rounded())
        var values = [15, 20, 24, 30, 40, 60]
        if native > 60 { values.append(native) }
        return values.filter { $0 <= max(native, 60) }
    }

    private var optionsCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Target", selection: $model.capMode) {
                    ForEach(CapMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(model.isRunning)
                .onChange(of: model.capMode) { _ in
                    model.refreshAppList()
                }

                if model.capMode == .oneApp {
                    Picker("App", selection: $model.targetBundleID) {
                        if model.targetBundleID.isEmpty {
                            Text("Pick an app").tag("")
                        }
                        ForEach(model.runningApps) { app in
                            Text(app.pid == 0 ? "\(app.name) (not open)" : app.name)
                                .tag(app.bundleID)
                        }
                    }
                    .disabled(model.isRunning)
                }

                Toggle("HUD", isOn: $model.showHUD)
                Toggle("Lock display Hz", isOn: $model.lockDisplay)
                    .disabled(model.isRunning)
                Toggle("Keep on top", isOn: $model.keepOnTop)
            }
            .padding(8)
        } label: {
            Label("Options", systemImage: "slider.horizontal.3")
        }
    }

    private var statusRow: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(model.isRunning ? Color.teal : (model.fnReady ? Color.green : Color.orange))
                .frame(width: 8, height: 8)
            Text(model.status)
                .font(.callout)
                .foregroundStyle(.primary)
            Spacer()
            if model.isRunning {
                Text("\(model.framesAllowed) frames")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var controls: some View {
        HStack {
            Button {
                model.toggle()
            } label: {
                Text(model.isRunning ? "Release" : "Start cap")
                    .frame(minWidth: 88)
            }
            .buttonStyle(.borderedProminent)
            .tint(model.isRunning ? .orange : .teal)
            .keyboardShortcut(.defaultAction)

            Button("Release (Fn)") {
                model.stopEverything(reason: "Released")
            }
            .disabled(!model.isRunning)

            Spacer()
            Text("Fn")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }
}

struct PermissionStatusChip: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Button {
            model.promptAccessibility()
        } label: {
            HStack(spacing: 6) {
                Text("AX")
                    .foregroundStyle(model.hasAccessibility ? Color.green : Color.orange)
                Text("Listen")
                    .foregroundStyle(model.hasInputMonitoring ? Color.green : Color.orange)
                Text("Tap")
                    .foregroundStyle(model.fnTapAttached ? Color.green : Color.orange)
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.secondary.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("AX = Accessibility, Listen = Input Monitoring, Tap = Fn event tap actually attached")
    }
}

struct SettingsPane: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Toggle("On-screen HUD", isOn: $model.showHUD)
            Toggle("Lock display refresh when available", isOn: $model.lockDisplay)
            Toggle("Keep window on top", isOn: $model.keepOnTop)
            Picker("Cap", selection: $model.capMode) {
                ForEach(CapMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .disabled(model.isRunning)
            if model.capMode == .oneApp {
                LabeledContent("App") {
                    Text(model.targetAppName)
                }
            }
            LabeledContent("Display") {
                Text(String(format: "%.0f Hz", model.nativeHz))
            }
            if !model.hardwareRates.isEmpty {
                LabeledContent("Available rates") {
                    Text(model.hardwareRates.map { "\(Int($0))" }.joined(separator: ", ") + " Hz")
                }
            }
        }
        .formStyle(.grouped)
    }
}
