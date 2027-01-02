using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Windows.Automation;
using KeyBox.Core;
using WinClipboard = System.Windows.Forms.Clipboard;

namespace KeyBox.UiSmoke;

/// <summary>
/// End-to-end smoke test: starts KeyBox.exe on a throwaway data folder, drives it through
/// UI Automation and saves screenshots. Use --skip-clipboard on a personal desktop,
/// since the full clipboard tests replace its contents with synthetic samples.
/// </summary>
static partial class Program
{
    static readonly List<string> Failures = [];
    static string shotDir = "";

    [STAThread]
    static int Main(string[] args)
    {
        SetProcessDpiAwarenessContext(-4); // per-monitor v2, so screenshots are at real pixels
        var paths = args.Where(a => !a.StartsWith("--", StringComparison.Ordinal)).ToArray();
        var exe = Path.GetFullPath(paths.Length > 0 ? paths[0] : @"..\..\dist\KeyBox.exe");
        shotDir = Path.GetFullPath(paths.Length > 1 ? paths[1] : "shots");
        bool skipIdle = args.Contains("--skip-idle");
        bool skipClipboard = args.Contains("--skip-clipboard");
        if (skipClipboard) Console.WriteLine("  --   skipping clipboard read/write, smart paste and clipboard expiry");
        Directory.CreateDirectory(shotDir);

        var data = Path.Combine(Path.GetTempPath(), "keybox-ui-" + Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(data);
        File.WriteAllText(Path.Combine(data, "settings.json"), """{"autoLockMinutes":1,"clipboardSeconds":3}""");
        const string password = "test-password-123";
        const string claudeKey = "sk-ant-api03-FAKEkeyForUiTest000000000000000abcd";
        const string deepseekKey = "sk-0123456789abcdef0123456789abcd";

        var app = Launch(exe, data);
        try
        {
            var w = MainWindow(app);
            Check("first run shows the create screen", Find(w, "ConfirmBox") is not null);
            Shot(w, "01-create");

            Set(w, "MasterBox", "short");
            Set(w, "ConfirmBox", "short");
            Invoke(w, "UnlockButton");
            Check("too-short master password is refused", WaitText(w, "LockError", t => t.Contains("至少 8 位")));

            Set(w, "MasterBox", password);
            Set(w, "ConfirmBox", password);
            Invoke(w, "UnlockButton");
            Check("vault is created and opened", Find(w, "AddButton", 15000) is not null);
            Check("vault.json written", File.Exists(Path.Combine(data, "vault.json")));
            var emptyAdd = Find(w, "EmptyAddButton");
            var emptyPaste = Find(w, "EmptyPasteButton");
            var emptyImport = Find(w, "EmptyImportButton");
            Check("empty vault shows all three onboarding buttons side by side",
                emptyAdd is not null && emptyPaste is not null && emptyImport is not null
                && emptyAdd.Current.BoundingRectangle.Right <= emptyPaste.Current.BoundingRectangle.Left
                && emptyPaste.Current.BoundingRectangle.Right <= emptyImport.Current.BoundingRectangle.Left
                && emptyImport.Current.BoundingRectangle.Right <= w.Current.BoundingRectangle.Right);
            Shot(w, "02-empty");

            Invoke(w, "EmptyAddButton");
            Set(w, "KeyInput", claudeKey);
            Check("key editor is a password field", Must(w, "KeyInput").Current.IsPassword);
            Check("provider guessed from sk-ant- prefix", WaitValue(w, "ProviderBox", v => v == "Anthropic"));
            // ShowDetail checks the stored variable against HKCU. Use a test-only name on personal desktops.
            if (skipClipboard) Set(w, "EnvInput", "KEYBOX_UI_TEST_ANTHROPIC_API_KEY");
            Shot(w, "03-edit", clean: true);
            Invoke(w, "SaveButton");
            Check("detail shows the key masked", WaitValue(w, "KeyText", v => v.StartsWith("sk-a") && v.Contains('•') && v.EndsWith("abcd")));
            Check("detail header hides duplicate provider", Find(w, "DetailProviderText", 300) is null);
            Shot(w, "04-detail");

            if (skipClipboard)
            {
                Invoke(w, "AddButton");
                Set(w, "KeyInput", deepseekKey);
                Set(w, "EnvInput", "KEYBOX_UI_TEST_DEEPSEEK_API_KEY");
            }
            else
            {
                WriteClipboard($"export DEEPSEEK_API_KEY='{deepseekKey}'");
                Invoke(w, "PasteButton");
                Check("single paste opens an unsaved masked draft", Must(w, "KeyInput").Current.IsPassword
                    && WaitText(w, "CountText", t => t == "1 个"));
            }
            Check("variable identifies the provider despite ambiguous key", WaitValue(w, "ProviderBox", v => v == "DeepSeek"));
            Check("provider supplies the official base URL", Value(w, "BaseInput") == "https://api.deepseek.com");
            Set(w, "NameInput", "DeepSeek 主账号");
            Invoke(w, "SaveButton");
            Check("two entries listed", WaitText(w, "CountText", t => t == "2 个"));
            Check("detail header shows distinct provider", WaitText(w, "DetailProviderText", t => t == "DeepSeek"));
            Check("environment actions available", Must(w, "WriteEnvButton").Current.IsEnabled && Must(w, "ShellButton").Current.IsEnabled);
            ScrollTo(w, "DetailView", 0);
            Shot(w, "05-deepseek");

            Invoke(w, "PinButton");
            Check("pin moves the entry to the top of the list", WaitText(w, "ToastText", t => t.Contains("已置顶"))
                && WaitFor(() => ListOrder(w).FirstOrDefault() == "DeepSeek 主账号" ? w : null, 3000) is not null);
            Check("pin button now offers unpin", WaitText(w, "PinButton", t => t.Contains("取消置顶")));
            Shot(w, "05c-pinned");

            Invoke(w, "RevealButton");
            Check("reveal shows the full key", WaitValue(w, "KeyText", v => v == deepseekKey));
            Invoke(w, "RevealButton");
            Check("hide restores masking", WaitValue(w, "KeyText", v => v.Contains('•') && !v.Contains(deepseekKey)));

            CheckCustomTestPrompt(app, w, deepseekKey);
            if (!skipClipboard) CheckClipboard(w, deepseekKey);

            Invoke(w, "AddButton");
            Set(w, "KeyInput", deepseekKey);
            Invoke(w, "SaveButton");
            Check("duplicate key is refused", WaitText(w, "EditError", t => t.Contains("已经保存在")));
            Invoke(w, "EditKeyRevealButton");
            Set(w, "KeyPlainInput", "sk-invalid key with space");
            Check("revealed key edit clears previous error banner", Find(w, "EditError", 300) is null);
            Invoke(w, "SaveButton");
            Check("revealed key edit still shows validation errors", WaitText(w, "EditError", t => t.Contains("不能含空格")));
            Invoke(w, "CancelButton");
            var discardCancel = WaitFor(() => OtherWindow(app, w), 5000);
            Check("dirty cancel asks for confirmation", discardCancel is not null);
            if (discardCancel is not null) Invoke(discardCancel, "7"); // IDNO (discard)

            int total = 2;
            if (!skipClipboard)
            {
                CheckBatchPaste(app, w, deepseekKey);
                total += 2;
            }
            Invoke(w, "FilterPinnedButton");
            Check("pinned filter pill shows only pinned entries", WaitText(w, "CountText", t => t == $"1 / {total}"));
            // Unpinning under the pinned filter must drop the row, the count and the selection in one step.
            Invoke(w, "PinButton");
            Check("unpinning under the pinned filter empties the list", WaitText(w, "CountText", t => t == $"0 / {total}")
                && WaitText(w, "EmptyText", t => t.Contains("置顶")));
            Shot(w, "05d-filter-empty");
            Invoke(w, "EmptyResetFilterButton");
            Check("reset filter restores the full list", WaitText(w, "CountText", t => t == $"{total} 个"));
            Check("unpinned entry can be pinned again", SelectListItem(w, "DeepSeek 主账号"));
            Invoke(w, "PinButton");
            Check("entry is back on top", WaitFor(() => ListOrder(w).FirstOrDefault() == "DeepSeek 主账号" ? w : null, 3000) is not null);
            Invoke(w, "FilterTestableButton");
            Check("testable filter pill keeps testable entries", WaitText(w, "CountText", t => t == $"{total} 个"));
            Invoke(w, "FilterAllButton");
            Check("all filter pill restores full list", WaitText(w, "CountText", t => t == $"{total} 个"));

            Set(w, "SearchBox", "deep");
            Check("search filters the list", WaitText(w, "CountText", t => t == $"1 / {total}"));
            Set(w, "SearchBox", "no-such-key-xyz");
            Check("search-empty state hides onboarding buttons and shows reset filter",
                WaitText(w, "EmptyTitle", t => t.Contains("没有选中"))
                && Find(w, "EmptyAddButton", 300) is null
                && Find(w, "EmptyPasteButton", 300) is null
                && Find(w, "EmptyImportButton", 300) is null
                && Find(w, "EmptyResetFilterButton", 500) is not null);
            SendChord(w, 0x45 /* E */);
            Check("Ctrl+E is inactive when no entry is selected", Find(w, "KeyInput", 300) is null);
            Set(w, "SearchBox", "");

            SelectListItem(w, "DeepSeek 主账号");
            if (!skipClipboard)
            {
                WriteClipboard("before-shortcut-copy");
                SendChord(w, 0x43 /* C */, shift: true);
                Check("Ctrl+Shift+C copies the selected key", WaitFor(() => ReadClipboard() == deepseekKey ? w : null, 2500) is not null);
            }
            SendChord(w, 0x45 /* E */);
            Check("Ctrl+E opens edit mode for selected entry", Find(w, "KeyInput", 3000) is not null);
            SendChord(w, 0xBC /* OemComma */);
            Check("Ctrl+, is ignored while editing", WaitFor(() => OtherWindow(app, w), 400) is null);
            SendChord(w, 0x49 /* I */, shift: true);
            Check("Ctrl+Shift+I is ignored while editing", WaitFor(() => OtherWindow(app, w), 400) is null);
            Invoke(w, "CancelButton");

            SendChord(w, 0x44 /* D */);
            Check("Ctrl+D opens a numbered copy without its key", WaitValue(w, "NameInput", v => v == "DeepSeek 主账号 副本")
                && Must(w, "KeyInput").Current.IsPassword);
            Invoke(w, "CancelButton");
            Check("cancelling an untouched copy asks nothing", WaitFor(() => OtherWindow(app, w), 600) is null
                && Find(w, "KeyInput", 300) is null);
            SendKey(w, 0x2E /* VK_DELETE */);
            var deleteViaKey = WaitFor(() => OtherWindow(app, w), 3000);
            Check("focus returns to the list, where Delete asks before deleting", deleteViaKey is not null);
            if (deleteViaKey is not null) Invoke(deleteViaKey, "2"); // IDCANCEL

            var transform = (TransformPattern)w.GetCurrentPattern(TransformPattern.Pattern);
            var fullSize = w.Current.BoundingRectangle;
            transform.Resize(1, 1); // clamps to MinWidth x MinHeight
            Thread.Sleep(300);
            Check("name stays readable next to the buttons at the minimum size", Must(w, "DetailNameText").Current.BoundingRectangle.Width >= 60
                && Must(w, "DeleteButton").Current.BoundingRectangle.Right <= w.Current.BoundingRectangle.Right);
            Shot(w, "05e-minimum-size");
            transform.Resize(fullSize.Width, fullSize.Height);

            SendChord(w, 0x49 /* I */, shift: true);
            var importDlg = WaitFor(() => OtherWindow(app, w), 5000);
            Check("Ctrl+Shift+I opens environment import", importDlg is not null);
            if (importDlg is not null)
            {
                ((WindowPattern)importDlg.GetCurrentPattern(WindowPattern.Pattern)).Close();
                WaitFor(() => OtherWindow(app, w) is null ? w : null, 3000);
            }

            SendChord(w, 0xBC /* OemComma */);
            var settingsViaKey = WaitFor(() => OtherWindow(app, w), 5000);
            Check("Ctrl+, opens settings window", settingsViaKey is not null);
            if (settingsViaKey is not null)
            {
                ((WindowPattern)settingsViaKey.GetCurrentPattern(WindowPattern.Pattern)).Close();
                WaitFor(() => OtherWindow(app, w) is null ? w : null, 3000);
            }

            Invoke(w, "SettingsButton");
            var settings = WaitFor(() => OtherWindow(app, w), 5000);
            Check("settings window opens", settings is not null);
            if (settings is not null)
            {
                Thread.Sleep(400);
                Check("settings shows vault stats and export button",
                    WaitText(settings, "StatsText", t => t.Contains("密钥库概览"), 3000)
                    && Find(settings, "ExportBackupButton", 500) is not null);
                Shot(settings, "06-settings");
                SendKey(settings, 0x1B /* VK_ESCAPE */);
                Check("Escape closes settings", WaitFor(() => OtherWindow(app, w) is null ? w : null, 3000) is not null);
            }

            Set(w, "SearchBox", "deep");
            if (!skipClipboard)
            {
                Invoke(w, "CopyKeyButton");
                Check("fresh copy before lock", ReadClipboard() == deepseekKey);
            }
            Invoke(w, "AddButton");
            Set(w, "KeyInput", "sk-proj-unsaved-test-draft");
            Invoke(w, "LockButton");
            var discardLock = WaitFor(() => OtherWindow(app, w), 5000);
            Check("dirty manual lock asks for confirmation", discardLock is not null);
            if (discardLock is not null) Invoke(discardLock, "7"); // IDNO (discard)
            if (!skipClipboard) Check("lock clears the active copy immediately", ReadClipboard() != deepseekKey);
            Check("lock hides editor, details and paste", Find(w, "MasterBox") is not null
                && Find(w, "KeyInput", 200) is null && Find(w, "KeyText", 200) is null && Find(w, "PasteButton", 200) is null);
            Shot(w, "07-locked");
            Set(w, "MasterBox", "wrong-password");
            Invoke(w, "UnlockButton");
            Check("wrong password is refused", WaitText(w, "LockError", t => t.Contains("不对"), 8000));
            Invoke(w, "MasterRevealButton");
            Set(w, "MasterPlainBox", "wrong-password-revealed");
            Must(w, "UnlockButton").SetFocus();
            Invoke(w, "UnlockButton");
            Check("revealed wrong password keeps focus on MasterPlainBox",
                WaitFor(() =>
                    Find(w, "UnlockButton", 100) is { Current.IsEnabled: true }
                    && Find(w, "LockError", 100) is { } err && err.Current.Name.Contains("不对")
                    && Find(w, "MasterPlainBox", 100) is { Current.HasKeyboardFocus: true } plain ? plain : null, 8000) is not null);
            Set(w, "MasterPlainBox", password);
            Invoke(w, "UnlockButton");
            Check("unlock restores only saved entries", WaitText(w, "CountText", t => t == $"{total} 个", 15000));
            Check("lock cleared search and discarded draft", Value(w, "SearchBox") == "" && Find(w, "KeyInput", 200) is null
                && Must(w, "AddButton").Current.IsEnabled);
            Check("pinned entry stays on top after unlock", ListOrder(w).FirstOrDefault() == "DeepSeek 主账号");

            Invoke(w, "DeleteButton");
            var box = WaitFor(() => OtherWindow(app, w), 5000);
            Check("delete asks for confirmation", box is not null);
            if (box is not null) Invoke(box, "1"); // IDOK
            total--;
            Check("entry deleted", WaitText(w, "CountText", t => t == $"{total} 个"));

            Check("list item can be selected by name", SelectListItem(w, "Anthropic"));
            Invoke(w, "AddButton");
            Set(w, "KeyInput", "sk-ant-api03-pinorder0000000000000000wxyz");
            Set(w, "NameInput", "Zeta 备用");
            Invoke(w, "SaveButton");
            total++;
            Check("entry added for the pin order check", WaitText(w, "CountText", t => t == $"{total} 个"));
            Check("new entry can be selected by name", SelectListItem(w, "Zeta 备用"));
            Invoke(w, "PinButton");
            var expectedOrder = new List<string> { "Zeta 备用", "Anthropic" };
            if (!skipClipboard) expectedOrder.AddRange(["GitHub", "Hugging Face"]);
            Check("pinning another entry reorders the list", WaitFor(() =>
                ListOrder(w).SequenceEqual(expectedOrder) ? w : null, 3000) is not null);

            app.CloseMainWindow();
            app.WaitForExit(5000);
            app = Launch(exe, data);
            w = MainWindow(app);
            Set(w, "MasterBox", password);
            Invoke(w, "UnlockButton");
            Check("remaining entries persist after restart", WaitText(w, "CountText", t => t == $"{total} 个", 15000));
            Check("pin survives a restart", WaitFor(() => ListOrder(w).SequenceEqual(expectedOrder) ? w : null, 3000) is not null);

            // Fill the list beyond the pane height so the custom scrollbar shows up in the screenshot.
            for (int i = 1; i <= 9; i++)
            {
                WaitFor(() => Find(w, "AddButton", 200) is { Current.IsEnabled: true } btn ? btn : null, 5000);
                Invoke(w, "AddButton");
                Set(w, "KeyInput", $"sk-proj-scrollfill{i:00}-0123456789abcdef");
                Set(w, "NameInput", $"滚动测试 {i:00}");
                Invoke(w, "SaveButton");
                WaitText(w, "CountText", t => t == $"{total + i} 个", 5000);
            }
            Check("long list fills up", WaitText(w, "CountText", t => t == $"{total + 9} 个"));
            ScrollTo(w, "EntryList", 55);
            Shot(w, "08-list-scrolled");

            if (!skipIdle)
            {
                Invoke(w, "AddButton");
                Set(w, "NameInput", "写到一半的草稿");
                Console.WriteLine("  ..   waiting for the 1-minute idle lock");
                Check("locks itself after 1 idle minute", WaitFor(() => Find(w, "AddButton", 200) is null ? w : null, 90_000) is not null);
                Set(w, "MasterBox", password);
                Invoke(w, "UnlockButton");
                Check("unfinished draft comes back after the idle lock", WaitText(w, "RecoveryBannerText", t => t.Contains("已恢复"), 15000)
                    && Value(w, "NameInput") == "写到一半的草稿");
                Shot(w, "09-draft-recovered");
            }
        }
        catch (Exception ex)
        {
            Failures.Add("crashed: " + ex);
            Console.WriteLine(ex);
        }
        finally
        {
            if (!app.HasExited) { app.Kill(); app.WaitForExit(5000); }
            Directory.Delete(data, recursive: true);
        }

        try { CheckRestoreOnFirstRun(exe); }
        catch (Exception ex)
        {
            Failures.Add("restore crashed: " + ex);
            Console.WriteLine(ex);
        }

        Console.WriteLine(Failures.Count == 0 ? "\nUI 冒烟测试全部通过" : $"\n{Failures.Count} 项失败：\n  " + string.Join("\n  ", Failures));
        Console.WriteLine("截图：" + shotDir);
        return Failures.Count == 0 ? 0 : 1;
    }

    /// <summary>A new PC: pick an exported backup on the create screen, unlock it with its own password.</summary>
    static void CheckRestoreOnFirstRun(string exe)
    {
        const string backupPassword = "backup-password-456";
        var dir = Path.Combine(Path.GetTempPath(), "keybox-ui-restore-" + Guid.NewGuid().ToString("N")[..8]);
        var data = Path.Combine(dir, "data");
        var backup = Path.Combine(dir, "keybox-backup.json");
        Directory.CreateDirectory(data);
        var source = Vault.Create(backup, backupPassword);
        source.Data.Entries.Add(new ApiEntry
        {
            Name = "很久没换的 Key", Provider = "OpenAI", Key = "sk-proj-old-0123456789abcdef",
            ConsoleUrl = "https://platform.openai.com/api-keys", SecretRotatedAt = DateTime.Now.AddDays(-200),
        });
        // Also the demo vault in the README screenshots, so give the rest believable presets.
        foreach (var (name, provider, key, pinned) in new[]
        {
            ("DeepSeek 主账号", "DeepSeek", "sk-0123456789abcdef0123456789abcd", true),
            ("Claude 写作", "Anthropic", "sk-ant-api03-FAKEkeyForUiTest000000000000000abcd", false),
            ("Gemini 免费额度", "Google Gemini", "AIzaFAKE0123456789abcdefghijklmnopq", false),
            ("GitHub 发布", "GitHub", "ghp_fake0123456789abcdefghijklmnopq", false),
            ("硅基流动", "硅基流动", "sk-siliconfake0123456789abcdefghij", false),
        })
        {
            var preset = Providers.Find(provider)!;
            source.Data.Entries.Add(new ApiEntry
            {
                Name = name, Provider = provider, Key = key, Pinned = pinned,
                BaseUrl = preset.BaseUrl, EnvVar = preset.EnvVar, ConsoleUrl = preset.ConsoleUrl,
            });
        }
        source.Save();
        source.Close();

        var app = Launch(exe, data);
        try
        {
            var w = MainWindow(app);
            Invoke(w, "RestoreFromFileButton");
            var picker = WaitFor(() => OtherWindow(app, w), 8000) ?? throw new InvalidOperationException("no file picker");
            var fileName = WaitFor(() => picker.FindFirst(TreeScope.Descendants, new AndCondition(
                new PropertyCondition(AutomationElement.AutomationIdProperty, "1148"),
                new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Edit))), 8000)
                ?? throw new InvalidOperationException("no file name box");
            ((ValuePattern)fileName.GetCurrentPattern(ValuePattern.Pattern)).SetValue(backup);
            Invoke(picker, "1"); // IDOK
            var restore = WaitFor(() => OtherWindow(app, w) is { } o && Find(o, "ConfirmButton", 200) is not null ? o : null, 8000)
                ?? throw new InvalidOperationException("no restore window");
            var confirmRect = Must(restore, "ConfirmButton").Current.BoundingRectangle;
            var cancelRect = Must(restore, "CancelButton").Current.BoundingRectangle;
            Check("restore dialog places ConfirmButton left of CancelButton", confirmRect.Right <= cancelRect.Left);
            Set(restore, "PasswordBox", "wrong-password");
            Invoke(restore, "ConfirmButton");
            Check("restore refuses a wrong backup password", WaitText(restore, "ErrorText", t => t.Contains("不对"), 8000)
                && !File.Exists(Path.Combine(data, "vault.json")));
            Shot(restore, "10-restore");
            Set(restore, "PasswordBox", backupPassword);
            Must(restore, "PasswordBox").SetFocus();
            SendKey(restore, 0x0D /* VK_RETURN */);
            Check("restore unlocks the backup on a new PC via Enter", WaitText(w, "CountText", t => t == "6 个", 15000)
                && File.Exists(Path.Combine(data, "vault.json")) && File.Exists(backup));

            Invoke(w, "FilterStaleButton");
            Check("rotation filter keeps only the old key", WaitText(w, "CountText", t => t == "1 / 6"));
            Check("rotation banner names the age", WaitText(w, "RotationBannerText", t => t.Contains("200 天")));
            var banner = Must(w, "RotationBannerText").Current.BoundingRectangle;
            Check("rotation banner text wraps instead of running under its buttons",
                banner.Right <= Must(w, "RotationConsoleButton").Current.BoundingRectangle.Left);
            Shot(w, "11-rotation", clean: true);
            Invoke(w, "FilterAllButton");
            Check("pinned demo entry can be selected", SelectListItem(w, "DeepSeek 主账号"));
            Shot(w, "12-showcase", clean: true);

            Set(w, "SearchBox", "GITHUB\u3000发布");
            Check("search narrows the list but leaves both vault-wide counts intact",
                WaitText(w, "CountText", t => t == "1 / 6")
                && WaitText(w, "FilterStaleButton", t => t == "待轮换 1")
                && WaitText(w, "FilterMissingEnvButton", t => t == "缺变量名 1"));
            Set(w, "SearchBox", "");
            Invoke(w, "FilterMissingEnvButton");
            Check("only the old key has no variable", WaitText(w, "CountText", t => t == "1 / 6")
                && WaitText(w, "RotationBannerText", t => t.Contains("200 天")));
            Invoke(w, "EditButton");
            Set(w, "EnvInput", "KEYBOX_UI_TEST_OPENAI_API_KEY");
            Invoke(w, "SaveButton");
            Check("editing the variable refreshes the badges and preserves rotation age",
                WaitText(w, "CountText", t => t == "6 个")
                && Find(w, "FilterMissingEnvButton", 300) is null
                && WaitText(w, "FilterStaleButton", t => t == "待轮换 1"));
        }
        finally
        {
            if (!app.HasExited) { app.Kill(); app.WaitForExit(5000); }
            Directory.Delete(dir, recursive: true);
        }
    }

    static void CheckCustomTestPrompt(Process app, AutomationElement w, string key)
    {
        // Even if consent regresses, the only possible target is a socket owned by this test.
        using var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var origin = "http://" + listener.LocalEndpoint;
        Invoke(w, "EditButton");
        Check("existing key stays masked in editor", Must(w, "KeyInput").Current.IsPassword);
        Set(w, "BaseInput", "http://relay.invalid/v1");
        Invoke(w, "SaveButton");
        Check("non-local HTTP cannot be saved", WaitText(w, "EditError", s => s.Contains("HTTPS")));
        Set(w, "BaseInput", origin + "/v1");
        Check("editing target preserves name and provider", Value(w, "NameInput") == "DeepSeek 主账号"
            && Value(w, "ProviderBox") == "DeepSeek");
        Invoke(w, "SaveButton");
        Check("editing target leaves secret masked", WaitValue(w, "KeyText", v => v.Contains('•') && !v.Contains(key)));
        ScrollTo(w, "DetailView", 100);
        Invoke(w, "TestButton");
        var prompt = WaitFor(() => OtherWindow(app, w), 5000)
            ?? throw new InvalidOperationException("no confirmation before sending to custom endpoint");
        var text = string.Join(" ", prompt.FindAll(TreeScope.Descendants,
            new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text))
            .Cast<AutomationElement>().Select(el => el.Current.Name));
        Check("test prompt shows exact origin without key", text.Contains(origin) && !text.Contains(key));
        Invoke(prompt, "2"); // IDCANCEL
        Check("cancelling keeps test idle and sends nothing", Must(w, "TestButton").Current.IsEnabled && !listener.Pending());
        ScrollTo(w, "DetailView", 0);
        Check("editing keeps the entry pinned", ListOrder(w).FirstOrDefault() == "DeepSeek 主账号");
    }

    // The desktop service may briefly hold the clipboard after a write, especially on hosted runners.
    // Never interpret a failed read as successful expiry.
    static T RetryClipboard<T>(Func<T> op)
    {
        for (var attempt = 0; ; attempt++)
        {
            try { return op(); }
            catch (ExternalException ex) when (ex.ErrorCode == unchecked((int)0x800401D0) && attempt < 20)
            { Thread.Sleep(50); }
        }
    }

    static string ReadClipboard() => RetryClipboard(() => WinClipboard.GetText());
    static void WriteClipboard(string text) => RetryClipboard(() => { WinClipboard.SetText(text); return true; });

    static void CheckClipboard(AutomationElement w, string key)
    {
        Invoke(w, "CopyKeyButton");
        Check("copy puts the key on the clipboard", WaitFor(() => ReadClipboard() == key ? w : null, 2200) != null);
        var formats = RetryClipboard(() => WinClipboard.GetDataObject()?.GetFormats() ?? Array.Empty<string>());
        Check("copy opts out of history and cloud", formats.Contains("CanIncludeInClipboardHistory")
            && formats.Contains("CanUploadToCloudClipboard") && formats.Contains("ExcludeClipboardContentFromMonitorProcessing"));
        Check("toast confirms the copy", WaitText(w, "ToastText", t => t.Contains("已复制")));
        Check("clipboard cleared after 3 s", WaitFor(() => ReadClipboard() != key ? w : null, 6000) is not null);
        Invoke(w, "CopyKeyButton");
        Check("second copy succeeds", ReadClipboard() == key);
        const string replacement = "synthetic-clipboard-replacement";
        WriteClipboard(replacement);
        Thread.Sleep(4000);
        Check("expired copy cannot erase a newer clipboard item", ReadClipboard() == replacement);
    }

    static void CheckBatchPaste(Process app, AutomationElement w, string stored)
    {
        const string github = "ghp_fake_for_batch_123456";
        const string hf = "hf_fake_for_batch_456789";
        WriteClipboard($"""
            GITHUB_TOKEN={github}
            HF_TOKEN={hf}
            GH_TOKEN={github}
            DEEPSEEK_API_KEY={stored}
            OPENAI_API_KEY=sk-ant-conflicting-test
            UNRECOGNIZED_TOKEN=opaque-test-token
            PATH=not-imported
            """);
        Invoke(w, "PasteButton");
        var preview = WaitFor(() => OtherWindow(app, w), 5000)
            ?? throw new InvalidOperationException("expected masked batch preview");
        Check("preview reports unique, repeated and skipped lines",
            WaitText(preview, "Summary", s => s.Contains("5 个") && s.Contains("重复 1") && s.Contains("跳过 1")));
        // The list is virtualized, so rows below the fold are created a moment after the window opens.
        AutomationElement[] rows = [];
        WaitFor(() =>
        {
            rows = preview.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.CheckBox))
                .Cast<AutomationElement>().ToArray();
            return rows.Length >= 5 ? preview : null;
        }, 3000);
        Check("only unambiguous new entries preselected", rows.Length == 5 && rows.Count(r => !r.Current.IsEnabled) == 1
            && rows.Count(r => ((TogglePattern)r.GetCurrentPattern(TogglePattern.Pattern)).Current.ToggleState == ToggleState.On) == 2);
        Check("preview never exposes full keys", !preview.FindAll(TreeScope.Descendants, Condition.TrueCondition)
            .Cast<AutomationElement>().Any(el => el.Current.Name.Contains(github) || el.Current.Name.Contains(hf) || el.Current.Name.Contains(stored)));
        Shot(preview, "05b-batch");
        Invoke(preview, "ImportButton");
        Check("only approved rows saved", WaitText(w, "CountText", t => t == "4 个"));
        WriteClipboard("GITHUB_TOKEN=" + github);
        Invoke(w, "PasteButton");
        Check("duplicate paste locates existing entry", WaitText(w, "ToastText", t => t.Contains("已定位"))
            && WaitText(w, "CountText", t => t == "4 个"));
    }

    static Process Launch(string exe, string data) =>
        Process.Start(new ProcessStartInfo(exe, $"--data \"{data}\"") { UseShellExecute = false })!;

    static void Check(string name, bool ok)
    {
        Console.WriteLine((ok ? "  ok   " : "  FAIL ") + name);
        if (!ok) Failures.Add(name);
    }

    static T? WaitFor<T>(Func<T?> probe, int timeoutMs) where T : class
    {
        var sw = Stopwatch.StartNew();
        do
        {
            try { if (probe() is { } hit) return hit; } catch (ElementNotAvailableException) { }
            Thread.Sleep(100);
        } while (sw.ElapsedMilliseconds < timeoutMs);
        return null;
    }

    static AutomationElement MainWindow(Process p) =>
        WaitFor(() => AutomationElement.RootElement.FindFirst(TreeScope.Children,
            new PropertyCondition(AutomationElement.ProcessIdProperty, p.Id)), 15000)
        ?? throw new TimeoutException("KeyBox window did not appear");

    static AutomationElement? OtherWindow(Process p, AutomationElement main)
    {
        var all = AutomationElement.RootElement.FindAll(TreeScope.Children, new AndCondition(
            new PropertyCondition(AutomationElement.ProcessIdProperty, p.Id),
            new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Window)));
        foreach (AutomationElement el in all)
            if (!Automation.Compare(el, main)) return el;
        // owned dialogs can also appear as children of the main window
        return main.FindFirst(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Window));
    }

    static AutomationElement? Find(AutomationElement root, string id, int timeoutMs = 5000) =>
        WaitFor(() =>
        {
            var el = root.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, id));
            return el is not null && !el.Current.IsOffscreen ? el : null;
        }, timeoutMs);

    static AutomationElement? ListElement(AutomationElement root) =>
        root.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, "EntryList"));

    static List<string> ListOrder(AutomationElement root)
    {
        var list = ListElement(root);
        if (list is null) return [];
        return list.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem))
            .Cast<AutomationElement>().Select(e => e.Current.Name).ToList();
    }

    static AutomationElement? FindListItem(AutomationElement root, string name) =>
        ListElement(root)?.FindFirst(TreeScope.Children, new AndCondition(
            new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem),
            new PropertyCondition(AutomationElement.NameProperty, name)));

    static bool SelectListItem(AutomationElement root, string name)
    {
        var item = FindListItem(root, name);
        if (item?.TryGetCurrentPattern(SelectionItemPattern.Pattern, out var pattern) != true) return false;
        ((SelectionItemPattern)pattern).Select();
        Thread.Sleep(250);
        return true;
    }

    static void ScrollTo(AutomationElement root, string viewerId, double percent)
    {
        var viewer = root.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, viewerId));
        if (viewer is not null && viewer.TryGetCurrentPattern(ScrollPattern.Pattern, out var pattern)
            && pattern is ScrollPattern scroll && scroll.Current.VerticallyScrollable)
        {
            scroll.SetScrollPercent(ScrollPattern.NoScroll, percent);
            Thread.Sleep(150);
        }
    }

    static AutomationElement Must(AutomationElement root, string id)
    {
        if (Find(root, id, 300) is { } visible) return visible;
        // WPF clips the bottom of scrollable panels on smaller displays and high DPI.
        var element = root.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, id));
        if (element is not null && element.Current.IsEnabled && element.Current.IsKeyboardFocusable)
            element.SetFocus();
        return Find(root, id) ?? throw new InvalidOperationException("element not found: " + id);
    }

    static void Set(AutomationElement root, string id, string value) =>
        ((ValuePattern)Must(root, id).GetCurrentPattern(ValuePattern.Pattern)).SetValue(value);

    static string Value(AutomationElement root, string id) =>
        ((ValuePattern)Must(root, id).GetCurrentPattern(ValuePattern.Pattern)).Current.Value;

    static void Invoke(AutomationElement root, string id)
    {
        ((InvokePattern)Must(root, id).GetCurrentPattern(InvokePattern.Pattern)).Invoke();
        Thread.Sleep(250);
    }

    static bool WaitText(AutomationElement root, string id, Func<string, bool> ok, int timeoutMs = 5000) =>
        WaitFor(() => Find(root, id, 200) is { } el && ok(el.Current.Name) ? el : null, timeoutMs) is not null;

    static bool WaitValue(AutomationElement root, string id, Func<string, bool> ok, int timeoutMs = 5000) =>
        WaitFor(() => Find(root, id, 200) is { } el && ok(((ValuePattern)el.GetCurrentPattern(ValuePattern.Pattern)).Current.Value) ? el : null, timeoutMs) is not null;

    /// <param name="clean">Wait for the toast to go away first, for the screenshots in the README.</param>
    static void Shot(AutomationElement window, string name, bool clean = false)
    {
        if (clean) WaitFor(() => Find(window, "ToastText", 100) is null ? window : null, 7000);
        Thread.Sleep(350); // let animations settle
        var hwnd = new IntPtr(window.Current.NativeWindowHandle);
        GetWindowRect(hwnd, out var r);
        using var bmp = new Bitmap(r.Right - r.Left, r.Bottom - r.Top, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bmp))
        {
            var hdc = g.GetHdc();
            PrintWindow(hwnd, hdc, 2 /* PW_RENDERFULLCONTENT */);
            g.ReleaseHdc(hdc);
        }
        bmp.Save(Path.Combine(shotDir, name + ".png"), ImageFormat.Png);
    }

    static void SendChord(AutomationElement window, byte key, bool shift = false)
    {
        SetForegroundWindow(new IntPtr(window.Current.NativeWindowHandle));
        Thread.Sleep(100);
        keybd_event(0x11 /* VK_CONTROL */, 0, 0, 0);
        if (shift) keybd_event(0x10 /* VK_SHIFT */, 0, 0, 0);
        keybd_event(key, 0, 0, 0);
        keybd_event(key, 0, 2 /* KEYEVENTF_KEYUP */, 0);
        if (shift) keybd_event(0x10 /* VK_SHIFT */, 0, 2, 0);
        keybd_event(0x11 /* VK_CONTROL */, 0, 2, 0);
        Thread.Sleep(250);
    }

    static void SendKey(AutomationElement window, byte key)
    {
        SetForegroundWindow(new IntPtr(window.Current.NativeWindowHandle));
        Thread.Sleep(100);
        uint extended = key is 0x2E or (>= 0x21 and <= 0x28) ? 1u : 0u; // KEYEVENTF_EXTENDEDKEY for Delete and navigation keys
        keybd_event(key, 0, extended, 0);
        keybd_event(key, 0, extended | 2 /* KEYEVENTF_KEYUP */, 0);
        Thread.Sleep(250);
    }

    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool GetWindowRect(IntPtr hWnd, out RECT rect);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool PrintWindow(IntPtr hWnd, IntPtr hdc, uint flags);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetForegroundWindow(IntPtr hWnd);

    [LibraryImport("user32.dll")]
    private static partial void keybd_event(byte bVk, byte bScan, uint dwFlags, nuint dwExtraInfo);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetProcessDpiAwarenessContext(nint value);
}
