import Accessibility
import AppKit
import KeyBoxCore
import LocalAuthentication
import SwiftUI

struct ImportRequest: Identifiable {
    let id = UUID()
    let candidates: [EnvCandidate]
    var summary: String? = nil
}

struct LockRecovery: Equatable {
    let message: String
    let canRestore: Bool
}

enum PendingEditAction {
    case cancelEdit
    case lock
    case closeWindow(NSWindow)
    case quit
}

/// Ephemeral 1 Hz countdown state observed only by leaf views so ticks do not invalidate the whole window.
@MainActor
final class CountdownState: ObservableObject {
    @Published fileprivate(set) var clipboardBanner: ClipboardBannerState?
    @Published fileprivate(set) var revealSecondsRemaining = 0
}

/// Everything the window shows, and every action its buttons take. Mirrors MainWindow.xaml.cs.
@MainActor
final class VaultModel: ObservableObject {
    let paths: DataPaths
    let countdown = CountdownState()
    /// Where ~/.zshrc and friends are read and written (the snapshot run points it at a temp folder).
    var homeDir = FileManager.default.homeDirectoryForCurrentUser {
        didSet {
            if homeDir != oldValue {
                refreshShellCache(force: true)
            }
        }
    }
    /// Seconds before the idle lock, overriding settings (snapshot run only).
    var idleLimitOverride: TimeInterval?

    @Published private(set) var settings: AppSettings
    @Published private(set) var vault: Vault?
    @Published private(set) var entries: [ApiEntry] = [] {
        didSet {
            rebuildFiltered()
            refreshVaultStats()
        }
    }
    @Published var selection: ApiEntry.ID? { didSet { if selection != oldValue { hideReveal(); cancelTest() } } }
    @Published var search = "" {
        didSet {
            if search != oldValue { rebuildFiltered() }
            keepSelectionVisible()
        }
    }
    @Published var entryFilter: EntryFilter = .all {
        didSet {
            if entryFilter != oldValue { rebuildFiltered() }
            keepSelectionVisible()
        }
    }

    @Published var draft: ApiEntry?
    @Published private(set) var editingID: String?
    @Published var editError: String?
    @Published var keyGuessHint: String?
    @Published var draftRecovered = false
    @Published var pendingEditAction: PendingEditAction?
    var draftConflict: Bool { fill.conflict }

    @Published var lockMessage: String?
    @Published var lockError: String?
    @Published var lockRecovery: LockRecovery?
    @Published private(set) var busy = false
    @Published private(set) var saving = false
    @Published private(set) var exportingBackup = false
    @Published private(set) var restoringBackup = false

    var backupBusy: Bool { exportingBackup || restoringBackup }

    @Published var toast: ToastMessage?
    @Published var revealed = false
    @Published var editKeyRevealed = false
    @Published var lockPasswordRevealed = false
    @Published var lockConfirmRevealed = false
    @Published var settingsCurrentPasswordRevealed = false
    @Published var settingsNewPasswordRevealed = false
    @Published var settingsAgainPasswordRevealed = false
    @Published private(set) var testing = false
    @Published private(set) var testResult: TestResult?
    @Published var importRequest: ImportRequest?
    @Published var pendingDelete: ApiEntry?
    @Published private(set) var searchFocusToken = 0
    @Published var importError: String?
    @Published private(set) var shellRevision = 0
    @Published private(set) var vaultStats: VaultStats = .empty

    private var fill = DraftFill(ApiEntry())
    private var editBaseline: ApiEntry?
    private let draftStash = DraftStash()
    private var filterCache = EntryFilterCache()
    private var statsCache = VaultStatsCache()
    private var shellCache = ShellProfileCache(url: ShellProfile.zshrc(home: FileManager.default.homeDirectoryForCurrentUser))
    private(set) var filtered: [ApiEntry] = []
    private var lockGeneration = UUID()
    private var failedAttempts = 0
    // Keeps running through sleep and, unlike the wall clock, can't be set back to postpone the idle lock.
    private var lastActivity = ContinuousClock.now
    private var idleTimer: Timer?
    private var toastTask: Task<Void, Never>?
    private var revealTask: Task<Void, Never>?
    private var clipboardBannerTask: Task<Void, Never>?
    private var testTask: Task<Void, Never>?
    private var closingTask: Task<Void, Never>?
    private var closingVault: Vault?
    private var openAddAfterImportDismiss = false

    init(paths: DataPaths) {
        self.paths = paths
        settings = AppSettings.load(from: paths.settings)
        idleTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkIdle() }
        }
    }

    // MARK: state

    var isUnlocked: Bool { vault != nil }
    var isCreating: Bool { !Vault.exists(at: paths.vault) }

    var hasUnsavedDraft: Bool {
        guard let draft, let editBaseline else { return false }
        return !draft.hasSameEditableFields(as: editBaseline)
    }

    var unsavedPromptMessage: String {
        guard let draft else { return "离开编辑前，是否保存未保存的修改？" }
        let hasName = !draft.name.trimmed.isEmpty || !draft.provider.trimmed.isEmpty
        if editingID != nil || hasName {
            return "离开编辑前，是否保存对「\(draft.displayName)」的修改？"
        }
        return "离开编辑前，是否保存当前未保存的新建密钥？"
    }

    /// Changes when rows come back into the list, for example after a filter is cleared, and gives every row of
    /// `SidebarView` a new identity. If a row stayed while others came in above it, AppKit would hold it still and
    /// re-enter its own row height calculation: it logs a "reentrant operation" warning that is to become an
    /// assert, and on macOS 26 the list ends up scrolled under the filter buttons.
    /// Only the rows change, not the list: it holds the keyboard focus and, on macOS 15, the search field.
    private(set) var rowGeneration = 0

    private func rebuildFiltered() {
        let shown = Set(filtered.map(\.id))
        filtered = filterCache.update(entries: entries, query: search, filter: entryFilter)
        if filtered.contains(where: { !shown.contains($0.id) }) { rowGeneration &+= 1 }
    }

    /// The app may stay open for days; ages and the 180-day filter move on at midnight.
    func refreshAges() {
        refreshVaultStats()
        if entryFilter == .stale {
            rebuildFiltered()
            keepSelectionVisible()
        }
        objectWillChange.send()
    }

    func refreshVaultStats(now: Date = Date()) {
        let next = statsCache.update(entries: entries, now: now)
        if vaultStats != next {
            vaultStats = next
        }
    }

    var selected: ApiEntry? { filtered.first { $0.id == selection } }
    func entry(_ id: ApiEntry.ID) -> ApiEntry? { entries.first { $0.id == id } }

    var quickUnlockReady: Bool { settings.quickUnlock && !isCreating }
    var autoQuickUnlockTried = false
    /// SwiftUI's openSettings action, set by the root view on macOS 14+.
    var openSettings: (() -> Void)?

    lazy var biometryName: String = {
        let ctx = LAContext()
        var error: NSError?
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        return ctx.biometryType == .touchID ? "Touch ID" : "Mac 登录密码"
    }()

    // MARK: lock / unlock

    func create(password: String, confirm: String) async {
        guard !busy, !isUnlocked else { return }
        let generation = lockGeneration
        if password.count < 8 { lockError = "主密码至少 8 位。可以用一句只有你知道的话。"; return }
        if password != confirm { lockError = "两次输入的主密码不一样。"; return }
        busy = true
        lockError = nil
        lockRecovery = nil
        let url = paths.vault
        do {
            await closingTask?.value
            guard generation == lockGeneration else { busy = false; return }
            let opened = try await Task.detached { try Vault.create(at: url, password: password) }.value
            busy = false
            guard generation == lockGeneration else { opened.close(); return }
            didUnlock(opened)
            showToast("密钥匣已创建，开始添加你的第一个 Key 吧")
        } catch {
            busy = false
            lockError = "无法创建密钥库。请检查磁盘空间和文件访问权限。"
        }
    }

    func unlock(password: String) async {
        await performUnlock(
            password: password,
            emptyPasswordMessage: "请输入主密码。",
            clearsRecoveryOnWrongPassword: true
        ) { url, password in
            try Vault.open(at: url, password: password)
        }
    }

    func restoreFromBackup(password: String) async {
        guard !isCreating else { return }
        await performUnlock(
            password: password,
            emptyPasswordMessage: "请输入主密码以验证并恢复备份。",
            clearsRecoveryOnWrongPassword: false,
            successToast: "已从自动备份恢复密钥库"
        ) { url, password in
            try Vault.restoreFromBackup(at: url, password: password)
        }
    }

    private func performUnlock(
        password: String,
        emptyPasswordMessage: String,
        clearsRecoveryOnWrongPassword: Bool,
        successToast: String? = nil,
        open: @escaping @Sendable (URL, String) throws -> Vault
    ) async {
        guard !busy, !isUnlocked else { return }
        let generation = lockGeneration
        if password.isEmpty { lockError = emptyPasswordMessage; return }
        busy = true
        lockError = nil
        let url = paths.vault
        do {
            await closingTask?.value
            guard generation == lockGeneration else { busy = false; return }
            let opened = try await Task.detached { try open(url, password) }.value
            busy = false
            guard generation == lockGeneration else { opened.close(); return }
            failedAttempts = 0
            didUnlock(opened)
            if let successToast {
                showToast(successToast)
            }
        } catch VaultError.wrongPassword {
            if clearsRecoveryOnWrongPassword {
                lockRecovery = nil
            }
            failedAttempts += 1
            try? await Task.sleep(for: .milliseconds(min(failedAttempts, 6) * 300)) // slow down guessing
            busy = false
            lockError = "主密码不对，再试一次。"
        } catch {
            busy = false
            lockError = nil
            lockRecovery = LockRecovery(message: Vault.describeOpenError(error), canRestore: Vault.hasValidBackup(for: url))
        }
    }

    func restoreFromBackupFile(url: URL, password: String) async -> (message: String, ok: Bool) {
        guard !busy, !isUnlocked, !restoringBackup else { return ("正在执行其他操作，请稍候。", false) }
        guard !password.isEmpty else { return ("请输入该备份文件的主密码。", false) }
        let generation = lockGeneration
        busy = true
        restoringBackup = true
        lockError = nil
        let targetURL = paths.vault
        defer {
            busy = false
            restoringBackup = false
        }
        do {
            await closingTask?.value
            guard generation == lockGeneration, !isUnlocked else { return ("操作已取消。", false) }
            let opened = try await Task.detached(priority: .userInitiated) {
                try Vault.restoreFromFile(at: url, to: targetURL, password: password)
            }.value
            guard generation == lockGeneration, !isUnlocked else {
                // Locked meanwhile, but the backup is installed: continue on the unlock form.
                opened.close()
                if !isUnlocked { lockMessage = "备份已恢复，请输入它的主密码解锁" }
                return ("备份已恢复。", true)
            }
            failedAttempts = 0
            didUnlock(opened)
            showToast("已从加密备份恢复并解锁密钥库")
            return ("已从加密备份恢复并解锁密钥库。", true)
        } catch VaultError.wrongPassword {
            failedAttempts += 1
            try? await Task.sleep(for: .milliseconds(min(failedAttempts, 6) * 300)) // slow down guessing
            return ("备份主密码不对，再试一次。", false)
        } catch {
            return (Vault.describeOpenError(error), false)
        }
    }

    func revealDataFolder() {
        let target = FileManager.default.fileExists(atPath: paths.vault.path) ? paths.vault : paths.dir
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    func quickUnlock() async {
        guard !busy, !isUnlocked, quickUnlockReady else { return }
        let generation = lockGeneration
        busy = true
        defer { busy = false }
        let ctx = LAContext()
        ctx.localizedCancelTitle = "输入主密码"
        do {
            guard try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁你保存的 API Key") else { return }
        } catch {
            return // cancelled, or no Touch ID / password available
        }
        await closingTask?.value
        guard generation == lockGeneration else { return }
        let paths = self.paths
        let opened = await Task.detached { KeychainUnlock.open(paths) }.value
        guard generation == lockGeneration else {
            opened?.close()
            return
        }
        guard let opened else {
            _ = updateSettings { $0.quickUnlock = false }
            lockError = "免密解锁已失效（主密码可能改过），请输入主密码。"
            return
        }
        didUnlock(opened)
    }

    private func didUnlock(_ opened: Vault) {
        vault = opened
        entries = opened.data.entries
        search = ""
        entryFilter = .all
        lockMessage = nil
        lockError = nil
        lockRecovery = nil
        lockPasswordRevealed = false
        lockConfirmRevealed = false
        lastActivity = ContinuousClock.now
        refreshShellCache(force: true)
        selection = filtered.first?.id
        if let restored = draftStash.restore(using: opened) {
            let target = restored.editingID.flatMap { id in entries.first(where: { $0.id == id }) }
            if let target { selection = target.id }
            startEdit(restored.draft,
                      editing: target?.id,
                      baseline: target != nil ? restored.baseline : ApiEntry(),
                      recovered: true)
        }
    }

    func hideSensitiveInputs() {
        hideReveal()
        editKeyRevealed = false
        lockPasswordRevealed = false
        lockConfirmRevealed = false
        settingsCurrentPasswordRevealed = false
        settingsNewPasswordRevealed = false
        settingsAgainPasswordRevealed = false
    }

    func lock(_ reason: String? = nil, stashDirtyDraft: Bool = false) {
        lockGeneration = UUID()
        saving = false
        exportingBackup = false
        restoringBackup = false
        lockPasswordRevealed = false
        lockConfirmRevealed = false
        settingsCurrentPasswordRevealed = false
        settingsNewPasswordRevealed = false
        settingsAgainPasswordRevealed = false
        if case .quit = pendingEditAction {
            NSApp.reply(toApplicationShouldTerminate: false)
        }
        pendingEditAction = nil
        guard let v = vault else {
            if !stashDirtyDraft { draftStash.clear() }
            return
        }
        if stashDirtyDraft, hasUnsavedDraft, let draft, let editBaseline {
            draftStash.stash(vault: v, editingID: editingID, draft: draft, baseline: editBaseline)
        } else {
            draftStash.clear()
        }
        clearUnlockedState(reason)
        closingVault = v
        let previousClose = closingTask
        closingTask = Task.detached {
            await previousClose?.value
            await v.closeAsync()
        }
    }

    /// Synchronously drains any active background write and zeroes key memory (used on app termination).
    func lockAndDrain(_ reason: String? = nil) {
        lockGeneration = UUID()
        saving = false
        pendingEditAction = nil
        draftStash.clear()
        lockPasswordRevealed = false
        lockConfirmRevealed = false
        settingsCurrentPasswordRevealed = false
        settingsNewPasswordRevealed = false
        settingsAgainPasswordRevealed = false
        let active = vault
        if active != nil { clearUnlockedState(reason) }
        let pending = closingVault
        closingVault = nil
        active?.close()
        pending?.close()
    }

    private func clearUnlockedState(_ reason: String?) {
        cancelTest()
        SecureClipboard.clearIfOurs()
        dismissClipboardBanner()
        cancelEdit()
        importRequest = nil
        pendingDelete = nil
        importError = nil
        openAddAfterImportDismiss = false
        hideReveal()
        toastTask?.cancel()
        vault = nil
        entries = []
        search = ""
        entryFilter = .all
        selection = nil
        toast = nil
        shellCache.clear()
        lockRecovery = nil
        lockMessage = reason
    }

    func clearStashedDraft() {
        draftStash.clear()
    }

    func noteActivity() { lastActivity = ContinuousClock.now }

    private func checkIdle() {
        guard isUnlocked else { return }
        let limit = idleLimitOverride ?? TimeInterval(settings.autoLockMinutes * 60)
        guard limit > 0, lastActivity.duration(to: .now) >= .seconds(limit) else { return }
        lock(settings.autoLockMinutes > 0 ? "空闲 \(settings.autoLockMinutes) 分钟，已自动锁定" : "已自动锁定",
             stashDirtyDraft: true)
    }

    // MARK: list

    private func persistAsync(_ next: [ApiEntry], on targetVault: Vault, generation: UUID, rotateBackup: Bool = true, showErrorToast: Bool = true, inlineEditError: Bool = false, inlineImportError: Bool = false) async -> Bool {
        do {
            try await targetVault.saveAsync(entries: next, rotateBackup: rotateBackup)
            return generation == lockGeneration && vault === targetVault
        } catch VaultError.locked {
            return false
        } catch {
            if generation == lockGeneration && vault === targetVault {
                if inlineEditError {
                    editError = "保存失败：无法写入密钥库，您的修改已保留，请检查磁盘空间、文件权限和大小限制后重试。"
                } else if inlineImportError {
                    importError = "保存失败：无法写入密钥库，您的勾选已保留，请检查磁盘空间、文件权限及 16 MiB 大小限制后重试。"
                } else if showErrorToast {
                    showToast("保存失败，已撤回本次更改。请检查密钥库大小和文件权限。", severity: .error)
                }
            }
            return false
        }
    }

    private func keepSelectionVisible() {
        let list = filtered
        if let s = selection, list.contains(where: { $0.id == s }) { return }
        selection = list.first?.id
    }

    func resetFilters() {
        guard isUnlocked, draft == nil, !saving else { return }
        if !search.isEmpty { search = "" }
        if entryFilter != .all { entryFilter = .all }
        selection = filtered.first?.id
    }

    private func revealAndSelect(_ id: ApiEntry.ID?) {
        guard let id else {
            keepSelectionVisible()
            return
        }
        if !filtered.contains(where: { $0.id == id }) {
            search = ""
            entryFilter = .all
        }
        selection = id
    }

    func requestFocusSearch() {
        guard isUnlocked, draft == nil else { return }
        searchFocusToken &+= 1
    }

    func requestDelete(_ e: ApiEntry) {
        guard isUnlocked, draft == nil, !saving, entry(e.id) == e else { return }
        pendingDelete = e
    }

    func applyHygieneFilter(_ filter: EntryFilter) {
        guard isUnlocked, draft == nil, !saving else { return }
        if !search.isEmpty { search = "" }
        entryFilter = filter
        rebuildFiltered()
        selection = filtered.first?.id
        focusMainWindow()
    }

    func focusMainWindow() {
        let main = NSApp.windows.first { $0.title == "密钥匣" }
            ?? NSApp.windows.first { $0.isVisible && !$0.title.contains("设置") }
        main?.makeKeyAndOrderFront(nil)
        if #available(macOS 14, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func delete(_ e: ApiEntry) async {
        guard let v = vault, draft == nil, !saving, entry(e.id) == e else { return }
        let index = filtered.firstIndex { $0.id == e.id } ?? 0
        let next = entries.filter { $0.id != e.id }
        let generation = lockGeneration
        saving = true
        defer { if generation == lockGeneration { saving = false } }
        guard await persistAsync(next, on: v, generation: generation) else { return }
        entries = next
        let after = filtered
        selection = after.isEmpty ? nil : after[min(index, after.count - 1)].id
        showToast("已删除「\(e.displayName)」")
    }

    func togglePin(_ e: ApiEntry) async {
        guard let v = vault, draft == nil, !saving, let i = entries.firstIndex(where: { $0.id == e.id }) else { return }
        var next = entries
        next[i].pinned.toggle()
        let pinned = next[i].pinned
        let generation = lockGeneration
        saving = true
        defer { if generation == lockGeneration { saving = false } }
        guard await persistAsync(next, on: v, generation: generation) else { return }
        entries = next
        if filtered.contains(where: { $0.id == e.id }) {
            selection = e.id
        }
        keepSelectionVisible()
        showToast(pinned ? "已置顶「\(e.displayName)」，排在列表最前" : "已取消置顶「\(e.displayName)」")
    }

    // MARK: copy / reveal / test

    func copyKey(_ e: ApiEntry) { copySecret(e, e.key, "「\(e.displayName)」的 Key") }
    func copyExport(_ e: ApiEntry) { copySecret(e, Snippets.bash(e.envVar, e.key), " export 命令") }
    func copyDotEnv(_ e: ApiEntry) { copySecret(e, Snippets.dotEnv(e.envVar, e.key), " .env 行") }

    private func copySecret(_ e: ApiEntry, _ text: String, _ what: String) {
        guard let v = vault, draft == nil, let saved = entry(e.id), saved.key == e.key, saved.envVar == e.envVar else { return }
        guard !text.isEmpty else { showToast("变量名或值不适合生成该命令。", severity: .error); return }
        guard SecureClipboard.copySecret(text, clearAfter: settings.clipboardSeconds) else {
            showToast("未能写入剪贴板，请重试。", severity: .error)
            return
        }
        startClipboardBanner(label: what, seconds: settings.clipboardSeconds)
        let s = settings.clipboardSeconds
        showToast(s > 0 ? "已复制\(what)，\(s) 秒后自动从剪贴板清除" : "已复制\(what)", severity: .success)
        guard !saving, let i = entries.firstIndex(where: { $0.id == e.id }) else { return }

        let previous = entries[i].lastCopied
        let stampedAt = Date()
        entries[i].lastCopied = stampedAt
        let snapshot = entries
        let generation = lockGeneration
        let entryID = e.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.persistAsync(snapshot, on: v, generation: generation, rotateBackup: false, showErrorToast: false)
            guard !ok, generation == self.lockGeneration, self.vault === v else { return }
            if let idx = self.entries.firstIndex(where: { $0.id == entryID }),
               self.entries[idx].lastCopied == stampedAt {
                self.entries[idx].lastCopied = previous
            }
            self.showToast("已复制，未能保存复制时间。", severity: .error)
        }
    }

    func copyPlain(_ text: String, _ what: String) {
        guard isUnlocked else { return }
        SecureClipboard.copyPlain(text)
        dismissClipboardBanner()
        showToast("已复制" + what, severity: .success)
    }

    func clearClipboardNow() {
        SecureClipboard.clearIfOurs()
        dismissClipboardBanner()
    }

    func dismissClipboardBanner() {
        clipboardBannerTask?.cancel()
        clipboardBannerTask = nil
        if countdown.clipboardBanner != nil {
            countdown.clipboardBanner = nil
        }
    }

    private func startClipboardBanner(label: String, seconds: Int) {
        clipboardBannerTask?.cancel()
        guard seconds > 0 else {
            if countdown.clipboardBanner != nil {
                countdown.clipboardBanner = nil
            }
            return
        }
        countdown.clipboardBanner = ClipboardBannerState(label: label, remainingSeconds: seconds)
        clipboardBannerTask = Task { [weak self] in
            for remaining in stride(from: seconds - 1, through: 0, by: -1) {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                guard SecureClipboard.stillOwnsClipboard else {
                    self.dismissClipboardBanner()
                    return
                }
                if remaining == 0 {
                    self.dismissClipboardBanner()
                } else {
                    self.countdown.clipboardBanner = ClipboardBannerState(label: label, remainingSeconds: remaining)
                }
            }
        }
    }

    func hideReveal() {
        revealTask?.cancel()
        revealTask = nil
        if revealed { revealed = false }
        if countdown.revealSecondsRemaining != 0 {
            countdown.revealSecondsRemaining = 0
        }
    }

    func toggleReveal() {
        if revealed {
            hideReveal()
            return
        }
        revealTask?.cancel()
        revealed = true
        countdown.revealSecondsRemaining = 30
        revealTask = Task { [weak self] in
            for remaining in stride(from: 29, through: 0, by: -1) {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                if remaining == 0 {
                    self.hideReveal()
                } else {
                    self.countdown.revealSecondsRemaining = remaining
                }
            }
        }
    }

    func test(_ e: ApiEntry, confirmedOrigin: String? = nil) {
        let eligibility = KeyTester.eligibility(e)
        guard isUnlocked, selected == e, eligibility.canTest,
              eligibility.confirmationTarget == confirmedOrigin else { return }
        cancelTest()
        testing = true
        let id = e.id
        testTask = Task { [weak self] in
            let result = await KeyTester.test(e, confirmedOrigin: confirmedOrigin)
            guard let self, !Task.isCancelled, self.selection == id else { return }
            self.testResult = result
            self.testing = false
        }
    }

    func cancelTest() {
        testTask?.cancel()
        testTask = nil
        testing = false
        testResult = nil
    }

    // MARK: ~/.zshrc

    var zshrcURL: URL { ShellProfile.zshrc(home: homeDir) }

    func refreshShellCache(force: Bool = false) {
        let target = zshrcURL
        let changed: Bool
        if shellCache.url != target {
            changed = shellCache.setURL(target)
        } else {
            changed = shellCache.refresh(force: force)
        }
        if changed {
            shellRevision += 1
        }
    }

    func zshrcStatus(_ e: ApiEntry) -> String {
        _ = shellRevision
        guard EnvScanner.isSecretName(e.envVar) else { return "仅允许将密钥变量（如 *_API_KEY、*_TOKEN）写入 ~/.zshrc" }
        guard let current = shellCache.value(for: e.envVar) else { return "~/.zshrc 里还没有 \(e.envVar)" }
        return current == e.key ? "✓ ~/.zshrc 里的 \(e.envVar) 就是这个 Key" : "~/.zshrc 里的 \(e.envVar) 是另一个值"
    }

    func writeToZshrc(_ e: ApiEntry) {
        guard isUnlocked, let current = selected, current.id == e.id,
              current.key == e.key, current.envVar == e.envVar else { return }
        do {
            try ShellProfile.set(e.envVar, to: e.key, in: zshrcURL)
            refreshShellCache(force: true)
            showToast("已写入 ~/.zshrc，新开的终端生效", severity: .success)
        } catch {
            showToast("写入失败：" + error.localizedDescription, severity: .error)
        }
    }

    // MARK: add / edit

    func beginAdd() {
        guard isUnlocked, draft == nil, !saving else { return }
        startEdit(ApiEntry(), editing: nil)
    }

    func beginEdit(_ e: ApiEntry) {
        guard isUnlocked, draft == nil, !saving else { return }
        selection = e.id
        startEdit(e, editing: e.id)
    }

    func beginDuplicate(_ e: ApiEntry) {
        guard isUnlocked, draft == nil, !saving else { return }
        selection = e.id
        // The copied fields are the baseline: cancelling an untouched copy has nothing to ask about.
        let copy = e.duplicateDraft(takenNames: entries.map(\.displayName))
        startEdit(copy, editing: nil, baseline: copy)
    }

    private func startEdit(_ e: ApiEntry, editing id: String?, baseline: ApiEntry? = nil, recovered: Bool = false) {
        cancelTest()
        hideReveal()
        pendingDelete = nil
        editKeyRevealed = false
        editingID = id
        editBaseline = baseline ?? e
        fill = DraftFill(e)
        editError = nil
        keyGuessHint = nil
        draftRecovered = recovered
        draft = e
    }

    func cancelEdit() {
        editKeyRevealed = false
        fill = DraftFill(ApiEntry())
        draft = nil
        editBaseline = nil
        editingID = nil
        editError = nil
        keyGuessHint = nil
        draftRecovered = false
    }

    func requestCancelEdit() {
        guard draft != nil else { return }
        if hasUnsavedDraft {
            pendingEditAction = .cancelEdit
        } else {
            cancelEdit()
        }
    }

    func requestLock() {
        guard isUnlocked else { return }
        if !saving && hasUnsavedDraft {
            pendingEditAction = .lock
        } else {
            lock()
        }
    }

    func requestCloseWindow(_ window: NSWindow) {
        if hasUnsavedDraft {
            pendingEditAction = .closeWindow(window)
        } else {
            clearStashedDraft()
            window.close()
        }
    }

    func requestQuit() {
        if hasUnsavedDraft {
            pendingEditAction = .quit
        } else {
            clearStashedDraft()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    func dismissUnsavedPrompt() {
        let action = pendingEditAction
        pendingEditAction = nil
        if case .quit = action {
            NSApp.reply(toApplicationShouldTerminate: false)
        }
    }

    func confirmSaveAndProceed() async {
        guard let action = pendingEditAction else { return }
        pendingEditAction = nil
        guard await saveDraft() else {
            if case .quit = action {
                NSApp.reply(toApplicationShouldTerminate: false)
            }
            return
        }
        completePendingAction(action)
    }

    func confirmDiscardAndProceed() {
        guard let action = pendingEditAction else { return }
        pendingEditAction = nil
        cancelEdit()
        completePendingAction(action)
    }

    private func completePendingAction(_ action: PendingEditAction) {
        switch action {
        case .cancelEdit:
            break
        case .lock:
            lock()
        case .closeWindow(let window):
            clearStashedDraft()
            window.close()
        case .quit:
            clearStashedDraft()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    /// Called only by field setters. Filling other fields must not mark them as manual edits.
    func draftChanged(_ field: DraftFill.Field, value: String, paste: Bool = false) {
        guard var d = draft, isUnlocked else { return }
        editError = nil
        var variable: String?
        switch field {
        case .key:
            let replaced = value.count > 1 && !d.key.contains(value) && !value.hasPrefix(d.key)
            if paste || value.utf8.count > d.key.utf8.count + 1 || replaced {
                do {
                    let item = try KeyPaste.single(value)
                    d.key = item.key
                    variable = item.variable
                } catch {
                    editError = error.localizedDescription
                    objectWillChange.send()
                    return
                }
            } else { d.key = value }
        case .name: d.name = value
        case .provider: d.provider = value
        case .baseUrl: d.baseUrl = value
        case .envVar: d.envVar = value
        case .consoleUrl: d.consoleUrl = value
        }
        keyGuessHint = fill.update(&d, changed: field, variable: variable)
        draft = d
    }

    func pasteKey() {
        guard isUnlocked, draft != nil else { return }
        guard let text = NSPasteboard.general.string(forType: .string) else { editError = "剪贴板里没有文本。"; return }
        draftChanged(.key, value: text, paste: true)
    }

    func validate(_ d: ApiEntry) -> String? {
        let key = d.key.trimmed
        if key.isEmpty { return "API Key 不能为空。" }
        if !Snippets.isKey(key) { return "Key 仅支持非空格的可见 ASCII 字符，最长 16 KiB。" }
        if !d.baseUrl.trimmed.isEmpty && !Self.isWebURL(d.baseUrl) { return "请使用 HTTPS Base URL 或本机地址，去掉账号、查询参数和片段。" }
        if !d.consoleUrl.trimmed.isEmpty && !Self.isWebURL(d.consoleUrl) { return "请使用 HTTPS 控制台网址，去掉账号、查询参数和片段。" }
        if !d.envVar.trimmed.isEmpty && !Snippets.isValidName(d.envVar.trimmed) {
            return "环境变量名只能包含英文字母、数字和下划线，且不能以数字开头。"
        }
        if let twin = entries.first(where: { $0.id != editingID && $0.key.trimmed == key }) {
            return "这个 Key 已经保存在「\(twin.displayName)」里了。"
        }
        return nil
    }

    @discardableResult
    func saveDraft() async -> Bool {
        guard var d = draft, let v = vault, !saving else { return false }
        editError = nil
        if let error = validate(d) { editError = error; return false }
        if d.name.trimmed.isEmpty { d.name = d.displayName }
        let isNew = editingID == nil
        var next = entries
        let now = Date()
        let saved: ApiEntry
        if let id = editingID, let i = next.firstIndex(where: { $0.id == id }) {
            let updated = ApiEntry.applyEdit(existing: next[i], draft: d, now: now)
            next[i] = updated
            saved = updated
        } else {
            let fresh = ApiEntry.applyEdit(existing: nil, draft: d, now: now)
            next.append(fresh)
            saved = fresh
        }
        let generation = lockGeneration
        saving = true
        defer { if generation == lockGeneration { saving = false } }
        guard await persistAsync(next, on: v, generation: generation, inlineEditError: true) else { return false }
        entries = next
        cancelEdit()
        revealAndSelect(saved.id)
        showToast((isNew ? "已保存「" : "已更新「") + saved.displayName + "」")
        return true
    }

    static func isWebURL(_ s: String) -> Bool {
        let url = s.trimmed
        guard url.utf8.count <= 2048, !url.contains(where: { $0.isWhitespace || "\\\"@?#".contains($0) }),
              url.rangeOfCharacter(from: .controlCharacters) == nil, let u = URL(string: url),
              let scheme = u.scheme?.lowercased(), let host = u.host?.lowercased(), !host.isEmpty,
              u.user == nil, u.password == nil, u.query == nil, u.fragment == nil else { return false }
        return scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host))
    }

    // MARK: import / settings

    func openImport(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard isUnlocked, draft == nil, !saving, importRequest == nil else { return }
        importError = nil
        openAddAfterImportDismiss = false
        importRequest = ImportRequest(candidates: EnvScanner.scan(home: homeDir, environment: environment, stored: entries))
    }

    func openPaste() {
        guard isUnlocked, draft == nil, !saving, importRequest == nil else { return }
        guard let text = NSPasteboard.general.string(forType: .string) else { showToast("剪贴板里没有文本。", severity: .error); return }
        do {
            let preview = try KeyPaste.preview(text, stored: entries)
            guard !preview.candidates.isEmpty else { showToast("没有可导入的 Key，请检查变量名和格式。", severity: .error); return }
            if preview.candidates.count == 1, preview.skipped == 0, preview.repeated == 0,
               let item = preview.candidates.first {
                if let existing = entries.first(where: { $0.key.trimmed == item.value }) {
                    revealAndSelect(existing.id)
                    showToast("这个 Key 已保存，已定位到原条目。", severity: .info)
                } else {
                    beginAdd()
                    draftChanged(.key, value: text, paste: true)
                }
                return
            }
            let summary = "识别 \(preview.candidates.count) 项，忽略 \(preview.skipped) 项，合并 \(preview.repeated) 项重复值。请核对后勾选导入。"
            importError = nil
            openAddAfterImportDismiss = false
            importRequest = ImportRequest(candidates: preview.candidates, summary: summary)
        } catch { showToast(error.localizedDescription, severity: .error) }
    }

    func dismissImport() {
        guard !saving else { return }
        importError = nil
        openAddAfterImportDismiss = false
        importRequest = nil
    }

    func addManuallyFromImport() {
        guard isUnlocked, !saving else { return }
        importError = nil
        openAddAfterImportDismiss = true
        importRequest = nil
    }

    func handleImportSheetDismissed() {
        importError = nil
        guard openAddAfterImportDismiss else { return }
        openAddAfterImportDismiss = false
        beginAdd()
    }

    func importSelected(_ list: [EnvCandidate]) async {
        guard let v = vault, !saving, let request = importRequest, !list.isEmpty else { return }
        importError = nil
        let available = Set(request.candidates.map(\.id))
        var seen = Set(entries.map { $0.key.trimmed })
        let added = list.filter { available.contains($0.id) && !$0.alreadyStored && seen.insert($0.value).inserted }
            .map(EnvScanner.toEntry)
        guard !added.isEmpty else { return }
        let next = entries + added
        let generation = lockGeneration
        saving = true
        defer { if generation == lockGeneration { saving = false } }
        guard await persistAsync(next, on: v, generation: generation, showErrorToast: false, inlineImportError: true) else { return }
        entries = next
        importError = nil
        openAddAfterImportDismiss = false
        importRequest = nil
        revealAndSelect(added.first?.id)
        showToast("已导入 \(added.count) 个 Key")
    }

    /// Persists an updated copy of settings before committing it in memory.
    /// Returns a user-facing error message when writing settings.json fails, or nil on success.
    @discardableResult
    func updateSettings(_ transform: (inout AppSettings) -> Void) -> String? {
        var candidate = settings
        transform(&candidate)
        if candidate == settings { return nil }
        do {
            try candidate.save(to: paths.settings)
            settings = candidate
            return nil
        } catch {
            objectWillChange.send()
            return "设置保存失败，已恢复之前的设置。"
        }
    }

    /// Turns Touch ID unlock on or off; returns an error message, or nil.
    func setQuickUnlock(_ on: Bool) -> String? {
        guard let v = vault else { return "先解锁密钥匣" }
        if on {
            do { try KeychainUnlock.store(v, paths: paths) } catch { return "存进钥匙串失败：" + error.localizedDescription }
        } else {
            KeychainUnlock.remove(paths)
        }
        if let err = updateSettings({ $0.quickUnlock = on }) {
            if on { KeychainUnlock.remove(paths) } else { try? KeychainUnlock.store(v, paths: paths) }
            return err
        }
        return nil
    }

    func changePassword(current: String, new: String, again: String) async -> PasswordChangeResult {
        guard let v = vault else {
            return PasswordChangeResult(outcome: .vaultLockedOrClosed, message: "先解锁密钥匣")
        }
        guard !saving, !exportingBackup, !restoringBackup else {
            return PasswordChangeResult(outcome: .validationFailed, message: "正在保存或处理备份，请稍候。")
        }
        if new.count < 8 {
            return PasswordChangeResult(outcome: .validationFailed, message: "新主密码至少 8 位。")
        }
        if new != again {
            return PasswordChangeResult(outcome: .validationFailed, message: "两次输入的新主密码不一样。")
        }
        if new.precomposedStringWithCanonicalMapping == current.precomposedStringWithCanonicalMapping {
            return PasswordChangeResult(outcome: .sameAsCurrent, message: "新主密码和当前的一样。")
        }
        let generation = lockGeneration
        let pending = await v.prepareChange(current: current, new: new).value
        guard generation == lockGeneration, vault === v, v.isOpen else {
            return PasswordChangeResult(outcome: .vaultLockedOrClosed, message: "密钥匣已锁定。")
        }
        guard let pending else {
            return PasswordChangeResult(outcome: .wrongCurrentPassword, message: "当前主密码不对。")
        }
        do {
            try await v.rekeyAsync(pending)
            guard generation == lockGeneration, vault === v, v.isOpen else {
                return PasswordChangeResult(outcome: .vaultLockedOrClosed, message: "密钥匣已锁定。")
            }
            if settings.quickUnlock {
                do { try KeychainUnlock.store(v, paths: paths) } catch {
                    _ = updateSettings { $0.quickUnlock = false }
                    KeychainUnlock.remove(paths)
                    return PasswordChangeResult(
                        outcome: .failedAfterRekey,
                        message: PasswordChangePolicy.describeRekeyError(error, afterRekey: true)
                    )
                }
            }
            return PasswordChangeResult(outcome: .succeeded, message: "主密码已修改。下次解锁请用新密码。")
        } catch VaultError.locked {
            return PasswordChangeResult(outcome: .vaultLockedOrClosed, message: "密钥匣已锁定。")
        } catch {
            return PasswordChangeResult(
                outcome: .failedBeforeRekey,
                message: PasswordChangePolicy.describeRekeyError(error)
            )
        }
    }

    func exportEncryptedBackup(to destination: URL) async -> (message: String, ok: Bool) {
        guard let v = vault else { return ("先解锁密钥匣", false) }
        guard !saving, !exportingBackup, !restoringBackup else { return ("正在保存或处理备份，请稍候。", false) }
        let generation = lockGeneration
        exportingBackup = true
        defer { if generation == lockGeneration { exportingBackup = false } }
        do {
            try await v.exportEncryptedBackupAsync(to: destination)
            guard generation == lockGeneration, vault === v, v.isOpen else { return ("密钥匣已锁定。", false) }
            return ("已导出加密备份：" + destination.path, true)
        } catch {
            return (Vault.describeExportError(error), false)
        }
    }

    func mergeFromBackupFile(url: URL, password: String) async -> (message: String, ok: Bool) {
        guard let v = vault else { return ("先解锁密钥匣", false) }
        guard !saving, !exportingBackup, !restoringBackup else { return ("正在保存或处理备份，请稍候。", false) }
        guard draft == nil else { return ("请先保存或取消当前编辑后再导入备份。", false) }
        guard !password.isEmpty else { return ("请输入该备份文件的主密码。", false) }
        let generation = lockGeneration
        restoringBackup = true
        saving = true // the main window stays clickable: no edit may start from the list we are about to extend
        defer { if generation == lockGeneration { restoringBackup = false; saving = false } }
        do {
            let incoming: [ApiEntry] = try await Task.detached(priority: .userInitiated) {
                let opened = try Vault.open(at: url, password: password)
                defer { opened.close() }
                return opened.data.entries
            }.value
            guard generation == lockGeneration, vault === v, v.isOpen else { return ("密钥匣已锁定。", false) }
            let result = Vault.mergeEntries(existing: entries, incoming: incoming)
            if result.addedCount == 0 {
                failedAttempts = 0
                let msg = incoming.isEmpty
                    ? "备份中没有需要合并的新条目。"
                    : "备份中的 \(result.skippedCount) 个条目均已存在，未做修改。"
                return (msg, true)
            }
            do {
                try await v.saveAsync(entries: result.merged, rotateBackup: true)
            } catch VaultError.locked {
                return ("密钥匣已锁定。", false)
            } catch {
                return ("保存失败，未更改密钥库。请检查磁盘空间、文件权限及 16 MiB 大小限制。", false)
            }
            guard generation == lockGeneration, vault === v, v.isOpen else { return ("密钥匣已锁定。", false) }
            failedAttempts = 0
            entries = result.merged
            if selection == nil { selection = filtered.first?.id }
            let msg = result.skippedCount > 0
                ? "已从备份合并 \(result.addedCount) 个条目（跳过 \(result.skippedCount) 个已存在条目）。"
                : "已从备份合并 \(result.addedCount) 个条目。"
            showToast("已从备份合并 \(result.addedCount) 个条目")
            return (msg, true)
        } catch VaultError.wrongPassword {
            failedAttempts += 1
            try? await Task.sleep(for: .milliseconds(min(failedAttempts, 6) * 300)) // slow down guessing
            return ("备份主密码不对，再试一次。", false)
        } catch VaultError.locked {
            return ("密钥匣已锁定。", false)
        } catch {
            return (Vault.describeOpenError(error), false)
        }
    }

    func replaceFromBackupFile(url: URL, password: String) async -> (message: String, ok: Bool) {
        guard let v = vault else { return ("先解锁密钥匣", false) }
        guard !saving, !exportingBackup, !restoringBackup else { return ("正在保存或处理备份，请稍候。", false) }
        guard draft == nil else { return ("请先保存或取消当前编辑后再恢复备份。", false) }
        guard !password.isEmpty else { return ("请输入该备份文件的主密码。", false) }
        let generation = lockGeneration
        restoringBackup = true
        saving = true // an edit saved from the old list right after the swap would overwrite the restored entries
        defer { if generation == lockGeneration { restoringBackup = false; saving = false } }
        do {
            let result = try await v.replaceFromFileAsync(at: url, password: password)
            guard generation == lockGeneration, vault === v, v.isOpen else { return ("密钥匣已锁定。", false) }
            failedAttempts = 0
            cancelTest()
            hideReveal()
            entries = v.data.entries
            search = ""
            entryFilter = .all
            selection = filtered.first?.id
            var message = "已从备份替换当前密钥库（共 \(result.entryCount) 个条目），原文件已备存为 vault.json.bak。"
            if result.keyChanged && settings.quickUnlock {
                do {
                    try KeychainUnlock.store(v, paths: paths)
                } catch {
                    _ = updateSettings { $0.quickUnlock = false }
                    KeychainUnlock.remove(paths)
                    message += " 钥匙串更新失败，已关闭免密解锁。"
                }
            }
            showToast("已从加密备份替换密钥库")
            return (message, true)
        } catch VaultError.wrongPassword {
            failedAttempts += 1
            try? await Task.sleep(for: .milliseconds(min(failedAttempts, 6) * 300)) // slow down guessing
            return ("备份主密码不对，再试一次。", false)
        } catch VaultError.locked {
            return ("密钥匣已锁定。", false)
        } catch {
            return (Vault.describeOpenError(error), false)
        }
    }

    func showToast(_ text: String, severity: ToastSeverity = .success) {
        toast = ToastMessage(text: text, severity: severity)
        if #available(macOS 14, *) { AccessibilityNotification.Announcement(text).post() }
        toastTask?.cancel()
        let visible: Duration = severity == .error ? .seconds(6) : .seconds(3.5) // errors take longer to read and act on
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: visible)
            if !Task.isCancelled { self?.toast = nil }
        }
    }
}
