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
    }
}
