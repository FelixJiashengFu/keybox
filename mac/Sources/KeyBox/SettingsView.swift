import AppKit
import KeyBoxCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    private enum PasswordField { case current, new, again }

    @EnvironmentObject var model: VaultModel
    @State private var current = ""
    @State private var newPassword = ""
    @State private var again = ""
    @State private var status: (message: String, ok: Bool)?
    @State private var working = false
    @State private var settingsError: String?
    @State private var quickUnlockError: String?
    @State private var exportStatus: (message: String, ok: Bool)?
    @State private var backupImportURL: URL?
    @FocusState private var passwordFocus: PasswordField?

    private var dataActionsDisabled: Bool {
        !model.isUnlocked || model.saving || model.backupBusy || working
    }

    private var closeBlocked: Bool {
        model.isUnlocked && (working || model.backupBusy)
    }

    var body: some View {
        Form {
            Section("安全") {
                Picker("空闲多久自动锁定", selection: Binding(
                    get: { model.settings.autoLockMinutes },
                    set: { value in settingsError = model.updateSettings { $0.autoLockMinutes = value } }
                )) {
                    Text("1 分钟").tag(1)
                    Text("5 分钟").tag(5)
                    Text("10 分钟").tag(10)
                    Text("30 分钟").tag(30)
                    Text("1 小时").tag(60)
                    Text("从不").tag(0)
                    // A value edited by hand in settings.json would otherwise leave the menu blank.
                    if ![1, 5, 10, 30, 60, 0].contains(model.settings.autoLockMinutes) {
                        Text("\(model.settings.autoLockMinutes) 分钟").tag(model.settings.autoLockMinutes)
                    }
                }
                Picker("复制后多久清除剪贴板", selection: Binding(
                    get: { model.settings.clipboardSeconds },
                    set: { value in settingsError = model.updateSettings { $0.clipboardSeconds = value } }
                )) {
                    Text("15 秒").tag(15)
                    Text("30 秒").tag(30)
                    Text("1 分钟").tag(60)
                    Text("2 分钟").tag(120)
                    Text("不清除").tag(0)
                    if ![15, 30, 60, 120, 0].contains(model.settings.clipboardSeconds) {
                        Text("\(model.settings.clipboardSeconds) 秒").tag(model.settings.clipboardSeconds)
                    }
                }
                if let settingsError {
                    Text(settingsError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Text("复制的 Key 会标记为临时、隐藏内容，部分剪贴板工具仍可能记录。锁屏、睡眠或切换用户时会自动锁定。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("用 \(model.biometryName) 解锁（不用输入主密码）", isOn: Binding(
                    get: { model.settings.quickUnlock },
                    set: { quickUnlockError = model.setQuickUnlock($0) }))
                    .disabled(dataActionsDisabled)
                Text(quickUnlockError ?? "解密钥匙存进你的「钥匙串」，打开密钥匣时先验证 \(model.biometryName)。方便，但以你的账户运行、且被你允许访问这条钥匙串项目的程序也能取到它。")
                    .font(.caption)
                    .foregroundStyle(quickUnlockError == nil ? Color.secondary : .red)
            }

            Section("修改主密码") {
                LabeledContent("当前主密码") {
                    RevealablePasswordField(
                        text: $current,
                        revealed: $model.settingsCurrentPasswordRevealed,
                        accessibilityLabel: "当前主密码",
                        disabled: dataActionsDisabled,
                        focus: $passwordFocus,
                        focusValue: .current
                    ) {
                        handlePasswordSubmit(from: .current)
                    }
                }
                LabeledContent("新主密码（至少 8 位）") {
                    RevealablePasswordField(
                        text: $newPassword,
                        revealed: $model.settingsNewPasswordRevealed,
                        accessibilityLabel: "新主密码",
                        disabled: dataActionsDisabled,
                        focus: $passwordFocus,
                        focusValue: .new
                    ) {
                        handlePasswordSubmit(from: .new)
                    }
                }
                LabeledContent("再输入一次") {
                    RevealablePasswordField(
                        text: $again,
                        revealed: $model.settingsAgainPasswordRevealed,
                        accessibilityLabel: "确认新主密码",
                        disabled: dataActionsDisabled,
                        focus: $passwordFocus,
                        focusValue: .again
                    ) {
                        handlePasswordSubmit(from: .again)
                    }
                }
                PasswordValidationCues(password: newPassword, confirm: again)
                HStack {
                    Button(working ? "正在修改…" : "修改主密码", action: submitPasswordChange)
                        .modifier(VaultAction())
                        .disabled(dataActionsDisabled)
                    if working { ProgressView().controlSize(.small) }
                    if let s = status {
                        Text(s.message).foregroundStyle(s.ok ? .green : .red)
                    } else if !model.isUnlocked {
                        Text("解锁后才能修改").foregroundStyle(.secondary)
                    }
                }
            }

            Section("数据") {
                if model.isUnlocked {
                    let stats = model.vaultStats
                    Text("密钥库概览：" + stats.summary)
                        .font(.caption).foregroundStyle(.secondary)
                    if stats.total > 0 {
                        HStack(spacing: 8) {
                            Button("未填变量名 \(stats.missingEnvVar)") {
                                openHygieneFilter(.missingEnvVar)
                            }
                            .modifier(VaultAction(prominent: false))
                            .controlSize(.small)
                            .disabled(stats.missingEnvVar == 0 || model.draft != nil || model.saving)
                            .help("在主窗口筛选未填环境变量名的条目")

                            Button("超 \(VaultStats.staleDaysThreshold) 天未轮换 \(stats.stale)") {
                                openHygieneFilter(.stale)
                            }
                            .modifier(VaultAction(prominent: false))
                            .controlSize(.small)
                            .disabled(stats.stale == 0 || model.draft != nil || model.saving)
                            .help("在主窗口筛选超过 \(VaultStats.staleDaysThreshold) 天未轮换的条目")
                        }
                    }
                }
                Text(model.paths.dir.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                Text("vault.json 与 Windows 版兼容，用同一个主密码即可打开。vault.json.bak 会保留上一次新增、编辑、删除、导入或置顶前的版本（复制 Key 不会覆盖它），改主密码时会同步更新备份。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button(model.exportingBackup ? "正在导出…" : "导出加密备份…", action: exportEncryptedBackup)
                        .modifier(VaultAction(prominent: false))
                        .disabled(dataActionsDisabled)
                    Button("从加密备份导入/恢复…", action: pickBackupToImport)
                        .modifier(VaultAction(prominent: false))
                        .disabled(dataActionsDisabled)
                    Button("在访达中显示", action: showInFinder)
                        .modifier(VaultAction(prominent: false))
                    if model.exportingBackup || model.restoringBackup {
                        ProgressView().controlSize(.small)
                    }
                }
                if let exportStatus {
                    Text(exportStatus.message)
                        .font(.caption)
                        .foregroundStyle(exportStatus.ok ? .green : .red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("关于") {
                Text(about).font(.caption).foregroundStyle(.secondary)
                if let repository = URL(string: "https://github.com/FelixJiashengFu/keybox") {
                    Link(destination: repository) {
                        Label("在 GitHub 上点星", systemImage: "star")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            resetPasswordReveal()
            model.refreshVaultStats()
        }
        .onChangeCompat(of: model.isUnlocked) { unlocked in
            if unlocked {
                model.refreshVaultStats()
            } else {
                clearPasswords()
                status = nil
                settingsError = nil
                quickUnlockError = nil
                exportStatus = nil
                backupImportURL = nil
            }
        }
        .onDisappear { clearPasswords() }
        .background { SettingsWindowCloseGuard(isBlocked: closeBlocked) }
        .sheet(isPresented: Binding(
            get: { backupImportURL != nil },
            set: { if !$0 { backupImportURL = nil } }
        )) {
            if let url = backupImportURL {
                BackupRestoreSheet(url: url, mode: .unlocked) { backupPassword, replaceVault in
                    let result = replaceVault
                        ? await model.replaceFromBackupFile(url: url, password: backupPassword)
                        : await model.mergeFromBackupFile(url: url, password: backupPassword)
                    if result.ok { exportStatus = result }
                    return result
                }
            }
        }
        .onExitCommand { if !closeBlocked { NSApp.keyWindow?.performClose(nil) } }
        .frame(width: 560, height: 650)
    }

    private func handlePasswordSubmit(from field: PasswordField) {
        guard !dataActionsDisabled else { return }
        let active: PasswordBoxTarget
        switch field {
        case .current: active = .current
        case .new: active = .new
        case .again: active = .again
        }
        switch PasswordChangePolicy.nextFocusOrSubmit(active: active, newEmpty: newPassword.isEmpty, repeatEmpty: again.isEmpty) {
        case .current:
            passwordFocus = .current
        case .new:
            passwordFocus = .new
        case .again:
            passwordFocus = .again
        case .submit:
            submitPasswordChange()
        }
    }

    private func submitPasswordChange() {
        guard !dataActionsDisabled else { return }
        working = true
        status = nil
        Task {
            let result = await model.changePassword(current: current, new: newPassword, again: again)
            working = false
            status = (result.message, result.ok)
            let outcome: PasswordChangeOutcome = model.isUnlocked ? result.outcome : .vaultLockedOrClosed
            applyPasswordFieldAction(PasswordChangePolicy.decideFieldAction(for: outcome))
        }
    }

    private func applyPasswordFieldAction(_ action: PasswordFieldAction) {
        let currentWasRevealed = model.settingsCurrentPasswordRevealed
        if action.clearCurrent {
            current = ""
            model.settingsCurrentPasswordRevealed = false
        }
        if action.clearNew {
            newPassword = ""
            model.settingsNewPasswordRevealed = false
        }
        if action.clearRepeat {
            again = ""
            model.settingsAgainPasswordRevealed = false
        }
        if action.focusCurrent && model.isUnlocked {
            passwordFocus = .current
            if currentWasRevealed {
                Task { @MainActor in
                    if model.isUnlocked { passwordFocus = .current }
                }
            }
        }
    }

    private func resetPasswordReveal() {
        model.settingsCurrentPasswordRevealed = false
        model.settingsNewPasswordRevealed = false
        model.settingsAgainPasswordRevealed = false
    }

    private func clearPasswords() {
        current = ""
        newPassword = ""
        again = ""
        resetPasswordReveal()
    }

    private func exportEncryptedBackup() {
        guard !dataActionsDisabled else { return }
        let panel = NSSavePanel()
        panel.title = "导出加密备份"
        panel.allowedContentTypes = [.json]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "keybox-backup-\(formatter.string(from: Date())).json"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        exportStatus = nil
        Task {
            exportStatus = await model.exportEncryptedBackup(to: dest)
        }
    }

    private func openHygieneFilter(_ filter: EntryFilter) {
        let settingsWindow = NSApp.keyWindow
        model.applyHygieneFilter(filter)
        if let settingsWindow, settingsWindow.title != "密钥匣" {
            settingsWindow.close()
        }
    }

    private func pickBackupToImport() {
        guard !dataActionsDisabled else { return }
        if model.draft != nil {
            exportStatus = ("请先保存或取消当前编辑后再导入备份。", false)
            return
        }
        let panel = NSOpenPanel()
        panel.title = "选择加密备份文件"
        panel.allowedContentTypes = BackupRestoreSheet.fileTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportStatus = nil
        backupImportURL = url
    }

    private func showInFinder() {
        let fm = FileManager.default
        if fm.fileExists(atPath: model.paths.vault.path) {
            NSWorkspace.shared.activateFileViewerSelecting([model.paths.vault])
        } else {
            try? fm.createDirectory(at: model.paths.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            NSWorkspace.shared.open(model.paths.dir)
        }
    }

    private var about: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        return "密钥匣 KeyBox \(version)\n加密：AES-256-GCM，密钥由主密码经 PBKDF2-HMAC-SHA256（\(Vault.defaultIterations) 次迭代）派生。\n密钥库保存在本机。点击测试时会向目标地址发送 Key。请核对地址和服务商。"
    }
}

/// Blocks Settings window close clicks (red button / ⌘W) while a rekey or backup operation is active.
private struct SettingsWindowCloseGuard: NSViewRepresentable {
    let isBlocked: Bool

    func makeCoordinator() -> Coordinator { Coordinator(isBlocked: isBlocked) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { context.coordinator.attach(to: view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.delegate.isBlocked = isBlocked
        DispatchQueue.main.async { context.coordinator.attach(to: nsView.window) }
    }

    @MainActor
    final class Coordinator {
        let delegate: SettingsWindowCloseDelegate
        private weak var attachedWindow: NSWindow?

        init(isBlocked: Bool) {
            delegate = SettingsWindowCloseDelegate(isBlocked: isBlocked)
        }

        func attach(to window: NSWindow?) {
            guard let window, attachedWindow !== window else { return }
            attachedWindow = window
            if window.delegate !== delegate {
                delegate.original = window.delegate
                window.delegate = delegate
            }
        }
    }
}

private final class SettingsWindowCloseDelegate: NSObject, NSWindowDelegate {
    var isBlocked: Bool
    weak var original: NSWindowDelegate?

    init(isBlocked: Bool) {
        self.isBlocked = isBlocked
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        MainActor.assumeIsolated {
            if isBlocked { return false }
            return original?.windowShouldClose?(sender) ?? true
        }
    }

    override func responds(to aSelector: Selector!) -> Bool {
        if aSelector == #selector(NSWindowDelegate.windowShouldClose(_:)) { return true }
        if let original, original.responds(to: aSelector) { return true }
        return super.responds(to: aSelector)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if aSelector != #selector(NSWindowDelegate.windowShouldClose(_:)),
           let original, original.responds(to: aSelector) {
            return original
        }
        return super.forwardingTarget(for: aSelector)
    }
}
