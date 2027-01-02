// Plain console checks for KeyBox's core (no test framework needed): dotnet run --project tests/KeyBox.Tests
using System.Collections;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using KeyBox.Core;

if (args is ["--write-fixture", var fixtureDir])
{
    Fixtures.WriteWindows(fixtureDir);
    Console.WriteLine("wrote windows-vault.json and windows-expect.json to " + Path.GetFullPath(fixtureDir));
    return 0;
}

var failures = new List<string>();
int passed = 0;

void Check(string name, bool ok)
{
    if (ok) passed++;
    else failures.Add(name);
    Console.WriteLine((ok ? "  ok   " : "  FAIL ") + name);
}

void Throws<T>(string name, Action action) where T : Exception
{
    try { action(); Check(name + "（应抛出 " + typeof(T).Name + "）", false); }
    catch (T) { Check(name, true); }
    catch (Exception ex) { Check($"{name}（抛出了 {ex.GetType().Name}: {ex.Message}）", false); }
}

var tmp = Path.Combine(Path.GetTempPath(), "keybox-tests-" + Guid.NewGuid().ToString("N")[..8]);
Directory.CreateDirectory(tmp);
var paths = new DataPaths(tmp);

try
{
    Console.WriteLine("Vault");
    var v = Vault.Create(paths.Vault, "correct horse 电池", iterations: 100_000);
    v.Data.Entries.Add(new ApiEntry { Name = "DeepSeek 主账号", Provider = "DeepSeek", Key = "sk-test-0123456789abcdef", EnvVar = "DEEPSEEK_API_KEY" });
    v.Save();
    var raw = File.ReadAllText(paths.Vault);
    Check("file does not contain the key in plaintext", !raw.Contains("0123456789abcdef") && !raw.Contains("DeepSeek 主账号"));
    Check("previous version kept as .bak", File.Exists(paths.Vault + ".bak"));

    var reopened = Vault.Open(paths.Vault, "correct horse 电池");
    Check("round-trips entries", reopened.Data.Entries.Count == 1 && reopened.Data.Entries[0].Key == "sk-test-0123456789abcdef");
    Check("round-trips Chinese text", reopened.Data.Entries[0].Name == "DeepSeek 主账号");
    Throws<WrongPasswordException>("wrong password is rejected", () => Vault.Open(paths.Vault, "correct horse 电池!"));

    // Same password typed as decomposed Unicode (e.g. é as e + U+0301) still unlocks.
    var v2Path = Path.Combine(tmp, "nfc.json");
    Vault.Create(v2Path, "caf\u00e9-password", iterations: 100_000).Close();
    Check("password is Unicode-normalised", Vault.Open(v2Path, "cafe\u0301-password").IsOpen);

    // Tampering with the ciphertext or with the header both fail authentication.
    var node = JsonNode.Parse(raw)!;
    var blob = Convert.FromBase64String((string)node["data"]!);
    blob[3] ^= 0x01;
    node["data"] = Convert.ToBase64String(blob);
    var tampered = Path.Combine(tmp, "tampered.json");
    File.WriteAllText(tampered, node.ToJsonString());
    Throws<WrongPasswordException>("modified ciphertext is detected", () => Vault.Open(tampered, "correct horse 电池"));

    node = JsonNode.Parse(raw)!;
    node["kdf"]!["iterations"] = 100_001;
    File.WriteAllText(tampered, node.ToJsonString());
    Throws<WrongPasswordException>("modified header is detected", () => Vault.Open(tampered, "correct horse 电池"));

    node = JsonNode.Parse(raw)!;
    node["kdf"]!["iterations"] = 10;
    File.WriteAllText(tampered, node.ToJsonString());
    Throws<InvalidDataException>("absurdly low iteration count is refused", () => Vault.Open(tampered, "correct horse 电池"));

    Check("CheckPassword accepts the right password", reopened.CheckPassword("correct horse 电池"));
    Check("CheckPassword rejects a wrong one", !reopened.CheckPassword("nope nope"));

    Console.WriteLine("Device unlock (DPAPI)");
    DeviceUnlock.Enable(paths, reopened);
    var quick = DeviceUnlock.TryOpen(paths);
    Check("quick unlock opens the vault", quick is not null && quick.Data.Entries.Count == 1);
    Check("device.key does not hold the raw key", !File.ReadAllText(paths.DeviceKey).Contains(Convert.ToBase64String(reopened.ExportKey())));

    using (var pending = Vault.PrepareKey("a brand new secret"))
        reopened.Rekey(pending);
    Check("new password works after change", Vault.Open(paths.Vault, "a brand new secret").Data.Entries.Count == 1);
    Throws<WrongPasswordException>("old password stops working", () => Vault.Open(paths.Vault, "correct horse 电池"));
    Check("stale device key is refused and removed", DeviceUnlock.TryOpen(paths) is null && !DeviceUnlock.IsEnabled(paths));
    Check("new vault uses full iteration count", JsonNode.Parse(File.ReadAllText(paths.Vault))!["kdf"]!["iterations"]!.GetValue<int>() == Vault.DefaultIterations);
    Throws<IOException>("Create refuses to overwrite", () => Vault.Create(paths.Vault, "whatever123"));

    reopened.Close();
    Check("Close forgets entries and key", !reopened.IsOpen && reopened.Data.Entries.Count == 0);
    Throws<InvalidOperationException>("Save after Close is refused", reopened.Save);
    await QuickUnlockChecks.RunAsync(Check, tmp);
    await SecureClipboardChecks.RunAsync(Check);

    Console.WriteLine("Providers");
    CatalogChecks.Run(Check);
    SmartFillChecks.Run(Check);
    VaultGuardChecks.Run(Check, tmp);
    SettingsChecks.Run(Check);
    await VaultGuardChecks.RunAsync(Check, tmp);
    DraftProtectionChecks.Run(Check, tmp);
    Check("sk-ant- → Anthropic", Providers.GuessFromKey("sk-ant-api03-xyz")?.Name == "Anthropic");
    Check("sk-or- → OpenRouter", Providers.GuessFromKey("sk-or-v1-abc")?.Name == "OpenRouter");
    Check("sk-proj- → OpenAI", Providers.GuessFromKey("sk-proj-abc")?.Name == "OpenAI");
    Check("github_pat_ → GitHub", Providers.GuessFromKey("github_pat_11ABC")?.Name == "GitHub");
    Check("AIza → Gemini", Providers.GuessFromKey("AIzaSyA-1234")?.Name == "Google Gemini");
    Check("bare sk- is not guessed", Providers.GuessFromKey("sk-0123456789") is null);
    Check("DEEPSEEK_API_KEY → DeepSeek", Providers.GuessFromEnvVar("DEEPSEEK_API_KEY")?.Name == "DeepSeek");
    Check("HF_TOKEN → Hugging Face", Providers.GuessFromEnvVar("HF_TOKEN")?.Name == "Hugging Face");
    Check("GH_TOKEN → GitHub", Providers.GuessFromEnvVar("GH_TOKEN")?.Name == "GitHub");
    Check("MY_HF_TOKEN is not Hugging Face", Providers.GuessFromEnvVar("MY_HF_TOKEN")?.Name != "Hugging Face");
    Check("preset colour is stable", Providers.ColorFor("DeepSeek", "x") == "#4D6BFE");
    Check("custom colour is deterministic", Providers.ColorFor("Foo Cloud", "x") == Providers.ColorFor("foo cloud", "y"));

    Console.WriteLine("Environment scan");
    var fakeEnv = new Hashtable
    {
        ["DEEPSEEK_API_KEY"] = "sk-aaaaaaaaaaaaaaaa",
        ["Path"] = @"C:\Windows",
        ["GITHUB_TOKEN"] = "ghp_bbbbbbbbbbbbbbbbbbbb",
        ["SOME_SECRET"] = "short",
        ["OneDrive"] = @"C:\Users\x\OneDrive",
        ["STRIPE_SECRET_KEY"] = "sk_test_cccccccccccc",
    };
    var stored = new[] { new ApiEntry { Key = "ghp_bbbbbbbbbbbbbbbbbbbb" } };
    var found = EnvScanner.Candidates(fakeEnv, stored);
    Check("finds key-like variables only", found.Select(c => c.Name).OrderBy(n => n).SequenceEqual(["DEEPSEEK_API_KEY", "GITHUB_TOKEN", "STRIPE_SECRET_KEY"]));
    Check("marks already-stored keys", found.Single(c => c.Name == "GITHUB_TOKEN").AlreadyStored);
    Check("guesses provider", found.Single(c => c.Name == "STRIPE_SECRET_KEY").Guess?.Name == "Stripe");
    var imported = EnvScanner.ToEntry(found.Single(c => c.Name == "DEEPSEEK_API_KEY"));
    Check("import fills preset fields", imported.Provider == "DeepSeek" && imported.BaseUrl == "https://api.deepseek.com" && imported.EnvVar == "DEEPSEEK_API_KEY");

    Console.WriteLine("Import triage");
    var triageRows = new[]
    {
        new KeyBox.ImportWindow.Row(new EnvCandidate("OPENAI_API_KEY", "sk-proj-1234567890", Providers.GuessFromEnvVar("OPENAI_API_KEY"), false, Conflict: false, Pasted: true)),
        new KeyBox.ImportWindow.Row(new EnvCandidate("INTERNAL_TOKEN", "gw_live_1234567890", null, false, Conflict: false, Pasted: true)),
        new KeyBox.ImportWindow.Row(new EnvCandidate("OPENAI_PROXY_KEY", "sk-ant-1234567890", null, false, Conflict: true, Pasted: false)),
        new KeyBox.ImportWindow.Row(new EnvCandidate("DEEPSEEK_API_KEY", "sk-stored-12345678", Providers.GuessFromEnvVar("DEEPSEEK_API_KEY"), true, Conflict: false, Pasted: false)),
    };
    Check("default selection checks only recognized non-conflicted importable rows",
        triageRows[0].IsChecked && !triageRows[1].IsChecked && !triageRows[2].IsChecked && !triageRows[3].IsChecked);
    Check("conflict flag and source labels match paste vs env",
        !triageRows[0].IsConflict && triageRows[0].Note.StartsWith("来自 剪贴板 · ")
        && triageRows[2].IsConflict && triageRows[2].Note.StartsWith("来自 用户环境变量 · ")
        && !triageRows[3].IsConflict && triageRows[3].Note.StartsWith("来自 用户环境变量 · "));
    int notifyCount = 0;
    triageRows[1].PropertyChanged += (_, e) => { if (e.PropertyName == nameof(KeyBox.ImportWindow.Row.IsChecked)) notifyCount++; };
    KeyBox.ImportWindow.SelectAll(triageRows);
    Check("select all checks every importable row and skips already-stored",
        triageRows[0].IsChecked && triageRows[1].IsChecked && triageRows[2].IsChecked && !triageRows[3].IsChecked && notifyCount == 1);
    triageRows[3].IsChecked = true;
    Check("already-stored row cannot be checked", !triageRows[3].IsChecked);
    KeyBox.ImportWindow.DeselectAll(triageRows);
    Check("deselect all unchecks every row", triageRows.All(r => !r.IsChecked) && notifyCount == 2);
    KeyBox.ImportWindow.SelectRecognizedOnly(triageRows);
    Check("select recognized only restores safe defaults",
        triageRows[0].IsChecked && !triageRows[1].IsChecked && !triageRows[2].IsChecked && !triageRows[3].IsChecked);
    Check("import save result factory semantics",
        KeyBox.ImportSaveResult.Ok is { Succeeded: true, Aborted: false, ErrorMessage: null }
        && KeyBox.ImportSaveResult.Abort is { Succeeded: false, Aborted: true, ErrorMessage: null }
        && KeyBox.ImportSaveResult.Fail("保存失败") is { Succeeded: false, Aborted: false, ErrorMessage: "保存失败" });
    var bulkRows = Enumerable.Range(0, 500)
        .Select(i => new KeyBox.ImportWindow.Row(new EnvCandidate($"CUSTOM_KEY_{i}", $"tok_{i:D16}", null, false, Conflict: false, Pasted: true)))
        .ToList();
    KeyBox.ImportWindow.SelectAll(bulkRows);
    bulkRows[0].IsChecked = false;
    bulkRows[^1].IsChecked = false;
    Check("selection state preserved across 500 candidates",
        bulkRows.Count == 500 && bulkRows.Count(r => r.IsChecked) == 498 && !bulkRows[0].IsChecked && !bulkRows[^1].IsChecked);

    Console.WriteLine("Snippets and masking");
    Check("PowerShell quoting", Snippets.PowerShell("K", "a'b") == "$env:K = 'a''b'");
    Check("Bash quoting", Snippets.Bash("K", "a'b") == "export K='a'\\''b'");
    Check(".env plain", Snippets.DotEnv("K", "abc123") == "K=abc123");
    Check(".env quoted", Snippets.DotEnv("K", "a b\"c") == "K=\"a b\\\"c\"");
    Check("valid env names", Snippets.IsValidName("OPENAI_API_KEY") && Snippets.IsValidName("_X1"));
    Check("invalid env names", !Snippets.IsValidName("1ABC") && !Snippets.IsValidName("A-B") && !Snippets.IsValidName(""));
    Check("mask keeps 4+4", ApiEntry.Mask("sk-0123456789abcdefWXYZ") == "sk-0" + new string('•', 12) + "WXYZ");
    Check("mask shows less of a shorter key", ApiEntry.Mask("abcdefghijklmnop") == "ab" + new string('•', 12) + "op");
    Check("short secrets fully masked", ApiEntry.Mask("short123") == new string('•', 10));
    var search = new ApiEntry { Name = "工作账号", Provider = "OpenAI", EnvVar = "OPENAI_API_KEY", Notes = "MolAstria 用" };
    Check("search splits on the full-width space of a Chinese IME", search.Matches("openai\u3000molastria") && !search.Matches("openai\u3000deepseek"));
    Check("search matches all terms", search.Matches("openai molastria") && !search.Matches("openai deepseek"));

    Console.WriteLine("Pinning");
    var pinnedEntry = new ApiEntry { Name = "常用账号", Provider = "OpenAI", Key = "sk-pin-0123456789abcdef" };
    Check("entries are unpinned by default", !pinnedEntry.Pinned && pinnedEntry.PinLabel == "置顶" && pinnedEntry.PinGlyph == "\uE718");
    pinnedEntry.Pinned = true;
    Check("pinned entries offer unpin", pinnedEntry.PinLabel == "取消置顶" && pinnedEntry.PinGlyph == "\uE77A" && pinnedEntry.PinTip.Length > 0);
    Check("clone keeps the pinned flag", pinnedEntry.Clone().Pinned);
    var editedPin = pinnedEntry.Clone();
    editedPin.CopyFrom(new ApiEntry { Name = "改过的名字", Provider = "OpenAI", Key = "sk-pin-0123456789abcdef" });
    Check("editing fields keeps the pinned flag", editedPin.Pinned && editedPin.Name == "改过的名字");
    string pinnedJson = JsonSerializer.Serialize(pinnedEntry, Vault.Json);
    string plainJson = JsonSerializer.Serialize(new ApiEntry { Name = "普通账号", Key = "sk-plain-0123456789abcdef" }, Vault.Json);
    Check("only pinned entries write the pinned field", pinnedJson.Contains("\"pinned\": true") && !plainJson.Contains("pinned"));
    Check("pinned flag survives JSON", JsonSerializer.Deserialize<ApiEntry>(pinnedJson, Vault.Json)!.Pinned);
    Check("entries without the field default to unpinned", !JsonSerializer.Deserialize<ApiEntry>(plainJson, Vault.Json)!.Pinned
        && !JsonSerializer.Deserialize<ApiEntry>("""{"id":"a","name":"旧条目","key":"sk-old-0123456789abcdef"}""", Vault.Json)!.Pinned);
    var pinPath = Path.Combine(tmp, "pinned.json");
    var pinVault = Vault.Create(pinPath, "pin-test-password", iterations: 100_000);
    pinVault.Data.Entries.Add(pinnedEntry);
    pinVault.Data.Entries.Add(new ApiEntry { Name = "普通账号", Key = "sk-plain-0123456789abcdef" });
    pinVault.Save();
    var reopenedPin = Vault.Open(pinPath, "pin-test-password");
    Check("pinned flag round-trips through the encrypted vault", reopenedPin.Data.Entries[0].Pinned && !reopenedPin.Data.Entries[1].Pinned);
    reopenedPin.Close();

    Console.WriteLine("Key tester (local mock server)");
    using var server = new MockServer();
    var target = server.Url.TrimEnd('/');
    ApiEntry Relay(string path = "v1", string key = "good-key", string provider = "我的中转") =>
        new() { Provider = provider, BaseUrl = server.Url + path, Key = key };
    Check("no additional approval for official preset", KeyTester.ConfirmationTarget(new ApiEntry { Provider = "OpenAI", Key = "sk-proj-test" }) is null);
    Check("prefix conflict requires confirmation", KeyTester.ConfirmationTarget(new ApiEntry { Provider = "OpenAI", Key = "sk-ant-test" }) == "https://api.openai.com");
    Check("variable conflict requires confirmation", KeyTester.ConfirmationTarget(new ApiEntry { Provider = "OpenAI", Key = "test", EnvVar = "GITHUB_TOKEN" }) == "https://api.openai.com");
    Check("changed preset path requires confirmation", KeyTester.ConfirmationTarget(new ApiEntry { Provider = "OpenAI", Key = "test", BaseUrl = "https://api.openai.com/relay" }) == "https://api.openai.com");
    Check("custom origin includes port, excludes path", KeyTester.ConfirmationTarget(Relay()) == target);
    Check("default port normalized", KeyTester.ConfirmationTarget(new ApiEntry { Key = "test", BaseUrl = "https://RELAY.test:443/v1" }) == "https://relay.test");
    Check("loopback allowed", new[] { "http://localhost", "http://127.0.0.1:5000", "http://[::1]" }
        .All(url => KeyTester.CanTest(new ApiEntry { Key = "test", BaseUrl = url })));
    Check("rejects non-local HTTP, userinfo, queries, ambiguous hosts and paths", new[]
    {
        "http://relay.test", "http://localhost.relay.test", "http://127.1", "http://2130706433",
        "https://u:p@relay.test", "https://relay.test?key=x", "https://relay.test/#f", "https://relay.test:0",
        "https://relay.test/a/../v1", "https://relay.test/%2e%2e", "https://relay.test\\v1", "https://relay.test\n",
        "file:///no", "data:text/plain", "https://"
    }.All(url => !KeyTester.CanTest(new ApiEntry { Key = "test", BaseUrl = url })));
    Check("invalid header values blocked", new[] { "x\r\nInjected: 1", "two words", "a\0b", "a\tb", "密钥", new string('a', 16385) }
        .All(key => !KeyTester.CanTest(Relay(key: key))));
    var denied = await KeyTester.TestAsync(Relay());
    var stale = await KeyTester.TestAsync(Relay(), confirmedOrigin: "https://other.test");
    Check("missing or stale approval sends no request", !denied.Ok && !stale.Ok && server.LastHeaders is null);
    try
    {
        await KeyTester.TestAsync(Relay(), new CancellationToken(true), target);
        Check("cancelled request is not sent", false);
    }
    catch (OperationCanceledException) { Check("cancelled request is not sent", server.LastHeaders is null); }
    var ok = await KeyTester.TestAsync(Relay(), confirmedOrigin: target);
    Check("OpenAI-compatible success counts models: " + ok.Message, ok.Ok && ok.Message.Contains("可用模型 3 个"));
    var bad = await KeyTester.TestAsync(Relay(key: "bad-key"), confirmedOrigin: target);
    Check("401 doesn't echo body", !bad.Ok && bad.Message.Contains("401") && !bad.Message.Contains("bad-key"));
    Check("no cookies or cached responses", server.LastHeaders?["Cookie"] is null && server.LastHeaders?["Cache-Control"]?.Contains("no-store") == true);
    var ds = await KeyTester.TestAsync(Relay("", provider: "DeepSeek"), confirmedOrigin: target);
    Check("DeepSeek adds balance: " + ds.Message, ds.Ok && ds.Message.Contains("余额 ¥110.00"));
    var claude = await KeyTester.TestAsync(Relay("", provider: "Anthropic"), confirmedOrigin: target);
    Check("Anthropic uses x-api-key: " + claude.Message, claude.Ok && server.LastHeaders?["x-api-key"] == "good-key" && server.LastHeaders?["anthropic-version"] is not null);
    Check("no base URL, unknown provider → not testable", !KeyTester.CanTest(new ApiEntry { Provider = "某云", Key = "k" }));
    var redirected = await KeyTester.TestAsync(Relay("redirect", provider: "Anthropic"), confirmedOrigin: target);
    Check("credentialed redirects blocked", !redirected.Ok && redirected.Message.Contains("302") && !server.Followed);
    var limited = await KeyTester.TestAsync(Relay("limited"), confirmedOrigin: target);
    Check("429 cannot prove validity", !limited.Ok && limited.Message.Contains("429") && !limited.Message.Contains("good-key"));
    var malformed = await KeyTester.TestAsync(Relay("malformed"), confirmedOrigin: target);
    Check("unexpected 200 fails without echo", !malformed.Ok && !malformed.Message.Contains("good-key"));
    var large = await KeyTester.TestAsync(Relay("large"), confirmedOrigin: target);
    Check("response size limited", !large.Ok && large.Message.Contains("过大"));

    var sw = Stopwatch.StartNew();
    var dsSlow = await KeyTester.TestAsync(Relay("slow", provider: "DeepSeek"), confirmedOrigin: target);
    sw.Stop();
    Check($"DeepSeek probes run concurrently ({sw.ElapsedMilliseconds} ms): " + dsSlow.Message,
        dsSlow.Ok && dsSlow.Message.Contains("可用模型 3 个") && dsSlow.Message.Contains("余额 ¥110.00") && sw.ElapsedMilliseconds < 550);

    var dsNoBal = await KeyTester.TestAsync(Relay("balance-fail", provider: "DeepSeek"), confirmedOrigin: target);
    Check("DeepSeek ignores balance failure: " + dsNoBal.Message,
        dsNoBal.Ok && dsNoBal.Message.Contains("可用模型 3 个") && !dsNoBal.Message.Contains("余额"));

    server.ResetBalanceTracking();
    sw.Restart();
    var ds401 = await KeyTester.TestAsync(Relay("cancel-balance", key: "bad-key", provider: "DeepSeek"), confirmedOrigin: target);
    sw.Stop();
    var abortedOn401 = await server.WaitBalanceAbortedAsync(1500);
    Check($"DeepSeek 401 cancels balance probe ({sw.ElapsedMilliseconds} ms): " + ds401.Message,
        !ds401.Ok && ds401.Message.Contains("401") && !ds401.Message.Contains("bad-key") && sw.ElapsedMilliseconds < 2000 && abortedOn401);

    server.ResetBalanceTracking();
    sw.Restart();
    var dsMalformed = await KeyTester.TestAsync(Relay("cancel-balance/malformed", provider: "DeepSeek"), confirmedOrigin: target);
    sw.Stop();
    var abortedOnMalformed = await server.WaitBalanceAbortedAsync(1500);
    Check($"DeepSeek malformed /models cancels balance probe ({sw.ElapsedMilliseconds} ms): " + dsMalformed.Message,
        !dsMalformed.Ok && dsMalformed.Message.Contains("格式") && !dsMalformed.Message.Contains("good-key") && sw.ElapsedMilliseconds < 2000 && abortedOnMalformed);

    server.ResetBalanceTracking();
    using var cancelCts = new CancellationTokenSource();
    var cancelTask = KeyTester.TestAsync(Relay("cancel-balance/caller", provider: "DeepSeek"), cancelCts.Token, confirmedOrigin: target);
    var startedForCancel = await server.WaitBalanceStartedAsync(1500);
    cancelCts.Cancel();
    var callerCancelled = false;
    try { await cancelTask; }
    catch (OperationCanceledException) { callerCancelled = true; }
    var abortedOnCancel = await server.WaitBalanceAbortedAsync(1500);
    Check("DeepSeek caller cancellation cancels both probes", startedForCancel && callerCancelled && abortedOnCancel);

    Console.WriteLine("KeyBox 1.2 helpers and encrypted backup export");
    var now = new DateTime(2026, 12, 22, 12, 0, 0);
    var testableEntry = new ApiEntry { Name = "DeepSeek 主账号", Provider = "DeepSeek", Key = "sk-0123456789abcdef0123456789abcd", EnvVar = "DEEPSEEK_API_KEY", Pinned = true, Updated = now };
    var customEntry = new ApiEntry { Name = "内部网关", Provider = "Custom", Key = "sk-custom-0123456789abcdef", BaseUrl = "", EnvVar = "", Updated = now.AddDays(-200) };
    var recentEntry = new ApiEntry { Name = "普通条目", Provider = "Custom", Key = "sk-plain-0123456789abcdef", EnvVar = "PLAIN_API_KEY", Updated = now.AddDays(-45) };
    Check("EntryFilter.All matches all", testableEntry.Matches("", EntryFilter.All) && customEntry.Matches("", EntryFilter.All));
    Check("EntryFilter.Pinned matches pinned only", testableEntry.Matches("", EntryFilter.Pinned) && !customEntry.Matches("", EntryFilter.Pinned));
    Check("EntryFilter.Testable matches testable only", testableEntry.Matches("", EntryFilter.Testable) && !customEntry.Matches("", EntryFilter.Testable));
    var terms = ApiEntry.SearchTerms("  DEEPSEEK\u3000主账号\tAPI_KEY  ");
    Check("pre-split search terms work across fields and filters",
        terms.SequenceEqual(["DEEPSEEK", "主账号", "API_KEY"])
        && testableEntry.MatchesTerms(terms, EntryFilter.Testable, now)
        && testableEntry.MatchesTerms(terms, EntryFilter.Pinned, now)
        && !testableEntry.MatchesTerms(terms, EntryFilter.Stale, now)
        && !testableEntry.MatchesTerms(terms, EntryFilter.MissingEnvVar, now)
        && !testableEntry.MatchesTerms(ApiEntry.SearchTerms("0123456789"))
        && customEntry.MatchesTerms(ApiEntry.SearchTerms(" \t\u3000"), EntryFilter.Stale, now));
    var sidebarEntries = new[] { testableEntry, customEntry, recentEntry };
    var sidebar = VaultStats.SidebarCounts(sidebarEntries, now);
    var summary = VaultStats.Compute(sidebarEntries, now);
    Check("sidebar badges agree with full stats", sidebar == (1, 1) && sidebar == (summary.Stale, summary.MissingEnvVar));
    Check("sidebar badges count calendar days and replaced rows",
        VaultStats.SidebarCounts(sidebarEntries, now.AddDays(135)) == (2, 1)
        && VaultStats.SidebarCounts([testableEntry, recentEntry], now) == (0, 0));
    Check("EntryFilterInfo detects active filters and search",
        !EntryFilterInfo.IsFiltered("", EntryFilter.All)
        && !EntryFilterInfo.IsFiltered("   ", EntryFilter.All)
        && EntryFilterInfo.IsFiltered("deep", EntryFilter.All)
        && EntryFilterInfo.IsFiltered("", EntryFilter.Pinned)
        && EntryFilterInfo.IsFiltered("", EntryFilter.Testable));
    Check("EntryFilterInfo sidebar empty copy mentions active filter",
        EntryFilterInfo.SidebarEmptyHint(0, "", EntryFilter.All) == "保存的 Key 会列在这里"
        && EntryFilterInfo.SidebarEmptyHint(3, "xyz", EntryFilter.All) == "没有匹配的 Key"
        && EntryFilterInfo.SidebarEmptyHint(3, "", EntryFilter.Pinned).Contains("置顶")
        && EntryFilterInfo.SidebarEmptyHint(3, "", EntryFilter.Testable).Contains("可测")
        && EntryFilterInfo.SidebarEmptyHint(3, "xyz", EntryFilter.Pinned).Contains("置顶"));
    Check("EntryFilterInfo detail empty copy explains active filter or search",
        EntryFilterInfo.DetailEmptyDescription(0, 0, "", EntryFilter.All).Contains("Ctrl+Shift+V")
        && EntryFilterInfo.DetailEmptyDescription(3, 2, "", EntryFilter.All) == "在左边选一个，或者换个搜索词。"
        && EntryFilterInfo.DetailEmptyDescription(3, 0, "xyz", EntryFilter.All).Contains("重置筛选")
        && EntryFilterInfo.DetailEmptyDescription(3, 0, "", EntryFilter.Pinned).Contains("置顶")
        && EntryFilterInfo.DetailEmptyDescription(3, 0, "", EntryFilter.Testable).Contains("可测")
        && EntryFilterInfo.DetailEmptyDescription(3, 0, "xyz", EntryFilter.Testable).Contains("可测"));
    Check("FormatRelativeAge today", ApiEntry.FormatRelativeAge(now, now) == "今天");
    Check("FormatRelativeAge days", ApiEntry.FormatRelativeAge(now.AddDays(-5), now) == "5 天前");
    Check("FormatRelativeAge months", ApiEntry.FormatRelativeAge(now.AddDays(-45), now) == "1 个月前");
    Check("FormatRelativeAge rotation hint", ApiEntry.FormatRelativeAge(now.AddDays(-200), now) == "200 天前 · 建议检查轮换");
    var morning = new DateTime(2026, 12, 23, 8, 0, 0);
    Check("ages count calendar days, not 24-hour periods",
        ApiEntry.FormatRelativeAge(morning.AddHours(-9), morning) == "昨天"
        && ApiEntry.FormatRelativeAge(morning.AddHours(-7), morning) == "今天"
        && new ApiEntry { SecretRotatedAt = morning.Date.AddDays(-180).AddHours(23) }.IsStale(morning)
        && !new ApiEntry { SecretRotatedAt = morning.Date.AddDays(-179) }.IsStale(morning.AddHours(15)));
    var beforeMidnight = new DateTime(2026, 12, 23, 23, 59, 59);
    var afterMidnight = new DateTime(2026, 12, 24, 0, 0, 0);
    var rolloverEntry = new ApiEntry { Name = "Rollover", Provider = "OpenAI", Key = "sk-proj-rollover-1234", EnvVar = "OPENAI_API_KEY", SecretRotatedAt = beforeMidnight.Date.AddDays(-179).AddHours(12) };
    Check("180-day midnight rollover flips stale status, filter, sidebar counts and stats",
        rolloverEntry.SecretAgeDays(beforeMidnight) == 179
        && !rolloverEntry.IsStale(beforeMidnight)
        && !rolloverEntry.Matches("", EntryFilter.Stale, beforeMidnight)
        && VaultStats.SidebarCounts([rolloverEntry], beforeMidnight) == (0, 0)
        && VaultStats.Compute([rolloverEntry], beforeMidnight).Stale == 0
        && rolloverEntry.SecretAgeDays(afterMidnight) == 180
        && rolloverEntry.IsStale(afterMidnight)
        && rolloverEntry.Matches("", EntryFilter.Stale, afterMidnight)
        && VaultStats.SidebarCounts([rolloverEntry], afterMidnight) == (1, 0)
        && VaultStats.Compute([rolloverEntry], afterMidnight).Stale == 1);
    var utcStamp = new DateTime(2026, 12, 23, 1, 0, 0, DateTimeKind.Utc);
    Check("UTC timestamps from a Mac are shown in local time", ApiEntry.FormatTime(utcStamp) == utcStamp.ToLocalTime().ToString("yyyy-MM-dd HH:mm"));
    Check("copies are numbered instead of stacking suffixes",
        testableEntry.CreateDuplicateDraft(["DeepSeek 主账号", "deepseek 主账号 副本"]).Name == "DeepSeek 主账号 副本 2"
        && new ApiEntry { Name = "Demo 副本 2" }.CreateDuplicateDraft(["Demo", "Demo 副本", "Demo 副本 2"]).Name == "Demo 副本 3"
        && new ApiEntry { Name = "副本" }.CreateDuplicateDraft(["副本"]).Name == "副本 副本");
    var dup = testableEntry.CreateDuplicateDraft();
    Check("CreateDuplicateDraft keeps metadata and clears key",
        dup.Id != testableEntry.Id && !dup.Pinned && dup.Key.Length == 0 && dup.Name == "DeepSeek 主账号 副本"
        && dup.Provider == testableEntry.Provider && dup.EnvVar == testableEntry.EnvVar);
    var stats = VaultStats.Compute([testableEntry, customEntry, recentEntry], now);
    Check("VaultStats counts entries, pinned, testable, missing env and stale",
        stats.Total == 3 && stats.Pinned == 1 && stats.Testable == 1 && stats.MissingEnvVar == 1 && stats.Stale == 1
        && stats.SummaryText.Contains("超 180 天未轮换 1"));

    // Hygiene filters, secretRotatedAt fallback, and selective timestamp updates on edit
    Check("EntryFilter.Stale matches stale entries only",
        !testableEntry.Matches("", EntryFilter.Stale, now)
        && customEntry.Matches("", EntryFilter.Stale, now)
        && !recentEntry.Matches("", EntryFilter.Stale, now));
    Check("EntryFilter.MissingEnvVar matches entries without env var only",
        !testableEntry.Matches("", EntryFilter.MissingEnvVar, now)
        && customEntry.Matches("", EntryFilter.MissingEnvVar, now)
        && !recentEntry.Matches("", EntryFilter.MissingEnvVar, now));

    // Legacy JSON without secretRotatedAt falls back to updated, or created when updated is absent
    var legacyWithUpdated = JsonSerializer.Deserialize<ApiEntry>(
        """{"id":"leg1","name":"旧条目","key":"sk-legacy-0123456789","created":"2025-01-01T00:00:00Z","updated":"2026-01-01T00:00:00Z"}""",
        Vault.Json)!;
    Check("legacy entry without secretRotatedAt omits field and falls back to updated",
        legacyWithUpdated.SecretRotatedAt is null
        && legacyWithUpdated.EffectiveSecretRotatedAt == legacyWithUpdated.Updated
        && legacyWithUpdated.IsStale(now)
        && !JsonSerializer.Serialize(legacyWithUpdated, Vault.Json).Contains("secretRotatedAt"));

    var legacyCreatedOnly = JsonSerializer.Deserialize<ApiEntry>(
        """{"id":"leg2","name":"仅创建日期","key":"sk-legacy2-0123456789","created":"2025-06-01T00:00:00Z"}""",
        Vault.Json)!;
    Check("legacy entry without updated falls back to created",
        legacyCreatedOnly.SecretRotatedAt is null
        && legacyCreatedOnly.EffectiveSecretRotatedAt == legacyCreatedOnly.Created
        && legacyCreatedOnly.IsStale(now));

    // New entry sets secretRotatedAt
    var createdNew = ApiEntry.ApplyEdit(null, new ApiEntry { Name = "新密钥", Provider = "OpenAI", Key = "sk-proj-new-0123456789" }, now);
    Check("ApplyEdit on new entry sets SecretRotatedAt and serializes camelCase",
        createdNew.SecretRotatedAt == now
        && JsonSerializer.Serialize(createdNew, Vault.Json).Contains("\"secretRotatedAt\""));

    // Metadata-only edit on a 200-day-old legacy entry updates Updated but preserves stale status
    var metaDraft = customEntry.Clone();
    metaDraft.Notes = "仅修改备注";
    metaDraft.Name = "改名后的内部网关";
    var afterMetaEdit = ApiEntry.ApplyEdit(customEntry, metaDraft, now);
    Check("metadata-only edit updates Updated but preserves SecretRotatedAt and stale status",
        afterMetaEdit.Updated == now
        && afterMetaEdit.SecretRotatedAt == customEntry.Updated
        && afterMetaEdit.IsStale(now)
        && afterMetaEdit.Matches("", EntryFilter.Stale, now)
        && ApiEntry.FormatRelativeAge(afterMetaEdit, now) == "200 天前 · 建议检查轮换");

    // Whitespace-only Key change does not reset SecretRotatedAt
    var wsDraft = afterMetaEdit.Clone();
    wsDraft.Key = "  " + afterMetaEdit.Key + "  ";
    var afterWsEdit = ApiEntry.ApplyEdit(afterMetaEdit, wsDraft, now.AddDays(1));
    Check("whitespace-only Key edit preserves SecretRotatedAt",
        afterWsEdit.SecretRotatedAt == afterMetaEdit.SecretRotatedAt
        && afterWsEdit.IsStale(now.AddDays(1)));

    // Replacing Key updates SecretRotatedAt and clears stale status
    var rotatedDraft = afterMetaEdit.Clone();
    rotatedDraft.Key = "sk-rotated-9876543210fedcba";
    var afterRotation = ApiEntry.ApplyEdit(afterMetaEdit, rotatedDraft, now);
    Check("replacing Key updates SecretRotatedAt and clears stale status",
        afterRotation.SecretRotatedAt == now
        && !afterRotation.IsStale(now)
        && !afterRotation.Matches("", EntryFilter.Stale, now)
        && ApiEntry.FormatRelativeAge(afterRotation, now) == "今天");
    Check("VaultStats reflects effective SecretRotatedAt after metadata edit and rotation",
        VaultStats.Compute([afterMetaEdit, afterRotation], now).Stale == 1);
    var exportSource = Path.Combine(tmp, "export-src", "vault.json");
    var exportDest = Path.Combine(tmp, "export-dst", "keybox-backup.json");
    var exportVault = Vault.Create(exportSource, "export-pass-123", iterations: 100_000);
    exportVault.Data.Entries.Add(testableEntry);
    exportVault.Save();
    exportVault.Close();
    Vault.ExportEncryptedBackup(exportSource, exportDest);
    Check("ExportEncryptedBackup writes identical encrypted bytes",
        File.ReadAllBytes(exportSource).SequenceEqual(File.ReadAllBytes(exportDest)));
    Throws<InvalidDataException>("ExportEncryptedBackup refuses overwriting live vault",
        () => Vault.ExportEncryptedBackup(exportSource, exportSource));
    Throws<InvalidDataException>("ExportEncryptedBackup refuses overwriting .bak",
        () => Vault.ExportEncryptedBackup(exportSource, Vault.BackupPath(exportSource)));
    var badSrc = Path.Combine(tmp, "bad-export.json");
    File.WriteAllText(badSrc, "not-json");
    var badOut = Path.Combine(tmp, "never.json");
    Throws<InvalidDataException>("ExportEncryptedBackup refuses corrupt source",
        () => Vault.ExportEncryptedBackup(badSrc, badOut));
    Check("ExportEncryptedBackup does not create destination on corrupt source", !File.Exists(badOut));

    // Single-pass header validation rejects invalid format/iterations/empty/oversized without writing destination
    var validNode = JsonNode.Parse(File.ReadAllText(exportSource))!;
    validNode["format"] = "other-format";
    var badFormatSrc = Path.Combine(tmp, "bad-format.json");
    var badFormatOut = Path.Combine(tmp, "bad-format-out.json");
    File.WriteAllText(badFormatSrc, validNode.ToJsonString());
    Throws<InvalidDataException>("ExportEncryptedBackup refuses unknown format header",
        () => Vault.ExportEncryptedBackup(badFormatSrc, badFormatOut));
    Check("ExportEncryptedBackup does not create destination on invalid format", !File.Exists(badFormatOut));

    var badIterNode = JsonNode.Parse(File.ReadAllText(exportSource))!;
    badIterNode["kdf"]!["iterations"] = 1_000;
    var badIterSrc = Path.Combine(tmp, "bad-iter.json");
    var badIterOut = Path.Combine(tmp, "bad-iter-out.json");
    File.WriteAllText(badIterSrc, badIterNode.ToJsonString());
    Throws<InvalidDataException>("ExportEncryptedBackup refuses invalid iterations",
        () => Vault.ExportEncryptedBackup(badIterSrc, badIterOut));
    Check("ExportEncryptedBackup does not create destination on invalid iterations", !File.Exists(badIterOut));

    var emptyExportSrc = Path.Combine(tmp, "empty-export.json");
    var emptyExportOut = Path.Combine(tmp, "empty-export-out.json");
    File.WriteAllBytes(emptyExportSrc, []);
    Throws<InvalidDataException>("ExportEncryptedBackup refuses empty source",
        () => Vault.ExportEncryptedBackup(emptyExportSrc, emptyExportOut));
    Check("ExportEncryptedBackup does not create destination on empty source", !File.Exists(emptyExportOut));

    var hugeExportSrc = Path.Combine(tmp, "huge-export.json");
    var hugeExportOut = Path.Combine(tmp, "huge-export-out.json");
    File.WriteAllBytes(hugeExportSrc, new byte[16 * 1024 * 1024 + 1]);
    Throws<InvalidDataException>("ExportEncryptedBackup refuses >16 MiB source",
        () => Vault.ExportEncryptedBackup(hugeExportSrc, hugeExportOut));
    Check("ExportEncryptedBackup does not create destination on >16 MiB source", !File.Exists(hugeExportOut));

    // Single-pass validation with UTF-8 BOM preserves exact source bytes
    var bomSrc = Path.Combine(tmp, "bom-export.json");
    var bomOut = Path.Combine(tmp, "bom-export-out.json");
    byte[] bomBytes = [.. Encoding.UTF8.Preamble, .. File.ReadAllBytes(exportSource)];
    File.WriteAllBytes(bomSrc, bomBytes);
    Vault.ExportEncryptedBackup(bomSrc, bomOut);
    Check("ExportEncryptedBackup preserves UTF-8 BOM bytes", File.ReadAllBytes(bomOut).SequenceEqual(bomBytes));

    // Offloaded background export preserves byte-for-byte output and reopens cleanly
    var asyncExportDest = Path.Combine(tmp, "export-async", "keybox-backup.json");
    Task.Run(() => Vault.ExportEncryptedBackup(exportSource, asyncExportDest)).GetAwaiter().GetResult();
    Check("ExportEncryptedBackup via Task.Run writes identical encrypted bytes",
        File.ReadAllBytes(exportSource).SequenceEqual(File.ReadAllBytes(asyncExportDest)));
    var reopenedBackup = Vault.Open(asyncExportDest, "export-pass-123");
    Check("Exported backup reopens with original password",
        reopenedBackup.Data.Entries.Count == 1 && reopenedBackup.Data.Entries[0].Key == testableEntry.Key);
    reopenedBackup.Close();

    Console.WriteLine("Cross-platform vault files (tests/fixtures)");
    var win = Fixtures.Check("windows-vault.json", "windows-expect.json");
    Check("Windows fixture still opens: " + string.Join("; ", win ?? ["missing"]), win is { Count: 0 });
    var mac = Fixtures.Check("mac-vault.json", "mac-expect.json");
    if (mac is null) Console.WriteLine("  --   mac-vault.json not there yet (comes from the Mac CI run)");
    else Check("vault written by the Mac app opens here: " + string.Join("; ", mac), mac.Count == 0);
}
finally
{
    Directory.Delete(tmp, recursive: true);
}

Console.WriteLine();
Console.WriteLine(failures.Count == 0 ? $"全部通过：{passed} 项" : $"{failures.Count} 项失败：\n  " + string.Join("\n  ", failures));
return failures.Count == 0 ? 0 : 1;

/// <summary>Answers like an OpenAI-compatible API: "good-key" is accepted, anything else gets 401.</summary>
sealed class MockServer : IDisposable
{
    readonly HttpListener listener = new();
    TaskCompletionSource balanceStarted = new(TaskCreationOptions.RunContinuationsAsynchronously);
    TaskCompletionSource balanceAborted = new(TaskCreationOptions.RunContinuationsAsynchronously);
    public string Url { get; }
    public System.Collections.Specialized.NameValueCollection? LastHeaders { get; private set; }
    public bool Followed { get; private set; }

    public MockServer()
    {
        var port = Random.Shared.Next(20000, 60000);
        Url = $"http://localhost:{port}/";
        listener.Prefixes.Add(Url);
        listener.Start();
        _ = Task.Run(Loop);
    }

    public void ResetBalanceTracking()
    {
        balanceStarted = new(TaskCreationOptions.RunContinuationsAsynchronously);
        balanceAborted = new(TaskCreationOptions.RunContinuationsAsynchronously);
    }

    public async Task<bool> WaitBalanceStartedAsync(int timeoutMs)
    {
        var completed = await Task.WhenAny(balanceStarted.Task, Task.Delay(timeoutMs));
        return completed == balanceStarted.Task;
    }

    public async Task<bool> WaitBalanceAbortedAsync(int timeoutMs)
    {
        var completed = await Task.WhenAny(balanceAborted.Task, Task.Delay(timeoutMs));
        return completed == balanceAborted.Task;
    }

    async Task Loop()
    {
        while (listener.IsListening)
        {
            HttpListenerContext ctx;
            try { ctx = await listener.GetContextAsync(); } catch { return; }
            _ = Task.Run(() => Handle(ctx));
        }
    }

    async Task Handle(HttpListenerContext ctx)
    {
        LastHeaders = ctx.Request.Headers;
        var auth = ctx.Request.Headers["Authorization"] ?? "";
        var good = auth == "Bearer good-key" || ctx.Request.Headers["x-api-key"] == "good-key";
        var path = ctx.Request.Url!.AbsolutePath;
        if (path == "/followed") Followed = true;

        if (path.StartsWith("/slow/"))
            await Task.Delay(300);

        if (path.StartsWith("/cancel-balance/"))
        {
            if (path.EndsWith("/user/balance"))
            {
                var started = balanceStarted;
                var aborted = balanceAborted;
                started.TrySetResult();
                ctx.Response.StatusCode = 200;
                ctx.Response.ContentType = "application/json";
                ctx.Response.SendChunked = true;
                try
                {
                    var space = new byte[] { (byte)' ' };
                    for (int i = 0; i < 200; i++)
                    {
                        await ctx.Response.OutputStream.WriteAsync(space);
                        await ctx.Response.OutputStream.FlushAsync();
                        await Task.Delay(25);
                    }
                    var tail = """{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"110.00"}]}"""u8.ToArray();
                    await ctx.Response.OutputStream.WriteAsync(tail);
                    ctx.Response.Close();
                }
                catch (Exception ex) when (ex is HttpListenerException or IOException or ObjectDisposedException)
                {
                    aborted.TrySetResult();
                }
                return;
            }
            await WaitBalanceStartedAsync(1000);
            if (path.StartsWith("/cancel-balance/caller/"))
            {
                await Task.Delay(5000);
            }
        }

        string body;
        if (!good) { ctx.Response.StatusCode = 401; body = """{"error":{"message":"invalid key: bad-key"}}"""; }
        else if (path.StartsWith("/redirect/")) { ctx.Response.Redirect(Url + "followed"); body = ""; }
        else if (path.StartsWith("/limited/")) { ctx.Response.StatusCode = 429; body = "good-key"; }
        else if (path.StartsWith("/malformed/") || path.StartsWith("/cancel-balance/malformed/")) body = """{"error":"good-key"}""";
        else if (path.StartsWith("/large/")) body = new string(' ', 2 * 1024 * 1024) + """{"data":[]}""";
        else if (path.StartsWith("/balance-fail/") && path.EndsWith("/user/balance")) { ctx.Response.StatusCode = 500; body = """{"error":"balance unavailable"}"""; }
        else if (path.EndsWith("/user/balance")) body = """{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"110.00"}]}""";
        else body = """{"object":"list","data":[{"id":"a"},{"id":"b"},{"id":"c"}]}""";
        var bytes = Encoding.UTF8.GetBytes(body);
        ctx.Response.ContentType = "application/json";
        ctx.Response.Headers.Add("Set-Cookie", "mock=1; Path=/");
        ctx.Response.ContentLength64 = bytes.Length;
        try { await ctx.Response.OutputStream.WriteAsync(bytes); ctx.Response.Close(); }
        catch (Exception ex) when (ex is HttpListenerException or IOException or ObjectDisposedException) { } // client stopped early
    }

    public void Dispose() => listener.Close();
}
