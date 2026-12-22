using System.IO;
using System.Text;
using KeyBox.Core;

static class DraftProtectionChecks
{
    public static void Run(Action<string, bool> check, string tmp)
    {
        Console.WriteLine("Draft dirty state and encrypted stash");

        var baseline = new ApiEntry
        {
            Name = "DeepSeek 主账号",
            Provider = "DeepSeek",
            Key = "sk-original-0123456789abcdef",
            BaseUrl = "https://api.deepseek.com/v1",
            EnvVar = "DEEPSEEK_API_KEY",
            ConsoleUrl = "https://platform.deepseek.com",
            Notes = "本地开发用途",
        };
        var cleanCopy = baseline.Clone();
        check("unmodified clone is clean", cleanCopy.HasSameEditableFields(baseline));

        cleanCopy.Name = "  DeepSeek 主账号  ";
        cleanCopy.Key = " sk-original-0123456789abcdef\t";
        cleanCopy.Notes = "本地开发用途   \n";
        check("whitespace-only edits remain clean", cleanCopy.HasSameEditableFields(baseline));

        cleanCopy.Notes = "本地开发用途，新增配额说明";
        check("notes edit marks draft dirty", !cleanCopy.HasSameEditableFields(baseline));
        cleanCopy.Notes = "本地开发用途";
        check("reverting notes returns draft to clean", cleanCopy.HasSameEditableFields(baseline));

        cleanCopy.Key = "sk-rotated-fedcba9876543210";
        check("key edit marks draft dirty", !cleanCopy.HasSameEditableFields(baseline));

        var emptyNew = new ApiEntry();
        check("empty new draft is clean", emptyNew.HasSameEditableFields(new ApiEntry()));
        emptyNew.Key = "sk-new-draft-secret";
        check("typing key in new draft marks it dirty", !emptyNew.HasSameEditableFields(new ApiEntry()));

        var dir = Path.Combine(tmp, "draft-stash");
        Directory.CreateDirectory(dir);
        var vaultPathA = Path.Combine(dir, "vault-a.json");
        var vaultPathB = Path.Combine(dir, "vault-b.json");
        const string passwordA = "stash-password-alpha";
        const string passwordB = "stash-password-beta";

        var vaultA = Vault.Create(vaultPathA, passwordA, iterations: 100_000);
        vaultA.Data.Entries.Add(baseline);
        vaultA.Save();

        var stash = new DraftStash();
        var unsavedDraft = baseline.Clone();
        unsavedDraft.Key = "sk-unsaved-secret-99999999";
        unsavedDraft.Notes = "自动锁定前未保存的备注";
        stash.Stash(vaultA, baseline.Id, unsavedDraft, baseline);
        check("stash holds encrypted draft", stash.HasDraft);

        var cipherBytes = stash.CiphertextCopyForTests ?? [];
        var cipherAscii = Encoding.UTF8.GetString(cipherBytes);
        check("stashed ciphertext contains no plaintext secret",
            cipherBytes.Length > 0
            && !cipherAscii.Contains("sk-unsaved-secret-99999999", StringComparison.Ordinal)
            && !cipherAscii.Contains("自动锁定前未保存的备注", StringComparison.Ordinal));

        vaultA.Close();
        check("stash survives vault close while encrypted", stash.HasDraft);

        var reopenedA = Vault.Open(vaultPathA, passwordA);
        var restored = stash.TryRestore(reopenedA);
        check("reopening same vault restores exact draft and baseline",
            restored is not null
            && restored.EditingId == baseline.Id
            && restored.Draft.Key == "sk-unsaved-secret-99999999"
            && restored.Draft.Notes == "自动锁定前未保存的备注"
            && restored.Baseline.HasSameEditableFields(baseline)
            && !restored.Draft.HasSameEditableFields(restored.Baseline));
        check("restore consumes and clears the stash", !stash.HasDraft && stash.TryRestore(reopenedA) is null);

        // Unlocking a different vault file must reject and clear the stash immediately.
        stash.Stash(reopenedA, baseline.Id, unsavedDraft, baseline);
        reopenedA.Close();
        var vaultB = Vault.Create(vaultPathB, passwordB, iterations: 100_000);
        check("different vault file cannot restore and clears stash", stash.TryRestore(vaultB) is null && !stash.HasDraft);
        vaultB.Close();

        // Rekeying (changing password / salt) invalidates any previously stashed draft.
        reopenedA = Vault.Open(vaultPathA, passwordA);
        stash.Stash(reopenedA, null, emptyNew, new ApiEntry());
        using (var pending = Vault.PrepareKey("stash-password-rotated"))
            reopenedA.Rekey(pending);
        check("rekeyed vault rejects stashed draft and clears stash", stash.TryRestore(reopenedA) is null && !stash.HasDraft);

        // Explicit clear (e.g. app quit) discards stashed draft.
        stash.Stash(reopenedA, null, emptyNew, new ApiEntry());
        check("stash populated before clear", stash.HasDraft);
        stash.Clear();
        check("explicit clear empties stash", !stash.HasDraft && stash.TryRestore(reopenedA) is null);
        reopenedA.Close();
    }
}
