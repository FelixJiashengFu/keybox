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
        var primaryMissingErr = Vault.DescribeOpenError(new FileNotFoundException("missing"));
        var backupMissingErr = Vault.DescribeOpenError(new FileNotFoundException("missing"), isBackupFile: true);
        var backupDirMissingErr = Vault.DescribeOpenError(new DirectoryNotFoundException("missing"), isBackupFile: true);
        var backupPermErr = Vault.DescribeOpenError(new UnauthorizedAccessException("denied"), isBackupFile: true);
        check("primary missing error names vault.json while backup missing error names selected backup file",
            primaryMissingErr.Contains("vault.json")
            && !backupMissingErr.Contains("vault.json", StringComparison.OrdinalIgnoreCase)
            && backupMissingErr.Contains("备份文件")
            && backupMissingErr == backupDirMissingErr
            && backupPermErr.Contains("备份文件"));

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

        // 6. File-based encrypted backup restore (fresh install + corrupt recovery).
        var backupSrcDir = Path.Combine(dir, "backup-src");
        var backupSrcVaultPath = Path.Combine(backupSrcDir, "vault.json");
        var exportedBackupPath = Path.Combine(dir, "exported", "keybox-backup-20261223.json");
        var srcVault = Vault.Create(backupSrcVaultPath, password, 100_000);
        var entryA = new ApiEntry { Name = "Primary Key", Provider = "OpenAI", Key = "sk-proj-primary-0123456789" };
        var entryB = new ApiEntry { Name = "Secondary Key", Provider = "DeepSeek", Key = "sk-ds-secondary-0123456789" };
        await srcVault.SaveAsync([entryA, entryB]);
        await srcVault.ExportEncryptedBackupAsync(exportedBackupPath);
        check("ExportEncryptedBackupAsync writes identical encrypted bytes",
            File.ReadAllBytes(backupSrcVaultPath).SequenceEqual(File.ReadAllBytes(exportedBackupPath)));
        check("ExportEncryptedBackupAsync refuses live vault and .bak",
            await ThrowsAsync<InvalidDataException>(() => srcVault.ExportEncryptedBackupAsync(backupSrcVaultPath))
            && await ThrowsAsync<InvalidDataException>(() => srcVault.ExportEncryptedBackupAsync(Vault.BackupPath(backupSrcVaultPath))));
        var destErr = Vault.DescribeExportError(new InvalidDataException("不能覆盖正在使用的密钥库或自动备份文件"));
        var exportPermErr = Vault.DescribeExportError(new UnauthorizedAccessException("denied"));
        var exportLockedErr = Vault.DescribeExportError(new InvalidOperationException("locked"));
        check("DescribeExportError maps destination, permission, and locked errors to Chinese",
            destErr.Contains("不能覆盖") && !destErr.Contains("有问题")
            && exportPermErr.Contains("权限")
            && exportLockedErr.Contains("锁定"));
        await srcVault.CloseAsync();
        check("ExportEncryptedBackupAsync after CloseAsync throws InvalidOperationException",
            await ThrowsAsync<InvalidOperationException>(() => srcVault.ExportEncryptedBackupAsync(Path.Combine(dir, "after-close.json"))));

        // Fresh install restore from exported backup file.
        var freshTarget = Path.Combine(dir, "fresh-install", "vault.json");
        check("RestoreFromFile rejects wrong password without creating target vault",
            Throws<WrongPasswordException>(() => Vault.RestoreFromFile(exportedBackupPath, freshTarget, "wrong-password"))
            && !File.Exists(freshTarget));
        var freshRestored = Vault.RestoreFromFile(exportedBackupPath, freshTarget, password);
        check("RestoreFromFile installs verified backup on fresh install and keeps source file",
            freshRestored.IsOpen
            && freshRestored.FilePath == freshTarget
            && freshRestored.Data.Entries.Count == 2
            && File.Exists(freshTarget)
            && File.Exists(exportedBackupPath));
        await freshRestored.CloseAsync();

        // Corrupt-vault recovery from exported backup file when vault.json.bak is absent.
        var damagedTarget = Path.Combine(dir, "damaged-recovery", "vault.json");
        Directory.CreateDirectory(Path.GetDirectoryName(damagedTarget)!);
        const string corruptData = "{corrupted-primary";
        File.WriteAllText(damagedTarget, corruptData);
        var restoreStamp = new DateTime(2026, 12, 23, 10, 15, 30);
        var expectedCorruptArchive = damagedTarget + ".corrupt.20261223-101530";
        check("RestoreFromFile on damaged vault rejects wrong password without touching disk",
            Throws<WrongPasswordException>(() => Vault.RestoreFromFile(exportedBackupPath, damagedTarget, "wrong-password", restoreStamp))
            && File.ReadAllText(damagedTarget) == corruptData
            && !File.Exists(expectedCorruptArchive));
        var recoveredFromFile = Vault.RestoreFromFile(exportedBackupPath, damagedTarget, password, restoreStamp);
        check("RestoreFromFile archives damaged vault and unlocks restored backup",
            recoveredFromFile.IsOpen
            && recoveredFromFile.Data.Entries.Count == 2
            && File.Exists(expectedCorruptArchive)
            && File.ReadAllText(expectedCorruptArchive) == corruptData
            && File.ReadAllBytes(damagedTarget).SequenceEqual(File.ReadAllBytes(exportedBackupPath)));
        await recoveredFromFile.CloseAsync();

        // 7. MergeEntries deduplication and ReplaceFromFileAsync (.bak rotation + KeyChanged).
        var livePath = Path.Combine(dir, "live-settings", "vault.json");
        var liveVault = Vault.Create(livePath, nextPassword, 100_000);
        var localOnly = new ApiEntry { Name = "Local Only", Provider = "Anthropic", Key = "sk-ant-local-0123456789" };
        var sameKeyDifferentId = new ApiEntry { Name = "Dup Key", Provider = "OpenAI", Key = entryA.Key };
        await liveVault.SaveAsync([localOnly, sameKeyDifferentId]);
        var mergeResult = Vault.MergeEntries(liveVault.Data.Entries, [entryA, entryB]);
        check("MergeEntries skips duplicate key and adds missing entry",
            mergeResult.AddedCount == 1 && mergeResult.SkippedCount == 1 && mergeResult.Merged.Count == 3
            && mergeResult.Merged.Any(e => e.Key == entryB.Key));
        await liveVault.SaveAsync(mergeResult.Merged, rotateBackup: true);

        var preReplaceMain = File.ReadAllBytes(livePath);
        check("ReplaceFromFileAsync rejects wrong password without touching live vault",
            await ThrowsAsync<WrongPasswordException>(() => liveVault.ReplaceFromFileAsync(exportedBackupPath, "wrong-password"))
            && File.ReadAllBytes(livePath).SequenceEqual(preReplaceMain)
            && liveVault.Data.Entries.Count == 3);

        var replaceResult = await liveVault.ReplaceFromFileAsync(exportedBackupPath, password);
        check("ReplaceFromFileAsync rotates .bak, swaps memory state, and reports KeyChanged",
            replaceResult.EntryCount == 2
            && replaceResult.KeyChanged
            && liveVault.Data.Entries.Count == 2
            && liveVault.CheckPassword(password)
            && !liveVault.CheckPassword(nextPassword)
            && File.ReadAllBytes(Vault.BackupPath(livePath)).SequenceEqual(preReplaceMain)
            && File.ReadAllBytes(livePath).SequenceEqual(File.ReadAllBytes(exportedBackupPath)));

        var sameKeyReplace = await liveVault.ReplaceFromFileAsync(exportedBackupPath, password);
        check("ReplaceFromFileAsync reports KeyChanged=false when master key and salt match",
            !sameKeyReplace.KeyChanged && sameKeyReplace.EntryCount == 2);
        await liveVault.CloseAsync();
    }
}
