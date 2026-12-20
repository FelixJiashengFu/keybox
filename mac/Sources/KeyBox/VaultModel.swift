import AppKit
import KeyBoxCore
import LocalAuthentication
import SwiftUI

struct ImportRequest: Identifiable {
    let id = UUID()
    let candidates: [EnvCandidate]
    var summary: String? = nil
}

enum PendingEditAction {
    case cancelEdit
    case lock
    case closeWindow(NSWindow)
    case quit
}

/// Everything the window shows, and every action its buttons take. Mirrors MainWindow.xaml.cs.
@MainActor
final class VaultModel: ObservableObject {
    let paths: DataPaths
    /// Where ~/.zshrc and friends are read and written (the snapshot run points it at a temp folder).
    var homeDir = FileManager.default.homeDirectoryForCurrentUser
    /// Seconds before the idle lock, overriding settings (snapshot run only).
    var idleLimitOverride: TimeInterval?

    @Published var settings: AppSettings { didSet { if settings != oldValue { settings.save(to: paths.settings) } } }
    @Published private(set) var vault: Vault?
    @Published private(set) var entries: [ApiEntry] = []
    @Published var selection: ApiEntry.ID? { didSet { if selection != oldValue { revealed = false; cancelTest() } } }
    @Published var search = "" { didSet { keepSelectionVisible() } }

    @Published var draft: ApiEntry?
    @Published private(set) var editingID: String?
    @Published var editError: String?
    @Published var keyGuessHint: String?
    @Published var draftRecovered = false
    @Published var pendingEditAction: PendingEditAction?
    var draftConflict: Bool { fill.conflict }

    @Published var lockMessage: String?
    @Published var lockError: String?
    @Published private(set) var busy = false

    @Published var toast: String?
    @Published var revealed = false
    @Published private(set) var testing = false
    @Published private(set) var testResult: TestResult?
    @Published var importRequest: ImportRequest?
    @Published private(set) var shellRevision = 0

    private var fill = DraftFill(ApiEntry())
    private var editBaseline: ApiEntry?
    private let draftStash = DraftStash()
    private var lockGeneration = UUID()
    private var failedAttempts = 0
    private var lastActivity = Date()
    private var idleTimer: Timer?
    private var toastTask: Task<Void, Never>?
    private var revealTask: Task<Void, Never>?
    private var testTask: Task<Void, Never>?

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

    var filtered: [ApiEntry] {
        let zh = Locale(identifier: "zh_CN")
        return entries.filter { $0.matches(search) }
            .sorted {
                if $0.pinned != $1.pinned { return $0.pinned }
                return $0.displayName.compare($1.displayName, locale: zh) == .orderedAscending
            }
    }

    var selected: ApiEntry? { entries.first { $0.id == selection } }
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
        let url = paths.vault
        do {
            let opened = try await Task.detached { try Vault.create(at: url, password: password) }.value
            busy = false
            guard generation == lockGeneration else { opened.close(); return }
            didUnlock(opened)
            showToast("密钥匣已创建，开始添加你的第一个 Key 吧")
        } catch {
            busy = false
            lockError = "创建失败：" + error.localizedDescription
        }
    }

    func unlock(password: String) async {
        guard !busy, !isUnlocked else { return }
        let generation = lockGeneration
        if password.isEmpty { lockError = "请输入主密码。"; return }
        busy = true
        lockError = nil
        let url = paths.vault
        do {
            let opened = try await Task.detached { try Vault.open(at: url, password: password) }.value
            busy = false
            guard generation == lockGeneration else { opened.close(); return }
            failedAttempts = 0
            didUnlock(opened)
        } catch VaultError.wrongPassword {
            failedAttempts += 1
            try? await Task.sleep(nanoseconds: UInt64(min(failedAttempts, 6)) * 300_000_000) // slow down guessing
            busy = false
            lockError = "主密码不对，再试一次。"
        } catch {
            busy = false
            lockError = "打不开密钥库文件：" + error.localizedDescription
        }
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
        guard generation == lockGeneration else { return }
        guard let opened = KeychainUnlock.open(paths) else {
            settings.quickUnlock = false
            lockError = "免密解锁已失效（主密码可能改过），请输入主密码。"
            return
        }
        didUnlock(opened)
    }

    private func didUnlock(_ opened: Vault) {
        vault = opened
        entries = opened.data.entries
        search = ""
        lockMessage = nil
        lockError = nil
        lastActivity = Date()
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

    func lock(_ reason: String? = nil, stashDirtyDraft: Bool = false) {
        lockGeneration = UUID()
        if case .quit = pendingEditAction {
            NSApp.reply(toApplicationShouldTerminate: false)
        }
        pendingEditAction = nil
        guard let v = vault else {
            if !stashDirtyDraft { draftStash.clear() }
            return
        }
        cancelTest()
        SecureClipboard.clearIfOurs()
        if stashDirtyDraft, hasUnsavedDraft, let draft, let editBaseline {
            draftStash.stash(vault: v, editingID: editingID, draft: draft, baseline: editBaseline)
        } else {
            draftStash.clear()
        }
        cancelEdit()
        importRequest = nil
        revealTask?.cancel()
        toastTask?.cancel()
        v.close()
        vault = nil
        entries = []
        search = ""
        selection = nil
        revealed = false
        toast = nil
        lockMessage = reason
    }

    func clearStashedDraft() {
        draftStash.clear()
    }

    func noteActivity() { lastActivity = Date() }

    private func checkIdle() {
        guard isUnlocked else { return }
        let limit = idleLimitOverride ?? TimeInterval(settings.autoLockMinutes * 60)
        guard limit > 0, Date().timeIntervalSince(lastActivity) >= limit else { return }
        lock(settings.autoLockMinutes > 0 ? "空闲 \(settings.autoLockMinutes) 分钟，已自动锁定" : "已自动锁定",
             stashDirtyDraft: true)
    }

    // MARK: list

    private func persist(inlineEditError: Bool = false) -> Bool {
        guard let v = vault else { return false }
        let previous = v.data.entries
        v.data.entries = entries
        do { try v.save(); return true } catch {
            entries = previous
            v.data.entries = previous
            if inlineEditError {
                editError = "保存失败：无法写入密钥库，您的修改已保留，请检查磁盘空间、文件权限和大小限制后重试。"
            } else {
                showToast("保存失败，已撤回本次更改。请检查密钥库大小和文件权限。")
            }
            return false
        }
    }

    private func keepSelectionVisible() {
        let list = filtered
        if let s = selection, list.contains(where: { $0.id == s }) { return }
        selection = list.first?.id
    }

    func delete(_ e: ApiEntry) {
        guard isUnlocked, draft == nil, entry(e.id) == e else { return }
        let index = filtered.firstIndex { $0.id == e.id } ?? 0
        entries.removeAll { $0.id == e.id }
        guard persist() else { return }
        let after = filtered
        selection = after.isEmpty ? nil : after[min(index, after.count - 1)].id
        showToast("已删除「\(e.displayName)」")
    }

    func togglePin(_ e: ApiEntry) {
        guard isUnlocked, draft == nil, let i = entries.firstIndex(where: { $0.id == e.id }) else { return }
        entries[i].pinned.toggle()
        let pinned = entries[i].pinned
        guard persist() else { return }
        selection = e.id
        showToast(pinned ? "已置顶「\(e.displayName)」，排在列表最前" : "已取消置顶「\(e.displayName)」")
    }

    // MARK: copy / reveal / test

    func copyKey(_ e: ApiEntry) { copySecret(e, e.key, "「\(e.displayName)」的 Key") }
    func copyExport(_ e: ApiEntry) { copySecret(e, Snippets.bash(e.envVar, e.key), " export 命令") }
    func copyDotEnv(_ e: ApiEntry) { copySecret(e, Snippets.dotEnv(e.envVar, e.key), " .env 行") }

    private func copySecret(_ e: ApiEntry, _ text: String, _ what: String) {
        guard isUnlocked, draft == nil, let saved = entry(e.id), saved.key == e.key, saved.envVar == e.envVar else { return }
        guard !text.isEmpty else { showToast("变量名或值不适合生成该命令。"); return }
        guard SecureClipboard.copySecret(text, clearAfter: settings.clipboardSeconds) else {
            showToast("未能写入剪贴板，请重试。")
            return
        }
        if let i = entries.firstIndex(where: { $0.id == e.id }) {
            entries[i].lastCopied = Date()
            if !persist() { showToast("已复制，未能保存复制时间。"); return }
        }
        let s = settings.clipboardSeconds
        showToast(s > 0 ? "已复制\(what)，\(s) 秒后自动从剪贴板清除" : "已复制\(what)")
    }

    func copyPlain(_ text: String, _ what: String) {
        guard isUnlocked else { return }
        SecureClipboard.copyPlain(text)
        showToast("已复制" + what)
    }

    func toggleReveal() {
        revealed.toggle()
        revealTask?.cancel()
        guard revealed else { return }
        revealTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if !Task.isCancelled { self?.revealed = false }
        }
    }

    func test(_ e: ApiEntry, confirmedOrigin: String? = nil) {
        guard isUnlocked, selected == e, KeyTester.canTest(e),
              KeyTester.confirmationTarget(e) == confirmedOrigin else { return }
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

    func zshrcStatus(_ e: ApiEntry) -> String {
        _ = shellRevision
        guard EnvScanner.isSecretName(e.envVar) else { return "仅允许将密钥变量（如 *_API_KEY、*_TOKEN）写入 ~/.zshrc" }
        guard let current = ShellProfile.value(of: e.envVar, in: zshrcURL) else { return "~/.zshrc 里还没有 \(e.envVar)" }
        return current == e.key ? "✓ ~/.zshrc 里的 \(e.envVar) 就是这个 Key" : "~/.zshrc 里的 \(e.envVar) 是另一个值"
    }

    func writeToZshrc(_ e: ApiEntry) {
        guard isUnlocked, let current = selected, current.id == e.id,
              current.key == e.key, current.envVar == e.envVar else { return }
        do {
            try ShellProfile.set(e.envVar, to: e.key, in: zshrcURL)
            shellRevision += 1
            showToast("已写入 ~/.zshrc，新开的终端生效")
        } catch {
            showToast("写入失败：" + error.localizedDescription)
        }
    }

    // MARK: add / edit

    func beginAdd() {
        guard isUnlocked, draft == nil else { return }
        startEdit(ApiEntry(), editing: nil)
    }

    func beginEdit(_ e: ApiEntry) {
        guard isUnlocked, draft == nil else { return }
        selection = e.id
        startEdit(e, editing: e.id)
    }

    private func startEdit(_ e: ApiEntry, editing id: String?, baseline: ApiEntry? = nil, recovered: Bool = false) {
        cancelTest()
        revealed = false
        editingID = id
        editBaseline = baseline ?? e
        fill = DraftFill(e)
        editError = nil
        keyGuessHint = nil
        draftRecovered = recovered
        draft = e
    }

    func cancelEdit() {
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
        if hasUnsavedDraft {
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

    func confirmSaveAndProceed() {
        guard let action = pendingEditAction else { return }
        pendingEditAction = nil
        guard saveDraft() else {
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
    func saveDraft() -> Bool {
        guard var d = draft, isUnlocked else { return false }
        editError = nil
        if let error = validate(d) { editError = error; return false }
        if d.name.trimmed.isEmpty { d.name = d.displayName }
        let isNew = editingID == nil
        let saved: ApiEntry
        if let id = editingID, let i = entries.firstIndex(where: { $0.id == id }) {
            entries[i].copyFields(from: d)
            entries[i].updated = Date()
            saved = entries[i]
        } else {
            var fresh = ApiEntry()
            fresh.copyFields(from: d)
            entries.append(fresh)
            saved = fresh
        }
        guard persist(inlineEditError: true) else { return false }
        cancelEdit()
        if !filtered.contains(where: { $0.id == saved.id }) { search = "" }
        selection = saved.id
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
        guard isUnlocked, draft == nil, importRequest == nil else { return }
        importRequest = ImportRequest(candidates: EnvScanner.scan(home: homeDir, environment: environment, stored: entries))
    }

    func openPaste() {
        guard isUnlocked, draft == nil, importRequest == nil else { return }
        guard let text = NSPasteboard.general.string(forType: .string) else { showToast("剪贴板里没有文本。"); return }
        do {
            let preview = try KeyPaste.preview(text, stored: entries)
            guard !preview.candidates.isEmpty else { showToast("没有可导入的 Key，请检查变量名和格式。"); return }
            if preview.candidates.count == 1, preview.skipped == 0, preview.repeated == 0,
               let item = preview.candidates.first {
                if let existing = entries.first(where: { $0.key.trimmed == item.value }) {
                    search = ""
                    selection = existing.id
                    showToast("这个 Key 已保存，已定位到原条目。")
                } else {
                    beginAdd()
                    draftChanged(.key, value: text, paste: true)
                }
                return
            }
            let summary = "识别 \(preview.candidates.count) 项，忽略 \(preview.skipped) 项，合并 \(preview.repeated) 项重复值。请核对后勾选导入。"
            importRequest = ImportRequest(candidates: preview.candidates, summary: summary)
        } catch { showToast(error.localizedDescription) }
    }

    func importSelected(_ list: [EnvCandidate]) {
        guard isUnlocked, let request = importRequest, !list.isEmpty else { return }
        let available = Set(request.candidates.map(\.id))
        var seen = Set(entries.map { $0.key.trimmed })
        let added = list.filter { available.contains($0.id) && !$0.alreadyStored && seen.insert($0.value).inserted }
            .map(EnvScanner.toEntry)
        guard !added.isEmpty else { return }
        entries.append(contentsOf: added)
        guard persist() else { return }
        importRequest = nil
        search = ""
        selection = added.first?.id
        showToast("已导入 \(added.count) 个 Key")
    }

    /// Turns Touch ID unlock on or off; returns an error message, or nil.
    func setQuickUnlock(_ on: Bool) -> String? {
        guard let v = vault else { return "先解锁密钥匣" }
        if on {
            do { try KeychainUnlock.store(v, paths: paths) } catch { return "存进钥匙串失败：" + error.localizedDescription }
        } else {
            KeychainUnlock.remove(paths)
        }
        settings.quickUnlock = on
        return nil
    }

    func changePassword(current: String, new: String, again: String) async -> (message: String, ok: Bool) {
        guard let v = vault else { return ("先解锁密钥匣", false) }
        if new.count < 8 { return ("新主密码至少 8 位。", false) }
        if new != again { return ("两次输入的新主密码不一样。", false) }
        if new == current { return ("新主密码和当前的一样。", false) }
        let pending = await v.prepareChange(current: current, new: new).value
        guard vault === v, v.isOpen else { return ("密钥匣已锁定。", false) }
        guard let pending else { return ("当前主密码不对。", false) }
        do {
            try v.rekey(pending)
            if settings.quickUnlock {
                do { try KeychainUnlock.store(v, paths: paths) } catch {
                    settings.quickUnlock = false
                    KeychainUnlock.remove(paths)
                    return ("主密码已修改。钥匙串更新失败，已关闭免密解锁。", true)
                }
            }
            return ("主密码已修改。下次解锁请用新密码。", true)
        } catch {
            return ("保存失败：" + error.localizedDescription, false)
        }
    }

    func showToast(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { self?.toast = nil }
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
