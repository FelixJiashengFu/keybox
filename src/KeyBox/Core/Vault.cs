using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace KeyBox.Core;

public sealed class WrongPasswordException() : Exception("主密码错误");

/// <summary>Everything inside the encrypted blob.</summary>
public sealed class VaultData
{
    [JsonRequired] public List<ApiEntry> Entries { get; set; } = [];
}

/// <summary>
/// vault.json: a small plaintext header (KDF parameters, nonce) plus one AES-256-GCM blob
/// holding the serialized <see cref="VaultData"/>. The key comes from PBKDF2-HMAC-SHA256
/// over the master password; the header is bound to the ciphertext as associated data.
/// </summary>
public sealed class Vault
{
    public const int DefaultIterations = 600_000;
    internal const int SaltSize = 16, KeySize = 32;
    const int NonceSize = 12, TagSize = 16, MaxFileSize = 16 * 1024 * 1024;

    public static readonly JsonSerializerOptions Json = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        RespectNullableAnnotations = true,
        AllowDuplicateProperties = false,
    };

    public string FilePath { get; }
    public VaultData Data { get; private set; }
    byte[] key;
    byte[] salt;
    int iterations;

    Vault(string filePath, byte[] key, byte[] salt, int iterations, VaultData data)
    {
        FilePath = filePath;
        this.key = key;
        this.salt = salt;
        this.iterations = iterations;
        Data = data;
    }

    public byte[] Salt => (byte[])salt.Clone();
    public bool IsOpen => key.Length == KeySize;

    public static bool Exists(string filePath) => File.Exists(filePath);

    public static Vault Create(string filePath, string password, int iterations = DefaultIterations)
    {
        if (File.Exists(filePath)) throw new IOException("密钥库已存在");
        ValidateIterations(iterations);
        var salt = RandomNumberGenerator.GetBytes(SaltSize);
        var vault = new Vault(filePath, DeriveKey(password, salt, iterations), salt, iterations, new VaultData());
        try
        {
            // The final rename must also refuse a file created while PBKDF2 was running.
            AppFile.Write(filePath, vault.Encrypt(vault.key, salt, iterations), createOnly: true);
            return vault;
        }
        catch
        {
            vault.Close();
            throw;
        }
    }

    public static Vault Open(string filePath, string password)
    {
        var header = ReadHeader(filePath);
        return Decrypt(filePath, header, DeriveKey(password, header.Kdf.Salt, header.Kdf.Iterations));
    }

    /// <summary>Opens with an already-derived key (quick unlock). Throws WrongPasswordException if it no longer fits.</summary>
    public static Vault OpenWithKey(string filePath, byte[] key)
    {
        if (key is not { Length: KeySize }) throw new InvalidDataException("密钥长度异常");
        return Decrypt(filePath, ReadHeader(filePath), (byte[])key.Clone());
    }

    public byte[] ExportKey() => IsOpen ? (byte[])key.Clone() : throw new InvalidOperationException("密钥库已锁定");

    public void Save() => Save(rotateBackup: true);

    public void Save(bool rotateBackup)
    {
        if (!IsOpen) throw new InvalidOperationException("密钥库已锁定");
        AppFile.Write(FilePath, Encrypt(key, salt, iterations), backup: rotateBackup ? BackupPath(FilePath) : null);
    }

    public static string BackupPath(string filePath) => filePath + ".bak";

    public static bool HasValidBackup(string filePath)
    {
        var backupPath = BackupPath(filePath);
        if (!File.Exists(backupPath)) return false;
        try
        {
            _ = ReadHeader(backupPath);
            return true;
        }
        catch (Exception ex) when (ex is IOException or InvalidDataException or JsonException or FormatException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    /// <summary>
    /// Verifies that <c>vault.json.bak</c> decrypts with <paramref name="password"/>, archives the
    /// damaged primary file to <c>vault.json.corrupt.&lt;yyyyMMdd-HHmmss&gt;</c>, and atomically
    /// promotes the backup into place. Throws <see cref="WrongPasswordException"/> without touching
    /// any file if the password does not match the backup.
    /// </summary>
    public static Vault RestoreFromBackup(string filePath, string password, DateTime? timestamp = null)
    {
        var backupPath = BackupPath(filePath);
        if (!File.Exists(backupPath)) throw new InvalidDataException("未找到可用的自动备份");

        var header = ReadHeader(backupPath);
        var opened = Decrypt(filePath, header, DeriveKey(password, header.Kdf.Salt, header.Kdf.Iterations));
        try
        {
            if (File.Exists(filePath))
            {
                var corruptPath = NextCorruptArchivePath(filePath, timestamp ?? DateTime.Now);
                File.Copy(filePath, corruptPath, overwrite: false);
            }
            File.Move(backupPath, filePath, overwrite: true);
            return opened;
        }
        catch
        {
            opened.Close();
            throw;
        }
    }

    /// <summary>Maps vault open/recovery exceptions to plain-language user messages without internal tokens.</summary>
    public static string DescribeOpenError(Exception ex) => ex switch
    {
        UnauthorizedAccessException => "没有权限读取密钥库文件，请检查文件访问权限。",
        FileNotFoundException or DirectoryNotFoundException => "找不到密钥库文件 vault.json。",
        InvalidDataException data when data.Message.Contains("大小限制") || data.Message.Contains("16 MiB") || data.Message.Contains("文件为空")
            => "密钥库文件为空或超过 16 MiB 大小限制。",
        InvalidDataException data when data.Message.Contains("不认识的密钥库格式")
            => "无法识别密钥库文件格式，文件可能已被修改或版本不兼容。",
        InvalidDataException or JsonException or FormatException
            => "密钥库文件可能已损坏，无法读取。",
        IOException => "无法读取密钥库文件，请检查文件是否损坏或被占用。",
        _ => "无法读取密钥库文件，请检查文件状态和访问权限。",
    };

    static string NextCorruptArchivePath(string filePath, DateTime timestamp)
    {
        var stamp = timestamp.ToString("yyyyMMdd-HHmmss", System.Globalization.CultureInfo.InvariantCulture);
        var basePath = $"{filePath}.corrupt.{stamp}";
        if (!File.Exists(basePath)) return basePath;
        for (int i = 1; ; i++)
        {
            var candidate = $"{basePath}-{i}";
            if (!File.Exists(candidate)) return candidate;
        }
    }

    byte[] Encrypt(byte[] encryptionKey, byte[] encryptionSalt, int rounds)
    {
        if (Data.Entries is null || Data.Entries.Any(e => e is null)) throw new InvalidDataException("密钥库条目异常");
        var plaintext = JsonSerializer.SerializeToUtf8Bytes(Data, Json);
        try
        {
            // Base64 adds at least a third, plus the JSON envelope. Check the exact size below.
            if (plaintext.Length > MaxFileSize * 3 / 4 - TagSize) throw new InvalidDataException("密钥库超过 16 MiB");
            var nonce = RandomNumberGenerator.GetBytes(NonceSize);
            var blob = new byte[plaintext.Length + TagSize];
            using var aes = new AesGcm(encryptionKey, TagSize);
            aes.Encrypt(nonce, plaintext, blob.AsSpan(0, plaintext.Length), blob.AsSpan(plaintext.Length), Aad(rounds, encryptionSalt));
            var header = new VaultHeader
            {
                Kdf = new KdfParams { Iterations = rounds, Salt = encryptionSalt },
                Nonce = nonce,
                Data = blob,
            };
            var encoded = JsonSerializer.SerializeToUtf8Bytes(header, Json);
            if (encoded.Length > MaxFileSize) throw new InvalidDataException("密钥库超过 16 MiB");
            return encoded;
        }
        finally { CryptographicOperations.ZeroMemory(plaintext); }
    }

    /// <summary>A single-use key. Dispose it if the window closes or locks during derivation.</summary>
    public sealed class PendingKey : IDisposable
    {
        internal byte[] Salt { get; } = RandomNumberGenerator.GetBytes(SaltSize);
        byte[] key;

        internal PendingKey(string password) => key = DeriveKey(password, Salt, DefaultIterations);

        internal byte[] Take()
        {
            if (key.Length == 0) throw new InvalidOperationException("新密钥已失效");
            var result = key;
            key = [];
            return result;
        }

        public void Dispose()
        {
            CryptographicOperations.ZeroMemory(key);
            key = [];
        }
    }

    /// <summary>The slow half of a password change (PBKDF2); safe to run off the UI thread.</summary>
    public static PendingKey PrepareKey(string newPassword) => new(newPassword);

    public void Rekey(PendingKey next)
    {
        if (!IsOpen) throw new InvalidOperationException("密钥库已锁定");
        var newKey = next.Take();
        try
        {
            // Write a recoverable snapshot under the new password first. A failure at either
            // step leaves the old primary and its in-memory key intact. Never copy it to .bak.
            var snapshot = Encrypt(newKey, next.Salt, DefaultIterations);
            AppFile.Write(FilePath + ".bak", snapshot);
            AppFile.Write(FilePath, snapshot);
        }
        catch
        {
            CryptographicOperations.ZeroMemory(newKey);
            throw;
        }
        CryptographicOperations.ZeroMemory(key);
        key = newKey;
        salt = next.Salt;
        iterations = DefaultIterations;
    }

    public void ChangePassword(string newPassword)
    {
        using var pending = PrepareKey(newPassword);
        Rekey(pending);
    }

    public bool CheckPassword(string password)
    {
        if (!IsOpen) return false;
        var candidate = DeriveKey(password, salt, iterations);
        try { return CryptographicOperations.FixedTimeEquals(candidate, key); }
        finally { CryptographicOperations.ZeroMemory(candidate); }
    }

    public void Close()
    {
        CryptographicOperations.ZeroMemory(key);
        key = [];
        Data = new VaultData();
    }

    // Owns the supplied key, including on every error path.
    static Vault Decrypt(string filePath, VaultHeader header, byte[] key)
    {
        byte[] plaintext = [];
        try
        {
            var blob = header.Data;
            plaintext = new byte[blob.Length - TagSize];
            using var aes = new AesGcm(key, TagSize);
            aes.Decrypt(header.Nonce, blob.AsSpan(0, plaintext.Length), blob.AsSpan(plaintext.Length), plaintext,
                Aad(header.Kdf.Iterations, header.Kdf.Salt));
            var data = JsonSerializer.Deserialize<VaultData>(plaintext, Json);
            // RespectNullableAnnotations doesn't cover root values or collection elements.
            if (data?.Entries is null || data.Entries.Any(e => e is null)) throw new InvalidDataException("密钥库条目异常");
            var opened = new Vault(filePath, key, header.Kdf.Salt, header.Kdf.Iterations, data);
            key = []; // ownership transferred to the open vault
            return opened;
        }
        catch (AuthenticationTagMismatchException) { throw new WrongPasswordException(); }
        catch (JsonException) { throw new InvalidDataException("密钥库条目异常"); }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
            CryptographicOperations.ZeroMemory(key);
        }
    }

    static VaultHeader ReadHeader(string filePath)
    {
        var header = AppFile.Read<VaultHeader>(filePath, MaxFileSize);
        if (header.Format != VaultHeader.FormatName || header.Version != 1 || header.Kdf.Name != KdfParams.Pbkdf2 || header.Cipher != VaultHeader.CipherName)
            throw new InvalidDataException("不认识的密钥库格式");
        ValidateIterations(header.Kdf.Iterations);
        if (header.Kdf.Salt.Length != SaltSize || header.Nonce.Length != NonceSize || header.Data.Length < TagSize)
            throw new InvalidDataException("密钥库参数异常");
        return header;
    }

    static void ValidateIterations(int count)
    {
        if (count is < 100_000 or > 5_000_000) throw new InvalidDataException("密钥库参数异常");
    }

    static byte[] DeriveKey(string password, byte[] salt, int iterations)
    {
        var bytes = Encoding.UTF8.GetBytes(password.Normalize(NormalizationForm.FormC));
        try { return Rfc2898DeriveBytes.Pbkdf2(bytes, salt, iterations, HashAlgorithmName.SHA256, KeySize); }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }

    static byte[] Aad(int iterations, byte[] salt) =>
        Encoding.UTF8.GetBytes(FormattableString.Invariant($"{VaultHeader.FormatName}|1|{KdfParams.Pbkdf2}|{iterations}|{Convert.ToBase64String(salt)}|{VaultHeader.CipherName}"));

    sealed class VaultHeader
    {
        public const string FormatName = "keybox-vault", CipherName = "AES-256-GCM";
        [JsonRequired] public string Format { get; set; } = FormatName;
        [JsonRequired] public int Version { get; set; } = 1;
        public required KdfParams Kdf { get; set; }
        [JsonRequired] public string Cipher { get; set; } = CipherName;
        public required byte[] Nonce { get; set; }
        public required byte[] Data { get; set; }
    }

    sealed class KdfParams
    {
        public const string Pbkdf2 = "PBKDF2-HMAC-SHA256";
        [JsonRequired] public string Name { get; set; } = Pbkdf2;
        public required int Iterations { get; set; }
        public required byte[] Salt { get; set; }
    }
}

/// <summary>Bounded JSON reads and same-directory atomic writes for KeyBox's local files.</summary>
internal static class AppFile
{
    public static T Read<T>(string path, int limit) where T : class
    {
        using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        var length = fs.Length;
        if (length <= 0 || length > limit) throw new InvalidDataException("文件为空或超过大小限制");
        var bytes = new byte[(int)length];
        fs.ReadExactly(bytes);
        var json = bytes.AsSpan();
        if (json.StartsWith(Encoding.UTF8.Preamble)) json = json[3..];
        try { return JsonSerializer.Deserialize<T>(json, Vault.Json) ?? throw new InvalidDataException("文件为空"); }
        catch (JsonException) { throw new InvalidDataException("文件格式异常"); }
    }

    public static void Write(string path, byte[] content, bool createOnly = false, string? backup = null)
    {
        var dir = Path.GetDirectoryName(Path.GetFullPath(path))!;
        Directory.CreateDirectory(dir);
        var tmp = Path.Combine(dir, Path.GetRandomFileName());
        bool created = false;
        try
        {
            using (var fs = new FileStream(tmp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                created = true;
                fs.Write(content);
                fs.Flush(flushToDisk: true);
            }
            // Preserve the existing file permissions when replacing a file. Never overwrite
            // a competing creation if the destination appears after the existence check.
            if (!createOnly && File.Exists(path)) File.Replace(tmp, path, backup);
            else File.Move(tmp, path);
            created = false;
        }
        finally
        {
            if (created)
            {
                try { File.Delete(tmp); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            }
        }
    }
}
