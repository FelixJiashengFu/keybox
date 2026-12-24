import AppKit
import KeyBoxCore
import SwiftUI

@main
struct KeyBoxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = VaultModel(paths: DataPaths.fromArguments(CommandLine.arguments))

    var body: some Scene {
        Window("密钥匣", id: "main") {
            RootView()
                .environmentObject(model)
                .onAppear { delegate.attach(model) }
                .onDisappear {
                    model.clearStashedDraft()
                    model.lock()
                }
        }
        .defaultSize(width: 1060, height: 700)
        .commands { KeyBoxCommands(model: model) }

        Settings {
            SettingsView().environmentObject(model)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: VaultModel?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if #available(macOS 14, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard let model, model.isUnlocked else { return }
        model.refreshShellCache()
        model.refreshAges()
    }

    func applicationDidResignActive(_ notification: Notification) {
        model?.hideSensitiveInputs()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.hasUnsavedDraft else { return .terminateNow }
        model.requestQuit()
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        SecureClipboard.clearIfOurs()
        model?.clearStashedDraft()
        model?.lockAndDrain()
    }

    func attach(_ model: VaultModel) {
        guard self.model == nil else { return }
        self.model = model

        // Idle timer: only real input to this app counts as activity.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak model] event in
            model?.noteActivity()
            return event
        }
        let lockOn: (Notification.Name, NotificationCenter, String) -> NSObjectProtocol = { name, center, reason in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak model] _ in
                guard let model else { return }
                Task { @MainActor in model.lock(reason, stashDirtyDraft: true) }
            }
        }
        observers.append(lockOn(Notification.Name("com.apple.screenIsLocked"), DistributedNotificationCenter.default(), "屏幕锁定时已自动锁定"))
        observers.append(lockOn(NSWorkspace.willSleepNotification, NSWorkspace.shared.notificationCenter, "电脑睡眠时已自动锁定"))
        observers.append(lockOn(NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.shared.notificationCenter, "切换用户时已自动锁定"))

        #if DEBUG
        if let dir = DataPaths.argument("--ui-snapshot", in: CommandLine.arguments) {
            SnapshotRun.start(model: model, outputDir: URL(fileURLWithPath: dir))
        }
        #endif
    }
}

struct KeyBoxCommands: Commands {
    @ObservedObject var model: VaultModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新增 API Key") { model.beginAdd() }
                .keyboardShortcut("n")
                .disabled(!model.isUnlocked || model.draft != nil || model.saving)
            Button("从环境变量导入…") { model.openImport() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(!model.isUnlocked || model.draft != nil || model.saving)
            Button("智能粘贴…") { model.openPaste() }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(!model.isUnlocked || model.draft != nil || model.saving || model.importRequest != nil)
        }
        CommandGroup(after: .textEditing) {
            Button("搜索密钥") { model.requestFocusSearch() }
                .keyboardShortcut("f")
                .disabled(!model.isUnlocked || model.draft != nil)
        }
        CommandMenu("密钥") {
            Button("复制 API Key") { if let e = model.selected { model.copyKey(e) } }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(model.selected == nil || model.draft != nil)
            Button("编辑") { if let e = model.selected { model.beginEdit(e) } }
                .keyboardShortcut("e")
                .disabled(model.selected == nil || model.draft != nil || model.saving)
            Button("以此新建（保留配置）") { if let e = model.selected { model.beginDuplicate(e) } }
                .keyboardShortcut("d")
                .disabled(model.selected == nil || model.draft != nil || model.saving)
            Button(model.selected?.pinLabel ?? "置顶") {
                if let e = model.selected { Task { await model.togglePin(e) } }
            }
                .disabled(model.selected == nil || model.draft != nil || model.saving)
            Divider()
            Button("删除…") { if let e = model.selected { model.requestDelete(e) } }
                .disabled(model.selected == nil || model.draft != nil || model.saving)
            Divider()
            Button("立即锁定") { model.requestLock() }
                .keyboardShortcut("l")
                .disabled(!model.isUnlocked)
        }
    }
}
