using System.IO;
using System.Text;
using System.Text.Json.Nodes;
using KeyBox.Core;

static class VaultGuardChecks
{
    static bool Throws<T>(Action action) where T : Exception
    {
        try { action(); return false; }
        catch (T) { return true; }
    }

    public static void Run(Action<string, bool> check, string tmp)
    {
        var paths = new DataPaths(Path.Combine(tmp, "vault-guards"));
        const string password = "old test password", next = "new test password";
        var path = paths.Vault;
        check("create refuses excessive work factor", Throws<InvalidDataException>(() => Vault.Create(path, password, 5_000_001)));
        var vault = Vault.Create(path, password, 100_000);
        vault.Data.Entries.Add(new ApiEntry { Name = "test", Key = "demo-entry" });
        var sentinel = path + ".tmp";
        File.WriteAllText(sentinel, "unrelated");
        vault.Save();
        check("save ignores a pre-existing predictable temp path", File.ReadAllText(sentinel) == "unrelated");
        var raw = File.ReadAllText(path);
        var tampered = Path.Combine(paths.Dir, "malformed.json");

        bool Reject(Action<JsonNode> edit)
        {
            var node = JsonNode.Parse(raw)!;
            edit(node);
            File.WriteAllText(tampered, node.ToJsonString());
            return Throws<InvalidDataException>(() => Vault.Open(tampered, password));
        }

        check("KDF cap enforced before opening", Reject(n => n["kdf"]!["iterations"] = 5_000_001));
        check("null and missing header fields rejected", Reject(n => n["kdf"] = null)
            && Reject(n => n["kdf"]!["salt"] = null) && Reject(n => n["nonce"] = null)
            && Reject(n => n["data"] = null) && Reject(n => n.AsObject().Remove("format")));
        check("malformed base64, salt, nonce and tag rejected", Reject(n => n["data"] = "!invalid!")
            && Reject(n => n["kdf"]!["salt"] = "AAAA") && Reject(n => n["nonce"] = "AAAA")
            && Reject(n => n["data"] = "AA=="));
        check("device keys must be 256 bits", Throws<InvalidDataException>(() => Vault.OpenWithKey(path, new byte[16])));
        using (var file = File.Create(tampered)) file.SetLength(16 * 1024 * 1024 + 1);
        check("oversized input rejected", Throws<InvalidDataException>(() => Vault.Open(tampered, password)));
        vault.Data.Entries[0].Notes = new string('A', 12 * 1024 * 1024);
        check("oversized save preserves existing file", Throws<InvalidDataException>(vault.Save) && File.ReadAllText(path) == raw);
        vault.Data.Entries[0].Notes = "";

        // On Windows a sharing violation makes the final rename fail after a successful backup.
        var before = Directory.GetFiles(paths.Dir).ToHashSet();
        bool failed = false;
        using (File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            using var pending = Vault.PrepareKey(next);
            try { vault.Rekey(pending); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { failed = true; }
        }
        check("failed password change is reported", failed);
        check("failed password change retains the old file and in-memory key",
            vault.CheckPassword(password) && File.ReadAllText(path) == raw);
        check("failed writes leave no temporary file", before.SetEquals(Directory.GetFiles(paths.Dir)));
        vault.Save();
        using (var pending = Vault.PrepareKey(next)) vault.Rekey(pending);
        check("old password does not unlock the automatic backup", Throws<WrongPasswordException>(() => Vault.Open(path + ".bak", password)));
        var backup = Vault.Open(path + ".bak", next);
        check("new password recovers the current snapshot from backup", backup.Data.Entries.Single().Key == "demo-entry");
        backup.Close();

        File.WriteAllText(paths.DeviceKey, """{"salt":null,"key":null}""");
        check("corrupt device file falls back to password", DeviceUnlock.TryOpen(paths) is null);
        using (var file = File.Create(paths.DeviceKey)) file.SetLength(65_537);
        check("oversized device file falls back to password", DeviceUnlock.TryOpen(paths) is null);
        vault.Close();
        check("locked vault cannot export a device key", Throws<InvalidOperationException>(() => DeviceUnlock.Enable(paths, vault)));

        File.WriteAllText(paths.Settings, """{"autoLockMinutes":-1,"clipboardSeconds":2147483647}""");
        check("unsafe timeout values restore defaults", AppSettings.Load(paths.Settings) is { AutoLockMinutes: 5, ClipboardSeconds: 30 });
        File.WriteAllText(paths.Settings, """{"autoLockMinutes":0,"clipboardSeconds":3}""", Encoding.UTF8);
        check("intentional zero and short custom timeout preserved", AppSettings.Load(paths.Settings) is { AutoLockMinutes: 0, ClipboardSeconds: 3 });
        File.WriteAllText(paths.Settings, """{"autoLockMinutes":5,"autoLockMinutes":0}""");
        check("ambiguous duplicate settings rejected", AppSettings.Load(paths.Settings).AutoLockMinutes == 5);

        // Structural-only backup rotation and lock-screen recovery.
        var recPaths = new DataPaths(Path.Combine(tmp, "vault-recovery"));
        var recVault = Vault.Create(recPaths.Vault, password, 100_000);
        recVault.Data.Entries.Add(new ApiEntry { Name = "Keep Me", Key = "sk-keep-0123456789abcdef" });
        recVault.Data.Entries.Add(new ApiEntry { Name = "Delete Me", Key = "sk-del-0123456789abcdef" });
        recVault.Save(); // writes vault.json (2 entries) and rotates empty vault to .bak
        recVault.Data.Entries.RemoveAt(1);
        recVault.Save(); // structural delete: .bak now has the 2-entry pre-deletion snapshot
        var preDeleteBackup = File.ReadAllBytes(Vault.BackupPath(recPaths.Vault));
        recVault.Data.Entries[0].LastCopied = DateTime.Now;
        recVault.Save(rotateBackup: false); // copying a key must not overwrite .bak
        check("copy-only save updates vault.json without overwriting vault.json.bak",
            File.ReadAllBytes(Vault.BackupPath(recPaths.Vault)).SequenceEqual(preDeleteBackup));
        var backupSnapshot = Vault.Open(Vault.BackupPath(recPaths.Vault), password);
        check("pre-deletion snapshot remains intact in vault.json.bak", backupSnapshot.Data.Entries.Count == 2);
        backupSnapshot.Close();
        recVault.Close();

        // Corrupt vault.json and verify plain-language classification + guided recovery.
        const string damagedPayload = "{truncated-json";
        File.WriteAllText(recPaths.Vault, damagedPayload);
        check("HasValidBackup detects valid vault.json.bak", Vault.HasValidBackup(recPaths.Vault));
        var openErr = "";
        try { Vault.Open(recPaths.Vault, password); }
        catch (Exception ex) { openErr = Vault.DescribeOpenError(ex); }
        var sizeErr = Vault.DescribeOpenError(new InvalidDataException("文件为空或超过大小限制"));
        var permErr = Vault.DescribeOpenError(new UnauthorizedAccessException("denied"));
        var fmtErr = Vault.DescribeOpenError(new InvalidDataException("不认识的密钥库格式"));
        check("plain-language open errors never expose salt or base64",
            new[] { openErr, sizeErr, permErr, fmtErr }.All(m =>
                m.Length > 0
                && !m.Contains("salt", StringComparison.OrdinalIgnoreCase)
                && !m.Contains("base64", StringComparison.OrdinalIgnoreCase)));
        check("size, permission, and format errors map to distinct guidance",
            sizeErr.Contains("16 MiB") && permErr.Contains("权限") && fmtErr.Contains("格式"));

        var stamp = new DateTime(2026, 12, 19, 16, 30, 45);
        check("RestoreFromBackup rejects wrong password without touching files",
            Throws<WrongPasswordException>(() => Vault.RestoreFromBackup(recPaths.Vault, "wrong-password", stamp))
            && File.ReadAllText(recPaths.Vault) == damagedPayload
            && File.ReadAllBytes(Vault.BackupPath(recPaths.Vault)).SequenceEqual(preDeleteBackup)
            && !File.Exists(recPaths.Vault + ".corrupt.20261219-163045"));

        var restored = Vault.RestoreFromBackup(recPaths.Vault, password, stamp);
        var archivedPath = recPaths.Vault + ".corrupt.20261219-163045";
        check("RestoreFromBackup archives damaged file, promotes backup, and unlocks",
            restored.IsOpen
            && restored.FilePath == recPaths.Vault
            && restored.Data.Entries.Count == 2
            && File.Exists(archivedPath)
            && File.ReadAllText(archivedPath) == damagedPayload
            && !File.Exists(Vault.BackupPath(recPaths.Vault)));
        restored.Save();
        check("restored vault saves back to primary vault.json",
            Vault.Open(recPaths.Vault, password).Data.Entries.Count == 2 && Vault.HasValidBackup(recPaths.Vault));
        restored.Close();

        File.WriteAllText(Vault.BackupPath(recPaths.Vault), "not-json");
        check("HasValidBackup rejects corrupt vault.json.bak", !Vault.HasValidBackup(recPaths.Vault));
    }

    static async Task<bool> ThrowsAsync<T>(Func<Task> action) where T : Exception
    {
        try { await action(); return false; }
        catch (T) { return true; }
    }

    public static async Task RunAsync(Action<string, bool> check, string tmp)
    {
        var dir = Path.Combine(tmp, "vault-async-writer");
        Directory.CreateDirectory(dir);
        const string password = "async writer password", nextPassword = "async rekeyed password";

        // 1. Concurrent SaveAsync calls are serialized and isolate caller mutations via snapshots.
        var concurrentPath = Path.Combine(dir, "concurrent.json");
        var v = Vault.Create(concurrentPath, password, 100_000);
        var shared = new ApiEntry { Name = "entry-0", Key = "sk-concurrent-000000" };
        var tasks = new List<Task>();
        for (int i = 1; i <= 10; i++)
        {
            shared.Name = $"entry-{i}";
            shared.Notes = new string((char)('a' + (i % 26)), 32 * 1024);
            var list = new List<ApiEntry> { shared };
            tasks.Add(v.SaveAsync(list));
            // Mutate caller's object right after SaveAsync to ensure background serialization reads its snapshot.
            shared.Name = $"mutated-{i}";
        }
        await Task.WhenAll(tasks);
        var reopened = Vault.Open(concurrentPath, password);
        check("concurrent SaveAsync serializes writes and preserves last snapshot",
            reopened.Data.Entries.Count == 1 && reopened.Data.Entries[0].Name == "entry-10");
        reopened.Close();

        // 2. Oversized SaveAsync (>16 MiB) preserves vault.json, vault.json.bak, and in-memory Data.Entries.
        var beforeMain = File.ReadAllBytes(concurrentPath);
        var beforeBak = File.ReadAllBytes(concurrentPath + ".bak");
        var oversized = new List<ApiEntry> { new() { Name = "too-big", Key = "sk-big", Notes = new string('X', 12 * 1024 * 1024) } };
        check("oversized SaveAsync rejects >16 MiB and preserves files and memory",
            await ThrowsAsync<InvalidDataException>(() => v.SaveAsync(oversized))
            && File.ReadAllBytes(concurrentPath).SequenceEqual(beforeMain)
            && File.ReadAllBytes(concurrentPath + ".bak").SequenceEqual(beforeBak)
            && v.Data.Entries.Single().Name == "entry-10");

        // 3. Simulated I/O failure during SaveAsync preserves vault.json, vault.json.bak, and in-memory Data.Entries.
        // Making the directory obstacle at .bak (a subdirectory with the backup name) reliably fails File.Replace on all OSes.
        var ioDir = Path.Combine(dir, "io-fail");
        Directory.CreateDirectory(ioDir);
        var ioPath = Path.Combine(ioDir, "vault.json");
        var ioVault = Vault.Create(ioPath, password, 100_000);
        await ioVault.SaveAsync([new ApiEntry { Name = "stable", Key = "sk-stable-0000" }]);
        var ioBefore = File.ReadAllBytes(ioPath);
        var bakPath = ioPath + ".bak";
        File.Delete(bakPath);
        Directory.CreateDirectory(bakPath);
        bool ioFailed = false;
        try { await ioVault.SaveAsync([new ApiEntry { Name = "should-not-commit", Key = "sk-fail-0000" }]); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { ioFailed = true; }
        finally { Directory.Delete(bakPath); }
        check("simulated I/O failure in SaveAsync rolls back cleanly",
            ioFailed && File.ReadAllBytes(ioPath).SequenceEqual(ioBefore)
            && ioVault.Data.Entries.Single().Name == "stable");
        ioVault.Close();

        // 4. RekeyAsync queued behind an active SaveAsync waits for the write and encrypts the latest snapshot.
        var rekeyEntries = new List<ApiEntry> { new() { Name = "before-rekey", Key = "sk-rekey-0000", Notes = new string('R', 512 * 1024) } };
        using var pending = Vault.PrepareKey(nextPassword);
        var saveBeforeRekey = v.SaveAsync(rekeyEntries);
        var rekeyTask = v.RekeyAsync(pending);
        await Task.WhenAll(saveBeforeRekey, rekeyTask);
        var afterRekey = Vault.Open(concurrentPath, nextPassword);
        var afterRekeyBak = Vault.Open(concurrentPath + ".bak", nextPassword);
        check("RekeyAsync drains active SaveAsync and re-encrypts latest snapshot",
            afterRekey.Data.Entries.Single().Name == "before-rekey"
            && afterRekeyBak.Data.Entries.Single().Name == "before-rekey"
            && Throws<WrongPasswordException>(() => Vault.Open(concurrentPath, password)));
        afterRekey.Close();
        afterRekeyBak.Close();

        // 5. CloseAsync / Close during an active SaveAsync drains the active write before zeroing key memory.
        var finalEntries = new List<ApiEntry> { new() { Name = "before-close", Key = "sk-close-0000", Notes = new string('C', 512 * 1024) } };
        var saveBeforeClose = v.SaveAsync(finalEntries);
        var closeTask = v.CloseAsync();
        bool saveRejectedAfterClose = false;
        try { await saveBeforeClose; }
        catch (InvalidOperationException) { saveRejectedAfterClose = true; }
        await closeTask;
        var afterClose = Vault.Open(concurrentPath, nextPassword);
        check("CloseAsync during active SaveAsync drains cleanly without corruption",
            !v.IsOpen && v.Data.Entries.Count == 0
            && (saveRejectedAfterClose || afterClose.Data.Entries.Single().Name == "before-close"));
        afterClose.Close();
        check("SaveAsync after CloseAsync throws InvalidOperationException",
            await ThrowsAsync<InvalidOperationException>(() => v.SaveAsync([new ApiEntry { Name = "late", Key = "sk-late" }])));
    }
}
