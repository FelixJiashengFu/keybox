import AppKit
import KeyBoxCore
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject var model: VaultModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if model.isUnlocked { MainView() } else { LockView() }
        }
        .frame(minWidth: 820, minHeight: 540)
        .overlay(alignment: .bottom) {
            // The animation belongs to the toast alone. On the whole window it also animated the list,
            // buttons and page that change in the same moment.
            ZStack(alignment: .bottom) {
                if let toast = model.toast {
                    ToastView(toast: toast)
                        .padding(.bottom, 22)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion || !model.isUnlocked ? nil : .easeOut(duration: 0.2), value: model.toast)
            .allowsHitTesting(false) // never block a button underneath
        }
        .background {
            WindowCloseGuard(model: model)
            if #available(macOS 14, *) { SettingsOpener() }
        }
        .alert("有未保存的更改", isPresented: Binding(
            get: { model.pendingEditAction != nil },
            set: { if !$0 { model.dismissUnsavedPrompt() } }
        )) {
            Button("保存") { Task { await model.confirmSaveAndProceed() } }
            Button("继续编辑", role: .cancel) { model.dismissUnsavedPrompt() }
            Button("放弃更改", role: .destructive) { model.confirmDiscardAndProceed() }
        } message: {
            Text(model.unsavedPromptMessage)
        }
    }
}

/// Intercepts window close clicks (red button / ⌘W) so dirty edits prompt before closing.
private struct WindowCloseGuard: NSViewRepresentable {
    let model: VaultModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { context.coordinator.attach(to: view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.delegate.model = model
        DispatchQueue.main.async { context.coordinator.attach(to: nsView.window) }
    }

    @MainActor
    final class Coordinator {
        let delegate: WindowCloseDelegate
        private weak var attachedWindow: NSWindow?

        init(model: VaultModel) {
            delegate = WindowCloseDelegate(model: model)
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

private final class WindowCloseDelegate: NSObject, NSWindowDelegate {
    weak var model: VaultModel?
    weak var original: NSWindowDelegate?

    init(model: VaultModel) {
        self.model = model
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        MainActor.assumeIsolated {
            if let model, model.hasUnsavedDraft {
                model.requestCloseWindow(sender)
                return false
            }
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

/// Hands SwiftUI's openSettings action to the model (the snapshot run uses it; on macOS 14+ the old
/// showSettingsWindow: selector no longer opens the Settings scene).
@available(macOS 14, *)
private struct SettingsOpener: View {
    @EnvironmentObject var model: VaultModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Color.clear.onAppear { model.openSettings = { openSettings() } }
    }
}

/// Toolbar button for Settings (also in the app menu as 设置… ⌘,).
struct SettingsButton: View {
    var body: some View {
        if #available(macOS 14, *) {
            SettingsLink { Label("设置", systemImage: "gearshape") }
                .help("设置（⌘,）")
        } else {
            Button {
                NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
            } label: {
                Label("设置", systemImage: "gearshape")
            }
            .help("设置（⌘,）")
        }
    }
}

struct LockView: View {
    @EnvironmentObject var model: VaultModel
    @State private var password = ""
    @State private var confirm = ""
    @State private var backupRestoreURL: URL?
    @FocusState private var focused: Focus?

    private enum Focus { case password, confirm }
    private var creating: Bool { model.isCreating }

    // Requesting NSApp.applicationIconImage can synchronously block the first window on
    // IconServices. Load our own PNG once and keep swift run usable without a bundle.
    private static let lockIcon: Image = {
        if let url = Bundle.main.url(forResource: "VaultIcon", withExtension: "png"),
           let image = NSImage(contentsOf: url) { return Image(nsImage: image) }
        return Image(systemName: "key.fill")
    }()

    var body: some View {
        VStack(spacing: 0) {
            Self.lockIcon
                .resizable()
                .frame(width: 78, height: 78)
                .accessibilityHidden(true)
            Text("密钥匣")
                .font(.system(size: 28, weight: .semibold, design: .rounded))
                .padding(.top, 4)
            Text(model.lockMessage ?? (creating ? "第一次使用：先设置一个主密码" : "输入主密码解锁"))
                .foregroundStyle(.secondary)
                .padding(.top, 4)
                .padding(.bottom, 20)

            VStack(alignment: .leading, spacing: 6) {
                Text("主密码").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Group {
                        if model.lockPasswordRevealed {
                            TextField("", text: $password)
                        } else {
                            SecureField("", text: $password)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .privacySensitive()
                    .focused($focused, equals: .password)
                    .disabled(model.busy)
                    .onSubmit {
                        if creating && confirm.isEmpty {
                            focused = .confirm
                        } else {
                            submit()
                        }
                    }
                    Button { model.lockPasswordRevealed.toggle() } label: {
                        Image(systemName: model.lockPasswordRevealed ? "eye.slash" : "eye")
                    }
                    .controlSize(.large)
                    .modifier(VaultAction(prominent: false, round: true))
                    .disabled(model.busy)
                    .help(model.lockPasswordRevealed ? "隐藏" : "显示")
                    .accessibilityLabel(model.lockPasswordRevealed ? "隐藏主密码" : "显示主密码")
                }
                if creating {
                    Text("再输入一次").font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                    HStack(spacing: 6) {
                        Group {
                            if model.lockConfirmRevealed {
                                TextField("", text: $confirm)
                            } else {
                                SecureField("", text: $confirm)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.large)
                        .privacySensitive()
                        .focused($focused, equals: .confirm)
                        .disabled(model.busy)
                        .onSubmit(submit)
                        Button { model.lockConfirmRevealed.toggle() } label: {
                            Image(systemName: model.lockConfirmRevealed ? "eye.slash" : "eye")
                        }
                        .controlSize(.large)
                        .modifier(VaultAction(prominent: false, round: true))
                        .disabled(model.busy)
                        .help(model.lockConfirmRevealed ? "隐藏" : "显示")
                        .accessibilityLabel(model.lockConfirmRevealed ? "隐藏确认主密码" : "显示确认主密码")
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Label(
                            password.count >= 8
                                ? "已满足至少 8 位（\(password.count) 位）"
                                : (password.isEmpty ? "至少 8 位字符" : "至少 8 位字符（还差 \(8 - password.count) 位）"),
                            systemImage: password.count >= 8 ? "checkmark.circle.fill" : "circle"
                        )
                        .font(.caption)
                        .foregroundStyle(password.count >= 8 ? .green : Color.secondary)

                        Label(
                            confirm.isEmpty ? "两次输入一致" : (password == confirm ? "两次输入一致" : "两次输入不一致"),
                            systemImage: confirm.isEmpty ? "circle" : (password == confirm ? "checkmark.circle.fill" : "xmark.circle.fill")
                        )
                        .font(.caption)
                        .foregroundStyle(confirm.isEmpty ? Color.secondary : (password == confirm ? .green : .red))
                    }
                    .padding(.top, 4)
                }
                if !creating, let recovery = model.lockRecovery {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.circle")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.red)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("无法读取 vault.json")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.red)
                                Text(recovery.message + (recovery.canRestore
                                     ? " 自动备份（vault.json.bak）可用，可直接恢复。"
                                     : " 未找到可用的自动备份（vault.json.bak）。"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        HStack(spacing: 8) {
                            if recovery.canRestore {
                                Button(action: restoreBackup) {
                                    Label("从备份恢复", systemImage: "arrow.counterclockwise")
                                        .font(.caption.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                }
                                .modifier(VaultAction(prominent: false))
                                .tint(.accentColor)
                                .controlSize(.regular)
                                .disabled(model.busy)
                            }
                            Button {
                                model.revealDataFolder()
                            } label: {
                                Label("在访达中显示", systemImage: "folder")
                                    .font(.caption.weight(.medium))
                                    .frame(maxWidth: .infinity)
                            }
                            .modifier(VaultAction(prominent: false))
                            .controlSize(.regular)
                        }

                        Button(action: pickBackupFile) {
                            Label("从加密备份恢复…", systemImage: "doc.badge.arrow.up")
                                .font(.caption.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .modifier(VaultAction(prominent: false))
                        .controlSize(.regular)
                        .disabled(model.busy)

                        Text("恢复前会将损坏的文件另存为备份副本。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .modifier(NoticeSurface(color: .red))
                    .padding(.top, 8)
                }

                if let error = model.lockError {
                    Text(error).foregroundStyle(.red).font(.callout).padding(.top, 6)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(action: submit) {
                    HStack(spacing: 8) {
                        if model.busy {
                            ProgressView().controlSize(.small)
                        }
                        Text(model.busy ? (creating ? "正在创建…" : "正在解锁…") : (creating ? "创建密钥匣" : "解锁"))
                    }
                    .frame(maxWidth: .infinity)
                }
                .modifier(VaultAction())
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy)
                .padding(.top, 14)

                if model.quickUnlockReady {
                    Button {
                        Task { await model.quickUnlock() }
                    } label: {
                        Label("用 \(model.biometryName) 解锁", systemImage: "touchid").frame(maxWidth: .infinity)
                    }
                    .modifier(VaultAction(prominent: false))
                    .controlSize(.large)
                    .disabled(model.busy)
                }
                if creating {
                    Button(action: pickBackupFile) {
                        Text("从加密备份恢复…")
                            .frame(maxWidth: .infinity)
                    }
                    .modifier(VaultAction(prominent: false))
                    .controlSize(.large)
                    .disabled(model.busy)
                    .padding(.top, 8)

                    Text("主密码只用来在这台 Mac 上加密你的 Key（AES-256-GCM），不会保存在任何地方。忘记它就再也打不开密钥匣，请记牢。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)
                }
            }
            .frame(width: 320)
        }
        .padding(.horizontal, 34)
        .padding(.vertical, 25)
        .modifier(VaultSurface(radius: 30))
        .shadow(color: .black.opacity(0.12), radius: 28, y: 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(VaultBackdrop())
        .onAppear {
            model.lockPasswordRevealed = false
            model.lockConfirmRevealed = false
            focused = .password
            // Offer Touch ID right away when the app opens (not again after a manual lock).
            if model.quickUnlockReady && !model.autoQuickUnlockTried {
                model.autoQuickUnlockTried = true
                Task { await model.quickUnlock() }
            }
        }
        .onDisappear {
            model.lockPasswordRevealed = false
            model.lockConfirmRevealed = false
        }
        .sheet(isPresented: Binding(
            get: { backupRestoreURL != nil },
            set: { if !$0 { backupRestoreURL = nil } }
        )) {
            if let url = backupRestoreURL {
                BackupRestoreSheet(url: url, mode: .locked(replacingExisting: !creating)) { backupPassword, _ in
                    await model.restoreFromBackupFile(url: url, password: backupPassword)
                }
            }
        }
    }

    private func pickBackupFile() {
        guard !model.busy else { return }
        let panel = NSOpenPanel()
        panel.title = "选择加密备份文件"
        panel.allowedContentTypes = BackupRestoreSheet.fileTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        backupRestoreURL = url
    }

    private func submit() {
        guard !model.busy else { return }
        Task {
            if creating {
                await model.create(password: password, confirm: confirm)
            } else {
                await model.unlock(password: password)
                if !model.isUnlocked && model.lockRecovery == nil {
                    password = ""
                    focused = .password
                }
            }
        }
    }

    private func restoreBackup() {
        guard !model.busy else { return }
        Task {
            await model.restoreFromBackup(password: password)
            if model.isUnlocked || model.lockError != nil { password = "" }
        }
    }
}

struct MainView: View {
    @EnvironmentObject var model: VaultModel
    @State private var searchPresented = false

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 380)
        } detail: {
            Group {
                if model.draft != nil {
                    // Not Binding($model.draft): that binding force-unwraps, and the edit view still reads it
                    // once more in the update that sets draft to nil (Save / Cancel), which crashed.
                    EditView(draft: Binding(get: { model.draft ?? ApiEntry() },
                                            set: { if model.draft != nil && !model.saving { model.draft = $0 } }))
                } else if let entry = model.selected {
                    DetailView(entry: entry).id(entry.id)
                } else {
                    EmptyStateView()
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                ClipboardBannerOverlay(countdown: model.countdown) { model.clearClipboardNow() }
            }
        }
        .modifier(SearchableSidebarModifier(text: $model.search, isPresented: $searchPresented, prompt: "搜索名称、服务商、变量名"))
        .onChangeCompat(of: model.searchFocusToken) { _ in
            guard model.isUnlocked, model.draft == nil else { return }
            searchPresented = true
            Task { @MainActor in
                focusSidebarSearchField()
            }
        }
        .onChangeCompat(of: model.draft != nil) { editing in
            // On macOS 26 an empty search field that is still presented takes the cursor back from the edit form,
            // and the key pasted next would end up in the search field. The search text itself stays.
            if editing { searchPresented = false }
        }
        .onSubmit(of: .search) {
            if let e = model.selected { model.copyKey(e) }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { model.beginAdd() } label: { Label("新增", systemImage: "plus") }
                    .help("新增 API Key（⌘N）")
                    .disabled(model.draft != nil || model.saving)
                Button { model.openPaste() } label: { Label("智能粘贴", systemImage: "doc.on.clipboard") }
                    .help("粘贴 Key、请求头、.env 或 JSON，预览后导入（⇧⌘V）")
                    .disabled(model.draft != nil || model.saving)
                Button { model.openImport() } label: { Label("从环境变量导入", systemImage: "square.and.arrow.down") }
                    .help("把 ~/.zshrc 等文件里已有的 Key 收进来（⇧⌘I）")
                    .disabled(model.draft != nil || model.saving)
                SettingsButton()
                Button { model.requestLock() } label: { Label("锁定", systemImage: "lock") }
                    .help("立即锁定（⌘L）")
            }
        }
        .sheet(item: $model.importRequest, onDismiss: { model.handleImportSheetDismissed() }) { request in
            ImportSheet(request: request)
        }
        .confirmationDialog("删除「\(model.pendingDelete?.displayName ?? "")」？", isPresented: Binding(
            get: { model.pendingDelete != nil }, set: { if !$0 { model.pendingDelete = nil } }), presenting: model.pendingDelete) { item in
            Button("删除", role: .destructive) { Task { await model.delete(item) } }
        } message: { _ in Text("删除后无法恢复。") }
    }
}

private struct ClipboardBannerOverlay: View {
    @ObservedObject var countdown: CountdownState
    let onClear: () -> Void

    var body: some View {
        if let banner = countdown.clipboardBanner {
            ClipboardBannerView(banner: banner, onClear: onClear)
                .padding(.horizontal, 28)
                .padding(.top, 12)
                .padding(.bottom, 4)
        }
    }
}

private struct SearchableSidebarModifier: ViewModifier {
    @Binding var text: String
    @Binding var isPresented: Bool
    let prompt: String

    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.searchable(text: $text, isPresented: $isPresented, placement: .sidebar, prompt: prompt)
        } else {
            content.searchable(text: $text, placement: .sidebar, prompt: prompt)
        }
    }
}

@MainActor
private func focusSidebarSearchField() {
    guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
    if let items = window.toolbar?.items {
        for item in items {
            if let searchItem = item as? NSSearchToolbarItem {
                searchItem.beginSearchInteraction()
                window.makeFirstResponder(searchItem.searchField)
                searchItem.searchField.selectText(nil)
                return
            }
            if let view = item.view, let field = findSearchField(in: view) {
                window.makeFirstResponder(field)
                field.selectText(nil)
                return
            }
        }
    }
    let root = window.contentView?.superview ?? window.contentView
    if let root, let field = findSearchField(in: root) {
        window.makeFirstResponder(field)
        field.selectText(nil)
    }
}

@MainActor
private func findSearchField(in view: NSView) -> NSSearchField? {
    if let field = view as? NSSearchField, !field.isHiddenOrHasHiddenAncestor, field.isEnabled {
        return field
    }
    for subview in view.subviews {
        if let found = findSearchField(in: subview) {
            return found
        }
    }
    return nil
}

/// See `VaultModel.rowGeneration`. The selection still uses the entry's own id, through the row's tag.
private struct SidebarRow: Identifiable {
    struct ID: Hashable {
        let generation: Int
        let entry: ApiEntry.ID
    }
    let id: ID
    let entry: ApiEntry
}

struct SidebarView: View {
    @EnvironmentObject var model: VaultModel

    var body: some View {
        let items = model.filtered
        let rows = items.map { SidebarRow(id: .init(generation: model.rowGeneration, entry: $0.id), entry: $0) }
        ScrollViewReader { proxy in
            List(rows, selection: $model.selection) { row in
                EntryRow(entry: row.entry).tag(row.entry.id)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if let id = ids.first, let e = model.entry(id) {
                    Button(e.pinLabel) { Task { await model.togglePin(e) } }
                    Divider()
                    Button("复制 API Key") { model.copyKey(e) }
                    Button("编辑") { model.beginEdit(e) }
                    Button("以此新建（保留配置）") { model.beginDuplicate(e) }
                    Divider()
                    Button("删除", role: .destructive) { model.requestDelete(e) }
                }
            } primaryAction: { ids in
                if let id = ids.first, let e = model.entry(id) { model.copyKey(e) }
            }
            .onDeleteCommand { if let e = model.selected { model.requestDelete(e) } }
            .onChangeCompat(of: model.rowGeneration) { generation in
                // Not under someone typing a search: on macOS 15 the search field would scroll away with the list.
                guard let id = model.selection, !isEditingSearch else { return }
                proxy.scrollTo(SidebarRow.ID(generation: generation, entry: id), anchor: .center)
            }
        }
        .disabled(model.draft != nil || model.saving)
        .safeAreaInset(edge: .top, spacing: 0) {
            if !model.entries.isEmpty {
                let stats = model.vaultStats
                let filters = visibleFilters(for: stats)
                FlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(filters) { f in
                        Button(filterLabel(for: f, stats: stats)) { model.entryFilter = f }
                            .modifier(VaultAction(prominent: model.entryFilter == f))
                            .controlSize(.small)
                            .accessibilityAddTraits(model.entryFilter == f ? .isSelected : [])
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .disabled(model.draft != nil || model.saving)
            }
        }
        .overlay {
            if items.isEmpty {
                VStack(spacing: 10) {
                    Text(EntryFilterCopy.sidebarEmptyHint(
                        totalEntries: model.entries.count,
                        query: model.search,
                        filter: model.entryFilter
                    ))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if !model.entries.isEmpty && EntryFilterCopy.isFiltered(query: model.search, filter: model.entryFilter) {
                        Button("重置筛选") { model.resetFilters() }
                            .modifier(VaultAction(prominent: false))
                            .controlSize(.small)
                            .disabled(model.draft != nil || model.saving)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .safeAreaInset(edge: .bottom) {
            Text(footerText)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 8)
        }
    }

    private var isEditingSearch: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.delegate is NSSearchField
    }

    private func visibleFilters(for stats: VaultStats) -> [EntryFilter] {
        var filters: [EntryFilter] = [.all, .pinned, .testable]
        if stats.stale > 0 || model.entryFilter == .stale { filters.append(.stale) }
        if stats.missingEnvVar > 0 || model.entryFilter == .missingEnvVar { filters.append(.missingEnvVar) }
        return filters
    }

    private func filterLabel(for filter: EntryFilter, stats: VaultStats) -> String {
        switch filter {
        case .stale: return stats.stale > 0 ? "\(filter.label) \(stats.stale)" : filter.label
        case .missingEnvVar: return stats.missingEnvVar > 0 ? "\(filter.label) \(stats.missingEnvVar)" : filter.label
        default: return filter.label
        }
    }

    private var footerText: String {
        guard !model.entries.isEmpty else { return "" }
        let shown = model.filtered.count
        let total = model.entries.count
        return shown == total ? "\(total) 个 Key · 双击复制" : "\(shown) / \(total) 个 Key · 双击复制"
    }
}

/// A selected row turns accent-coloured while the list has the keyboard focus. There a blue icon disappears and an
/// orange one is hard to see. macOS 27 also dims the text in dark mode with increased contrast, until it can barely
/// be read. So the icons and the text take the colour of selected text themselves.
@available(macOS 14, *)
private struct SelectedRowColor: ViewModifier {
    let normal: AnyShapeStyle
    /// For the smaller text below the title: a little softer, but still readable on the accent colour.
    var soft = false
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.foregroundStyle(prominence == .increased ? selected : normal)
    }

    private var selected: AnyShapeStyle {
        AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor).opacity(soft && contrast != .increased ? 0.9 : 1))
    }
}

/// macOS 13 cannot tell whether a row is accent-coloured. There the system's own colours adapt by themselves.
private extension View {
    @ViewBuilder func rowText(_ normal: HierarchicalShapeStyle, soft: Bool = false) -> some View {
        if #available(macOS 14, *) {
            modifier(SelectedRowColor(normal: AnyShapeStyle(normal), soft: soft))
        } else {
            foregroundStyle(normal)
        }
    }

    @ViewBuilder func rowIcon(_ color: Color) -> some View {
        if #available(macOS 14, *) {
            modifier(SelectedRowColor(normal: AnyShapeStyle(color)))
        } else {
            foregroundStyle(.secondary)
        }
    }
}

struct EntryRow: View {
    let entry: ApiEntry

    var body: some View {
        HStack(spacing: 10) {
            Avatar(entry: entry, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.displayName).fontWeight(.semibold).rowText(.primary).lineLimit(1)
                if !entry.subtitle.isEmpty {
                    Text(entry.subtitle).font(.caption).rowText(.secondary, soft: true).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if entry.isStale() {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.caption)
                    .rowIcon(.orange)
                    .help("密钥已 \(entry.secretAgeDays()) 天未轮换，建议检查轮换")
            }
            if entry.pinned {
                Image(systemName: "pin.fill")
                    .font(.caption)
                    .rowIcon(.accentColor)
                    .help("已置顶")
            }
        }
        .padding(.vertical, 5)
    }
}

struct EmptyStateView: View {
    @EnvironmentObject var model: VaultModel

    var body: some View {
        let canReset = !model.entries.isEmpty
            && model.filtered.isEmpty
            && EntryFilterCopy.isFiltered(query: model.search, filter: model.entryFilter)
        VStack(spacing: 10) {
            Image(systemName: "key")
                .font(.system(size: 42))
                .foregroundStyle(.tertiary)
            Text(model.entries.isEmpty ? "还没有保存任何 API Key" : "没有选中的 Key")
                .font(.title3).fontWeight(.semibold)
            Text(EntryFilterCopy.detailEmptyDescription(
                totalEntries: model.entries.count,
                visibleEntries: model.filtered.count,
                query: model.search,
                filter: model.entryFilter
            ))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            if model.entries.isEmpty {
                HStack {
                    Button { model.beginAdd() } label: { Label("新增", systemImage: "plus") }
                        .modifier(VaultAction())
                    Button { model.openPaste() } label: { Label("智能粘贴", systemImage: "doc.on.clipboard") }
                        .modifier(VaultAction(prominent: false))
                    Button { model.openImport() } label: { Label("环境变量", systemImage: "square.and.arrow.down") }
                        .modifier(VaultAction(prominent: false))
                }
                .controlSize(.large)
                .padding(.top, 6)
            } else if canReset {
                Button("重置筛选") { model.resetFilters() }
                    .modifier(VaultAction(prominent: false))
                    .controlSize(.large)
                    .disabled(model.draft != nil || model.saving)
                    .padding(.top, 6)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
