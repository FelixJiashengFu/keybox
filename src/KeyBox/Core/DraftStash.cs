using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace KeyBox.Core;

/// <summary>Serializable snapshot of an in-progress edit session.</summary>
public sealed class DraftSnapshot
{
    public string? EditingId { get; set; }
    public required ApiEntry Draft { get; set; }
    public required ApiEntry Baseline { get; set; }
}

/// <summary>
/// Holds an encrypted in-memory snapshot of an unsaved edit draft across an automatic lock.
/// Plaintext secrets are encrypted with AES-256-GCM under the vault's derived key before the
/// vault closes, so no plaintext secret or decryption key remains in memory while locked.
/// </summary>
public sealed class DraftStash
{
    const int NonceSize = 12, TagSize = 16;

    string? vaultPath;
    byte[]? salt;
    byte[]? nonce;
    byte[]? ciphertext;
    byte[]? tag;

    public bool HasDraft => ciphertext is not null;

    /// <summary>Encrypts and stashes the draft in memory using the currently open vault's key.</summary>
    public void Stash(Vault vault, string? editingId, ApiEntry draft, ApiEntry baseline)
    {
        Clear();
        if (!vault.IsOpen) return;

        var key = vault.ExportKey();
        byte[] plaintext = [];
        try
        {
            var snapshot = new DraftSnapshot
            {
                EditingId = editingId,
                Draft = draft,
                Baseline = baseline,
            };
            plaintext = JsonSerializer.SerializeToUtf8Bytes(snapshot, Vault.Json);
            var normalizedPath = NormalizePath(vault.FilePath);
            var vaultSalt = vault.Salt;
            var iv = RandomNumberGenerator.GetBytes(NonceSize);
            var cipher = new byte[plaintext.Length];
            var authTag = new byte[TagSize];
            using var aes = new AesGcm(key, TagSize);
            aes.Encrypt(iv, plaintext, cipher, authTag, Aad(normalizedPath, vaultSalt));

            vaultPath = normalizedPath;
            salt = vaultSalt;
            nonce = iv;
            ciphertext = cipher;
            tag = authTag;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
            CryptographicOperations.ZeroMemory(key);
        }
    }

    /// <summary>
    /// Attempts to decrypt and consume the stashed draft using the newly unlocked vault.
    /// Always clears the stash immediately, whether restoration succeeds or fails (e.g. different vault).
    /// </summary>
    public DraftSnapshot? TryRestore(Vault vault)
    {
        var savedPath = vaultPath;
        var savedSalt = salt;
        var savedNonce = nonce;
        var savedCipher = ciphertext;
        var savedTag = tag;

        vaultPath = null;
        salt = null;
        nonce = null;
        ciphertext = null;
        tag = null;

        byte[] key = [];
        byte[] plaintext = [];
        try
        {
            if (!vault.IsOpen || savedPath is null || savedSalt is null || savedNonce is null || savedCipher is null || savedTag is null)
                return null;

            var normalizedPath = NormalizePath(vault.FilePath);
            var currentSalt = vault.Salt;
            if (!string.Equals(savedPath, normalizedPath, StringComparison.OrdinalIgnoreCase)
                || !CryptographicOperations.FixedTimeEquals(savedSalt, currentSalt))
                return null;

            key = vault.ExportKey();
            plaintext = new byte[savedCipher.Length];
            using var aes = new AesGcm(key, TagSize);
            aes.Decrypt(savedNonce, savedCipher, savedTag, plaintext, Aad(savedPath, savedSalt));
            return JsonSerializer.Deserialize<DraftSnapshot>(plaintext, Vault.Json);
        }
        catch (Exception ex) when (ex is CryptographicException or JsonException or InvalidOperationException)
        {
            return null;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
            CryptographicOperations.ZeroMemory(key);
            ZeroAndClear(savedSalt);
            ZeroAndClear(savedNonce);
            ZeroAndClear(savedCipher);
            ZeroAndClear(savedTag);
        }
    }

    /// <summary>Zeroes and discards any stashed encrypted draft immediately.</summary>
    public void Clear()
    {
        vaultPath = null;
        ZeroAndClear(salt); salt = null;
        ZeroAndClear(nonce); nonce = null;
        ZeroAndClear(ciphertext); ciphertext = null;
        ZeroAndClear(tag); tag = null;
    }

    /// <summary>Exposes a copy of the raw ciphertext bytes for unit testing.</summary>
    public byte[]? CiphertextCopyForTests => ciphertext is null ? null : (byte[])ciphertext.Clone();

    static string NormalizePath(string path) => Path.GetFullPath(path);

    static byte[] Aad(string normalizedPath, byte[] vaultSalt) =>
        Encoding.UTF8.GetBytes($"keybox-draft-stash|1|{normalizedPath.ToUpperInvariant()}|{Convert.ToBase64String(vaultSalt)}");

    static void ZeroAndClear(byte[]? buffer)
    {
        if (buffer is not null) CryptographicOperations.ZeroMemory(buffer);
    }
}
