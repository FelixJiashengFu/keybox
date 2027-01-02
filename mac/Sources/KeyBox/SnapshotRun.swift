#if DEBUG
import AppKit
import KeyBoxCore

/// `KeyBox --data <empty dir> --ui-snapshot <dir>` (debug builds only, used by CI): drives the real window
/// through the main flows with the same model calls the buttons make, checks the results, saves a
/// screenshot of each screen, then quits with status 0 (all passed) or 1.
/// Add `--skip-clipboard` on a personal Mac: the full run replaces the clipboard with synthetic samples.
@MainActor
enum SnapshotRun {
    static func start(model: VaultModel, outputDir: URL) {
        setvbuf(stdout, nil, _IOLBF, 0)
        print("KeyBox window attached")
        Task { @MainActor in
            let runner = Runner(model: model, dir: outputDir)
            let code = await runner.run()
            fflush(stdout)
            exit(code)
        }
    }
}

@MainActor
private final class Runner {
    let model: VaultModel
    let dir: URL
    var failures: [String] = []
    let skipClipboard = CommandLine.arguments.contains("--skip-clipboard")

    init(model: VaultModel, dir: URL) {
        self.model = model
        self.dir = dir
    }

    func check(_ name: String, _ ok: Bool) {
        print((ok ? "  ok   " : "  FAIL ") + name)
        if !ok { failures.append(name) }
    }

    func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// For what the window does in its own time: a fixed pause is too short on a busy CI runner.
    @discardableResult
    func wait(upTo seconds: Double = 5, for condition: () -> Bool) async -> Bool {
        let end = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            if ContinuousClock.now >= end { return false }
            await pause(0.05)
        }
        return true
    }

    var mainWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.title == "密钥匣" } ?? NSApp.windows.first { $0.isVisible }
    }

    /// Renders the window's own views into a PNG (no screen-recording permission needed), plus a
    /// best-effort `screencapture` of the same window for comparison.
    /// `clean` waits for the toast to go away first, for the screenshots in the README.
    func shot(_ name: String, _ window: NSWindow? = nil, clean: Bool = false) async {
        for _ in 0..<70 where clean && model.toast != nil { await pause(0.1) }
        await pause(0.7)
        guard let w = window ?? mainWindow, let view = w.contentView?.superview ?? w.contentView else {
            check("window for \(name)", false)
            return
        }
        view.layoutSubtreeIfNeeded()
        view.display()
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
        }
        #if arch(arm64)
        // The in-process snapshot above is sufficient on Intel machines.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", String(w.windowNumber), dir.appendingPathComponent(name + "-sc.png").path]
        do { try p.run() } catch { return }
        for _ in 0..<20 where p.isRunning { await pause(0.1) }
        if p.isRunning { p.terminate() }
        #endif
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// Checks what can really be clicked. The model may say "ready" while SwiftUI still shows old, disabled controls.
    func checkControlsUsable(_ moment: String) async {
        await pause(0.7)
        guard let window = mainWindow, let root = window.contentView?.superview else { return check("window \(moment)", false) }
        let list = descendants(of: root).compactMap { $0 as? NSTableView }.first
        check("sidebar list is usable \(moment)", list?.isEnabled == true)
        let buttons = (window.toolbar?.items ?? []).compactMap(\.view).flatMap { descendants(of: $0) }.compactMap { $0 as? NSButton }
        if buttons.isEmpty {
            print("  --   no AppKit buttons in the toolbar on this macOS, skipped \(moment)") // macOS 26
        } else {
            check("toolbar buttons are usable \(moment)", buttons.allSatisfy(\.isEnabled))
        }
    }

    private var sidebarTable: NSTableView? {
        (mainWindow?.contentView?.superview).flatMap { root in descendants(of: root).compactMap { $0 as? NSTableView }.first }
    }

    /// Rows that come back must not leave the list scrolled under the filters, or take the keyboard focus away.
    func checkListAfterFilters() async {
        let start = ContinuousClock.now
        await wait { (sidebarTable?.selectedRow ?? -1) >= 0 }
        guard let before = sidebarTable else { return check("sidebar list exists", false) }
        print("  --   list shown after \(start.duration(to: .now))")
        await pause(0.5)
        let top = before.visibleRect.minY
        before.window?.makeFirstResponder(before)
        for (name, narrow, widen) in [
            ("filter", { self.model.entryFilter = .stale }, { self.model.entryFilter = .all }),
            ("search", { self.model.search = "gith" }, { self.model.search = "" }),
        ] as [(String, () -> Void, () -> Void)] {
            narrow()
            await pause(0.4)
            widen()
            await pause(0.4)
            check("list is back at the top after a \(name)", await wait { sidebarTable?.visibleRect.minY == top })
            check("selected row stays visible after a \(name)", await wait {
                guard let table = sidebarTable, table.selectedRow >= 0 else { return false }
                return table.visibleRect.contains(table.rect(ofRow: table.selectedRow))
            })
            let table = sidebarTable
            check("keyboard focus stays in the list after a \(name)", table != nil && table?.window?.firstResponder === table)
        }
        if let table = sidebarTable { table.window?.makeFirstResponder(table) }
        model.entryFilter = .stale
        await pause(0.4)
        model.resetFilters()
        model.beginAdd()
        let inKeyField = { (self.mainWindow?.firstResponder as? NSTextView)?.delegate is NSSecureTextField }
        await wait(for: inKeyField)
        await pause(0.3)
        check("a new key can be typed right after a filter is reset", inKeyField())
        model.cancelEdit()
        await pause(0.4)
        mainWindow?.makeFirstResponder(nil) // the screenshots that follow show the list without the focus
    }

    /// WCAG contrast between the most common colour in part of a saved window picture and the colour furthest from it.
    /// `rect` is in window coordinates. Nil without a picture, because `screencapture` needs a permission.
    private func contrast(in name: String, _ rect: NSRect, of window: NSWindow) -> Double? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(name + "-sc.png")),
              let image = NSBitmapImageRep(data: data), image.samplesPerPixel >= 3 else { return nil }
        let scale = CGFloat(image.pixelsWide) / window.frame.width
        let full = Double((1 << image.bitsPerSample) - 1)
        var counts: [[Int]: Int] = [:]
        var pixel = [Int](repeating: 0, count: image.samplesPerPixel)
        for y in Int((window.frame.height - rect.maxY) * scale)..<Int((window.frame.height - rect.minY) * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                image.getPixel(&pixel, atX: x, y: y)
                counts[Array(pixel.prefix(3)), default: 0] += 1
            }
        }
        func luminance(_ colour: [Int]) -> Double {
            let linear = colour.map { sample -> Double in
                let value = Double(sample) / full
                return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        guard let background = counts.max(by: { $0.value < $1.value }).map({ luminance($0.key) }) else { return nil }
        return counts.filter { $0.value > 1 }.map { colour, _ in
            let text = luminance(colour)
            return (max(text, background) + 0.05) / (min(text, background) + 0.05)
        }.max()
    }

    /// While the list has the focus, the text of the selected row must stand out from the accent colour.
    /// The system's "Increase contrast" cannot be switched on from here: asking for the high-contrast appearances
    /// by name gives the standard colours. That case needs a run on a Mac that has the setting on.
    func checkSelectedRowText() async {
        print("  --   increase contrast: \(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)")
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            await pause(0.3)
            guard let table = sidebarTable, let window = table.window, table.selectedRow >= 0 else {
                check("a row is selected (\(name))", false)
                continue
            }
            window.makeFirstResponder(table)
            await shot("26-selected-\(name)", clean: true)
            // Otherwise the row is grey instead of accent-coloured, and its text would pass without being tested.
            guard NSApp.isActive, window.isKeyWindow, window.firstResponder === table else {
                check("the list has the focus in the active window (\(name))", false)
                continue
            }
            let row = table.convert(table.rect(ofRow: table.selectedRow), to: nil)
            // Between the avatar and the icons; the row is 48 points high.
            for (part, top, bottom) in [("title", 8.0, 26.0), ("subtitle", 28.0, 43.0)] {
                let rect = NSRect(x: row.minX + 52, y: row.maxY - bottom, width: row.width - 102, height: bottom - top)
                guard let value = contrast(in: "26-selected-\(name)", rect, of: window) else {
                    print("  --   no window picture, skipped the \(part) contrast (\(name))")
                    continue
                }
                check("selected \(part) is readable (\(name), contrast \(String(format: "%.1f", value)))", value >= 4.5)
            }
        }
        NSApp.appearance = nil
    }

    private var typingInSearch: Bool { (mainWindow?.firstResponder as? NSTextView)?.delegate is NSSearchField }

    private func focusSearch() async {
        model.requestFocusSearch()
        await wait { typingInSearch }
        await pause(0.3)
    }

    /// Real edits in the search field: on macOS 15 it is a row of the list itself.
    /// Runs last, because on macOS 26 the field takes the focus back from the list.
    func checkSearchTyping() async {
        await focusSearch()
        var typing = true
        for step in ["g", "i", "t", "h", nil, nil, nil, nil] as [String?] {
            let editor = mainWindow?.firstResponder as? NSTextView
            if !(editor?.delegate is NSSearchField) { typing = false }
            if let step {
                editor?.insertText(step, replacementRange: NSRange(location: NSNotFound, length: 0))
            } else {
                editor?.deleteBackward(nil)
            }
            await pause(0.15)
        }
        check("search field can be typed in and cleared again", typing && model.search.isEmpty && model.filtered.count == model.entries.count)

        // The form takes the cursor from the search field, or the key pasted next would end up there.
        guard let entry = model.selected else { return check("an entry is selected after a search", false) }
        for (form, open, field) in [
            ("a new key", { self.model.beginAdd() }, \.key),
            ("an edit", { self.model.beginEdit(entry) }, \.name),
            ("a key rotation", { self.model.beginEdit(entry, focusKey: true) }, \.key),
            ("a copy", { self.model.beginDuplicate(entry) }, \.key),
        ] as [(String, () -> Void, KeyPath<ApiEntry, String>)] {
            await focusSearch()
            open()
            await wait(upTo: 2) { mainWindow?.firstResponder is NSTextView && !typingInSearch }
            await pause(0.3)
            let before = model.draft?[keyPath: field]
            (mainWindow?.firstResponder as? NSTextView)?.insertText("typed", replacementRange: NSRange(location: NSNotFound, length: 0))
            await pause(0.3)
            check("typing goes into the form when \(form) is opened from the search field",
                  model.search.isEmpty && model.draft != nil && model.draft?[keyPath: field] != before)
            model.cancelEdit()
            model.search = ""
            await pause(0.4)
        }
    }

    /// Started from a script the window can stay in the background, with grey titles and buttons.
    func bringToFront() async {
        if NSApp.isActive { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = [Bundle.main.bundlePath]
        try? p.run()
        for _ in 0..<30 where !NSApp.isActive { await pause(0.1) }
        mainWindow?.makeKeyAndOrderFront(nil)
        print("  --   showcase window active: \(NSApp.isActive)")
    }

    /// A believable vault in both appearances, for the README and for a look at dark mode.
    func showcase(password: String) async {
        model.idleLimitOverride = nil
        let demo: [(name: String, provider: String, key: String, pinned: Bool)] = [
            ("DeepSeek 主账号", "DeepSeek", "sk-0123456789abcdef0123456789abcd", true),
            ("Claude 写作", "Anthropic", "sk-ant-api03-FAKEkeyForUiTest000000000000000abcd", false),
            ("Gemini 免费额度", "Google Gemini", "AIzaFAKE0123456789abcdefghijklmnopq", false),
            ("GitHub 发布", "GitHub", "ghp_fake0123456789abcdefghijklmnopq", false),
            ("硅基流动", "硅基流动", "sk-siliconfake0123456789abcdefghij", false),
            ("很久没换的 Key", "OpenAI", "sk-proj-old-0123456789abcdef", false),
        ]
        let entries = demo.map { item in
            let preset = Providers.find(item.provider)
            var entry = ApiEntry(name: item.name, provider: item.provider, key: item.key, baseUrl: preset?.baseUrl ?? "",
                                 envVar: preset?.envVar ?? "", consoleUrl: preset?.consoleUrl ?? "")
            entry.pinned = item.pinned
            if item.provider == "OpenAI" { entry.secretRotatedAt = Date().addingTimeInterval(-200 * 86_400) }
            return entry
        }
        if let v = try? Vault.open(at: model.paths.vault, password: password) {
            try? await v.saveAsync(entries: entries)
            v.close()
        }
        for (suffix, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: name)
            await bringToFront()
            if model.isUnlocked { model.lock() }
            await shot("20-lock-\(suffix)")
            await model.unlock(password: password)
            check("demo vault opens in the \(suffix) appearance", model.entries.count == entries.count)
            if name == .aqua { await checkListAfterFilters() }
            await shot("21-list-\(suffix)", clean: true)
            model.applyHygieneFilter(.stale)
            await shot("22-rotation-\(suffix)", clean: true)
            model.resetFilters()
            model.beginAdd()
            model.draftChanged(.key, value: "Authorization: Bearer sk-ant-api03-FAKEanotherKey00000000000000wxyz", paste: true)
            await shot("23-edit-\(suffix)", clean: true)
            model.cancelEdit()
            // The selected row is accent-coloured only while the list has the focus. Its icons must stay visible.
            await pause(0.4)
            if let table = sidebarTable { table.window?.makeFirstResponder(table) }
            await shot("24-list-focused-\(suffix)", clean: true)
            model.applyHygieneFilter(.stale)
            await shot("25-rotation-focused-\(suffix)", clean: true)
            model.resetFilters()
        }
        await checkSelectedRowText()
        await checkSearchTyping()
    }

    func run() async -> Int32 {
        let fm = FileManager.default
        guard DataPaths.argument("--data", in: CommandLine.arguments) != nil,
              (try? fm.contentsOfDirectory(atPath: model.paths.dir.path).isEmpty) == true else {
            print("UI snapshots require an empty --data folder.")
            return 1
        }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        model.homeDir = model.paths.dir.appendingPathComponent("home")
        try? fm.createDirectory(at: model.homeDir, withIntermediateDirectories: true)
        _ = model.updateSettings { $0.clipboardSeconds = 2 }
        await pause(1.5)

        let password = "test-password-123"
        let claudeKey = "sk-ant-api03-FAKEkeyForUiTest000000000000000abcd"
        let deepseekKey = "sk-0123456789abcdef0123456789abcd"

        check("first run shows the create screen", model.isCreating && !model.isUnlocked)
        await shot("01-create")
        await model.create(password: "short", confirm: "short")
        check("too-short master password is refused", model.lockError?.contains("至少 8 位") == true)
        await model.create(password: password, confirm: password)
        check("vault is created and opened", model.isUnlocked && Vault.exists(at: model.paths.vault))
        await shot("02-empty")
        await checkControlsUsable("in an empty vault")

        model.beginAdd()
        model.draftChanged(.key, value: "Authorization: Bearer " + claudeKey, paste: true)
        await pause(0.3)
        check("provider guessed from the sk-ant- prefix", model.draft?.provider == "Anthropic" && model.draft?.envVar == "ANTHROPIC_API_KEY")
        await shot("03-edit")
        await model.saveDraft()
        check("saved and selected", model.selected?.key == claudeKey)
        check("detail shows the key masked", model.selected?.maskedKey == "sk-a" + String(repeating: "•", count: 12) + "abcd")
        await shot("04-detail")
        await checkControlsUsable("after saving")

        model.beginAdd()
        model.draftChanged(.key, value: "export DEEPSEEK_API_KEY='\(deepseekKey)'", paste: true)
        model.draftChanged(.name, value: "DeepSeek 主账号")
        model.draft?.notes = "MolAstria 用 · 每月看一次余额"
        await model.saveDraft()
        check("two entries, preset filled the env var", model.entries.count == 2 && model.selected?.envVar == "DEEPSEEK_API_KEY")
        await shot("05-deepseek")
        model.toggleReveal()
        check("reveal shows the full key", model.revealed)
        await shot("06-revealed")
        model.toggleReveal()

        if skipClipboard { print("  --   skipping clipboard copy, expiry and smart paste") }
        if let e = model.selected, !skipClipboard {
            let generation = model.rowGeneration
            model.copyKey(e)
            check("copy updates the visible timestamp without replacing the rows",
                  model.selected?.id == e.id && model.selected?.lastCopied != nil && model.rowGeneration == generation)
            let pb = NSPasteboard.general
            check("copy puts the key on the clipboard", pb.string(forType: .string) == deepseekKey)
            check("copy marks it concealed", pb.types?.contains(SecureClipboard.concealed) == true)
            await pause(3)
            check("clipboard cleared after 2 s", pb.string(forType: .string) != deepseekKey)
        }
        if let e = model.selected {
            model.writeToZshrc(e)
            let zshrc = (try? String(contentsOf: model.zshrcURL, encoding: .utf8)) ?? ""
            check("export line written to .zshrc", zshrc.contains("export DEEPSEEK_API_KEY='\(deepseekKey)'"))
            check(".zshrc status says it matches", model.zshrcStatus(e).hasPrefix("✓"))
        }

        model.beginAdd()
        model.draftChanged(.key, value: deepseekKey)
        await model.saveDraft()
        check("duplicate key is refused", model.editError?.contains("已经保存在") == true)
        model.cancelEdit()

        if let e = model.selected {
            model.beginDuplicate(e)
            check("a copy keeps the settings, drops the key and gets its own name",
                  model.draft?.name == e.displayName + " 副本" && model.draft?.key == "" && model.draft?.baseUrl == e.baseUrl)
            check("an untouched copy can be cancelled without a prompt", !model.hasUnsavedDraft)
            model.requestCancelEdit()
            check("copy cancelled", model.draft == nil && model.pendingEditAction == nil)

            await model.togglePin(e)
            model.entryFilter = .pinned
            check("pinned filter shows only the pinned entry", model.filtered.map(\.id) == [e.id])
            if let pinned = model.selected { await model.togglePin(pinned) }
            check("unpinning under the pinned filter empties list and selection", model.filtered.isEmpty && model.selected == nil)
            await shot("06b-filter-empty")
            model.resetFilters()
            check("reset filter restores the full list", model.filtered.count == 2 && model.selected != nil)
        }

        model.search = "deep"
        check("search filters the list", model.filtered.count == 1)
        model.search = ""

        try? "export GITHUB_TOKEN=\"ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ012345\"\nexport PATH=/usr/bin\n"
            .write(to: model.homeDir.appendingPathComponent(".zprofile"), atomically: true, encoding: .utf8)
        model.openImport(environment: [:])
        await pause(1)
        let found = model.importRequest?.candidates ?? []
        check("import finds GITHUB_TOKEN in ~/.zprofile", found.contains { $0.name == "GITHUB_TOKEN" && !$0.alreadyStored })
        check("import marks the stored DeepSeek key", found.contains { $0.name == "DEEPSEEK_API_KEY" && $0.alreadyStored })
        if let sheet = mainWindow?.attachedSheet { await shot("07-import", sheet) } else { check("import sheet is shown", false) }
        await model.importSelected(found.filter { !$0.alreadyStored })
        check("imported", model.entries.count == 3)
        await pause(0.6)
        if !skipClipboard {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString("DEEPSEEK_API_KEY=\(deepseekKey)\nHF_TOKEN=hf_FAKE_TEST_KEY\nPATH=/tmp", forType: .string)
            model.openPaste()
            await pause(0.6)
            let preview = model.importRequest?.candidates ?? []
            check("paste candidates reviewed before saving", preview.count == 2 && preview.filter(\.alreadyStored).count == 1 && model.entries.count == 3)
            if let sheet = mainWindow?.attachedSheet { await shot("07b-paste", sheet) } else { check("paste sheet is shown", false) }
            model.importRequest = nil
            pasteboard.clearContents()
            await pause(0.6)
        }

        if let open = model.openSettings {
            open()
        } else {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
        await pause(1.2)
        let main = mainWindow
        if let settings = NSApp.windows.first(where: { $0.isVisible && $0 !== main && $0.title != "密钥匣" }) {
            await shot("08-settings", settings)
            settings.close()
        } else {
            check("settings window opens", false)
        }

        model.lock()
        check("lock returns to the password screen", !model.isUnlocked && model.entries.isEmpty)
        await shot("09-locked")
        await model.unlock(password: "wrong-password")
        check("wrong password is refused", model.lockError?.contains("不对") == true)
        await model.unlock(password: password)
        check("unlock brings all entries back", model.entries.count == 3)

        // Export, then bring entries back by merging and by replacing.
        let exported = model.paths.dir.appendingPathComponent("exported.json")
        let export = await model.exportEncryptedBackup(to: exported)
        check("backup exported", export.ok)
        if let e = model.selected { await model.delete(e) }
        let refused = await model.mergeFromBackupFile(url: exported, password: "wrong-password")
        check("merge refuses a wrong backup password", !refused.ok && model.entries.count == 2 && !model.saving)
        let merged = await model.mergeFromBackupFile(url: exported, password: password)
        check("merge brings the deleted entry back", merged.ok && model.entries.count == 3 && !model.saving)
        if let e = model.selected { await model.delete(e) }
        let replaced = await model.replaceFromBackupFile(url: exported, password: password)
        check("replace restores every entry and leaves the vault editable",
              replaced.ok && model.entries.count == 3 && !model.saving && !model.backupBusy)
        await shot("10-restored")

        // An unfinished draft survives an automatic lock.
        model.beginAdd()
        model.draftChanged(.name, value: "写到一半的草稿")
        model.lock("空闲后自动锁定", stashDirtyDraft: true)
        // Meanwhile, age one key past the rotation threshold.
        if let v = try? Vault.open(at: model.paths.vault, password: password) {
            var aged = v.data.entries
            aged[0].secretRotatedAt = Date().addingTimeInterval(-200 * 86_400)
            try? await v.saveAsync(entries: aged)
            v.close()
        }
        await model.unlock(password: password)
        check("unfinished draft comes back after an automatic lock", model.draftRecovered && model.draft?.name == "写到一半的草稿")
        await shot("11-draft-recovered")
        model.cancelEdit()
        model.applyHygieneFilter(.stale)
        check("rotation filter keeps only the old key", model.filtered.count == 1 && model.selected?.isStale() == true)
        await shot("12-rotation")
        model.resetFilters()

        if let e = model.selected { await model.delete(e) }
        check("entry deleted", model.entries.count == 2)
        let onDisk = try? Vault.open(at: model.paths.vault, password: password)
        check("the file on disk has the 2 remaining entries", onDisk?.data.entries.count == 2)

        model.idleLimitOverride = 3
        await pause(9) // the idle timer ticks every 5 s
        check("locks itself when idle", !model.isUnlocked)

        await showcase(password: password)

        print(failures.isEmpty ? "\nUI 冒烟测试全部通过" : "\n\(failures.count) 项失败：\(failures)")
        return failures.isEmpty ? 0 : 1
    }
}
#endif
