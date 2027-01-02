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

public sealed record BackupMergeResult(List<ApiEntry> Merged, int AddedCount, int SkippedCount);
public sealed record BackupReplaceResult(int EntryCount, bool KeyChanged);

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
    public VaultData Data
    {
        get { lock (keyLock) return data; }
        private set { lock (keyLock) data = value; }
    }
    readonly SemaphoreSlim writeGate = new(1, 1);
    readonly object keyLock = new();
    VaultData data;
    byte[] key;
    byte[] salt;
    int iterations;

    Vault(string filePath, byte[] key, byte[] salt, int iterations, VaultData data)
    {
        FilePath = filePath;
        this.key = key;
        this.salt = salt;
        this.iterations = iterations;
        this.data = data;
    }

    public byte[] Salt { get { lock (keyLock) return (byte[])salt.Clone(); } }
    public bool IsOpen { get { lock (keyLock) return key.Length == KeySize; } }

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
            AppFile.Write(filePath, Encrypt(vault.Data, vault.key, salt, iterations), createOnly: true);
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

    public byte[] ExportKey()
    {
        lock (keyLock)
            return key.Length == KeySize ? (byte[])key.Clone() : throw new InvalidOperationException("密钥库已锁定");
    }

    public void Save() => Save(rotateBackup: true);

    public void Save(bool rotateBackup)
    {
        var snapshot = Snapshot(Data.Entries);
        writeGate.Wait();
        try { WriteLocked(snapshot, updateData: false, rotateBackup: rotateBackup); }
        finally { writeGate.Release(); }
    }

    public static string BackupPath(string filePath) => filePath + ".bak";

    /// <summary>
    /// Copies the already-encrypted vault file to <paramref name="destinationPath"/> after validating
    /// its bounds and header. Never decrypts secrets and refuses to overwrite the live vault or its .bak.
    /// </summary>
    public static void ExportEncryptedBackup(string sourcePath, string destinationPath)
    {
        var (fullSource, fullDest) = ValidateExportDestination(sourcePath, destinationPath);
        var (_, bytes) = ReadHeaderWithBytes(fullSource);
        AppFile.Write(fullDest, bytes);
    }

    /// <summary>
    /// Reads the validated encrypted vault bytes under <c>writeGate</c> on a background thread and
    /// writes them atomically to <paramref name="destinationPath"/> without blocking the UI thread
    /// or decrypting secrets.
    /// </summary>
    public Task ExportEncryptedBackupAsync(string destinationPath, CancellationToken cancellationToken = default)
    {
        var (fullSource, fullDest) = ValidateExportDestination(FilePath, destinationPath);
        var acquired = writeGate.WaitAsync(cancellationToken);
        return Task.Run(async () =>
        {
            byte[] bytes;
            await acquired.ConfigureAwait(false);
            try
            {
                if (!IsOpen) throw new InvalidOperationException("密钥库已锁定");
                (_, bytes) = ReadHeaderWithBytes(fullSource);
            }
            finally { writeGate.Release(); }
            cancellationToken.ThrowIfCancellationRequested();
            AppFile.Write(fullDest, bytes);
        }, cancellationToken);
    }

    static (string FullSource, string FullDest) ValidateExportDestination(string sourcePath, string destinationPath)
    {
        var fullSource = Path.GetFullPath(sourcePath);
        var fullBackup = Path.GetFullPath(BackupPath(sourcePath));
        var fullDest = Path.GetFullPath(destinationPath);
        if (string.Equals(fullDest, fullSource, StringComparison.OrdinalIgnoreCase)
            || string.Equals(fullDest, fullBackup, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("不能覆盖正在使用的密钥库或自动备份文件");
        return (fullSource, fullDest);
    }

    /// <summary>
    /// Merges entries from an imported backup into <paramref name="existing"/>, skipping entries whose
    /// ID or non-empty trimmed API key already exists.
    /// </summary>
    public static BackupMergeResult MergeEntries(IReadOnlyList<ApiEntry> existing, IReadOnlyList<ApiEntry> incoming)
    {
        var merged = Snapshot(existing);
        var seenIds = new HashSet<string>(StringComparer.Ordinal);
        var seenKeys = new HashSet<string>(StringComparer.Ordinal);
        foreach (var entry in merged)
        {
            if (!string.IsNullOrEmpty(entry.Id)) seenIds.Add(entry.Id);
            var trimmedKey = entry.Key.Trim();
            if (trimmedKey.Length > 0) seenKeys.Add(trimmedKey);
        }

        int added = 0, skipped = 0;
        foreach (var entry in incoming)
        {
            if (entry is null) { skipped++; continue; }
            var trimmedKey = entry.Key.Trim();
            bool duplicate = (!string.IsNullOrEmpty(entry.Id) && seenIds.Contains(entry.Id))
                || (trimmedKey.Length > 0 && seenKeys.Contains(trimmedKey));
            if (duplicate)
            {
                skipped++;
                continue;
            }
            var copy = entry.Clone();
            merged.Add(copy);
            if (!string.IsNullOrEmpty(copy.Id)) seenIds.Add(copy.Id);
            if (trimmedKey.Length > 0) seenKeys.Add(trimmedKey);
            added++;
        }
        return new BackupMergeResult(merged, added, skipped);
    }

    /// <summary>
    /// Validates <paramref name="backupFilePath"/> (size, header, and AES-256-GCM decryption with
    /// <paramref name="password"/>) before touching disk. Archives any existing <paramref name="targetPath"/>
    /// to <c>vault.json.corrupt.&lt;yyyyMMdd-HHmmss&gt;</c>, atomically installs the verified backup,
    /// and returns the unlocked <see cref="Vault"/>.
    /// </summary>
    public static Vault RestoreFromFile(string backupFilePath, string targetPath, string password, DateTime? timestamp = null)
    {
        if (!File.Exists(backupFilePath)) throw new FileNotFoundException("找不到所选的加密备份文件。", backupFilePath);
        var (header, rawBytes) = ReadHeaderWithBytes(backupFilePath);
        var opened = Decrypt(targetPath, header, DeriveKey(password, header.Kdf.Salt, header.Kdf.Iterations));
        try
        {
            if (File.Exists(targetPath))
            {
                var corruptPath = NextCorruptArchivePath(targetPath, timestamp ?? DateTime.Now);
                File.Copy(targetPath, corruptPath, overwrite: false);
            }
            AppFile.Write(targetPath, rawBytes);
            return opened;
        }
        catch
        {
            opened.Close();
            throw;
        }
    }

    /// <summary>
    /// Verifies <paramref name="backupFilePath"/> off the UI thread, then serializes through
    /// <c>writeGate</c> to rotate the current <c>vault.json</c> into <c>vault.json.bak</c>, install
    /// the verified backup, and swap the in-memory vault state.
    /// </summary>
    public Task<BackupReplaceResult> ReplaceFromFileAsync(string backupFilePath, string password, CancellationToken cancellationToken = default)
    {
        return Task.Run(async () =>
        {
            if (!File.Exists(backupFilePath)) throw new FileNotFoundException("找不到所选的加密备份文件。", backupFilePath);
            var (header, rawBytes) = ReadHeaderWithBytes(backupFilePath);
            var verified = Decrypt(FilePath, header, DeriveKey(password, header.Kdf.Salt, header.Kdf.Iterations));
            try
            {
                await writeGate.WaitAsync(cancellationToken).ConfigureAwait(false);
                try
                {
                    if (!IsOpen) throw new InvalidOperationException("密钥库已锁定");
                    AppFile.Write(FilePath, rawBytes, backup: BackupPath(FilePath));
                    bool keyChanged;
                    int entryCount;
                    lock (keyLock)
                    {
                        if (key.Length != KeySize) throw new InvalidOperationException("密钥库已锁定");
                        keyChanged = !CryptographicOperations.FixedTimeEquals(key, verified.key)
                            || !salt.SequenceEqual(verified.salt)
                            || iterations != verified.iterations;
                        CryptographicOperations.ZeroMemory(key);
                        key = verified.key;
                        salt = verified.salt;
                        iterations = verified.iterations;
                        data = verified.data;
                        entryCount = data.Entries.Count;
                        verified.key = [];
                        verified.data = new VaultData();
                    }
                    return new BackupReplaceResult(entryCount, keyChanged);
                }
                finally { writeGate.Release(); }
            }
            finally
            {
                verified.Close();
            }
        }, cancellationToken);
    }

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
    public static string DescribeOpenError(Exception ex, bool isBackupFile = false) => ex switch
    {
        UnauthorizedAccessException => isBackupFile
            ? "没有权限读取所选备份文件，请检查文件访问权限。"
            : "没有权限读取密钥库文件，请检查文件访问权限。",
        FileNotFoundException or DirectoryNotFoundException => isBackupFile
            ? "找不到所选的备份文件，可能已被移动或删除。"
            : "找不到密钥库文件 vault.json。",
        InvalidDataException data when data.Message.Contains("大小限制") || data.Message.Contains("16 MiB") || data.Message.Contains("文件为空")
            => isBackupFile
                ? "所选备份文件为空或超过 16 MiB 大小限制。"
                : "密钥库文件为空或超过 16 MiB 大小限制。",
        InvalidDataException data when data.Message.Contains("不认识的密钥库格式")
            => isBackupFile
                ? "无法识别所选备份文件的格式，文件可能已被修改或版本不兼容。"
                : "无法识别密钥库文件格式，文件可能已被修改或版本不兼容。",
        InvalidDataException or JsonException or FormatException
            => isBackupFile
                ? "所选备份文件可能已损坏，无法读取。"
                : "密钥库文件可能已损坏，无法读取。",
        IOException => isBackupFile
            ? "无法读取所选备份文件，请检查文件是否损坏或被占用。"
            : "无法读取密钥库文件，请检查文件是否损坏或被占用。",
        _ => isBackupFile
            ? "无法读取所选备份文件，请检查文件状态和访问权限。"
            : "无法读取密钥库文件，请检查文件状态和访问权限。",
    };

    /// <summary>Maps backup export exceptions to plain-language Chinese guidance.</summary>
    public static string DescribeExportError(Exception ex) => ex switch
    {
        InvalidOperationException => "密钥库已锁定，请先解锁后再导出。",
        InvalidDataException data when data.Message.Contains("不能覆盖") => data.Message,
        InvalidDataException data when data.Message.Contains("大小限制") || data.Message.Contains("16 MiB") || data.Message.Contains("文件为空")
            => "当前密钥库文件为空或超过 16 MiB 大小限制，无法导出。",
        InvalidDataException or JsonException or FormatException
            => "当前密钥库文件格式异常，无法导出。",
        UnauthorizedAccessException => "没有权限写入目标位置，请换一个文件夹或检查权限。",
        FileNotFoundException or DirectoryNotFoundException => "目标路径无效或源文件不存在，请重新选择保存位置。",
        IOException io when (io.HResult & 0xFFFF) is 0x0070 or 0x0027 => "目标磁盘空间不足，请清理空间或换一个位置后重试。",
        IOException => "导出失败，请检查目标路径权限与磁盘空间。",
        _ => "导出失败，请检查目标路径权限与磁盘空间。",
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

    /// <summary>
    /// Snapshots entries on the calling thread, then serializes JSON encoding, AES-256-GCM encryption,
    /// and atomic disk replacement on a background thread through the single-writer gate.
    /// </summary>
    public Task SaveAsync(IReadOnlyList<ApiEntry>? entries = null, CancellationToken cancellationToken = default, bool rotateBackup = true)
    {
        bool updateData = entries is not null;
        var snapshot = Snapshot(entries ?? Data.Entries);
        var acquired = writeGate.WaitAsync(cancellationToken);
        return Task.Run(async () =>
        {
            await acquired.ConfigureAwait(false);
            try { WriteLocked(snapshot, updateData, rotateBackup); }
            finally { writeGate.Release(); }
        });
    }

    static List<ApiEntry> Snapshot(IEnumerable<ApiEntry>? entries)
    {
        if (entries is null) throw new InvalidDataException("密钥库条目异常");
        var copy = new List<ApiEntry>();
        foreach (var entry in entries)
        {
            if (entry is null) throw new InvalidDataException("密钥库条目异常");
            copy.Add(entry.Clone());
        }
        return copy;
    }

    void WriteLocked(List<ApiEntry> snapshot, bool updateData, bool rotateBackup = true)
    {
        byte[] encryptionKey;
        byte[] encryptionSalt;
        int rounds;
        lock (keyLock)
        {
            if (key.Length != KeySize) throw new InvalidOperationException("密钥库已锁定");
            encryptionKey = (byte[])key.Clone();
            encryptionSalt = (byte[])salt.Clone();
            rounds = iterations;
        }
        try
        {
            var payload = new VaultData { Entries = snapshot };
            AppFile.Write(FilePath, Encrypt(payload, encryptionKey, encryptionSalt, rounds), backup: rotateBackup ? BackupPath(FilePath) : null);
            if (updateData)
            {
                lock (keyLock)
                {
                    if (key.Length == KeySize) data = payload;
                }
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(encryptionKey);
        }
    }

    static byte[] Encrypt(VaultData payload, byte[] encryptionKey, byte[] encryptionSalt, int rounds)
    {
        if (payload.Entries is null || payload.Entries.Any(e => e is null)) throw new InvalidDataException("密钥库条目异常");
        var plaintext = JsonSerializer.SerializeToUtf8Bytes(payload, Json);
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
        writeGate.Wait();
        try { RekeyLocked(next); }
        finally { writeGate.Release(); }
    }

    public Task RekeyAsync(PendingKey next, CancellationToken cancellationToken = default)
    {
        var acquired = writeGate.WaitAsync(cancellationToken);
        return Task.Run(async () =>
        {
            await acquired.ConfigureAwait(false);
            try { RekeyLocked(next); }
            finally { writeGate.Release(); }
        });
    }

    void RekeyLocked(PendingKey next)
    {
        if (!IsOpen) throw new InvalidOperationException("密钥库已锁定");
        var snapshot = Snapshot(Data.Entries);
        var newKey = next.Take();
        try
        {
            // Write a recoverable snapshot under the new password first. A failure at either
            // step leaves the old primary and its in-memory key intact. Never copy it to .bak.
            var encoded = Encrypt(new VaultData { Entries = snapshot }, newKey, next.Salt, DefaultIterations);
            AppFile.Write(FilePath + ".bak", encoded);
            AppFile.Write(FilePath, encoded);
        }
        catch
        {
            CryptographicOperations.ZeroMemory(newKey);
            throw;
        }
        lock (keyLock)
        {
            CryptographicOperations.ZeroMemory(key);
            key = newKey;
            salt = next.Salt;
            iterations = DefaultIterations;
        }
    }

    public bool CheckPassword(string password)
    {
        byte[] currentKey;
        byte[] currentSalt;
        int currentIterations;
        lock (keyLock)
        {
            if (key.Length != KeySize) return false;
            currentKey = (byte[])key.Clone();
            currentSalt = (byte[])salt.Clone();
            currentIterations = iterations;
        }
        byte[]? candidate = null;
        try
        {
            candidate = DeriveKey(password, currentSalt, currentIterations);
            return CryptographicOperations.FixedTimeEquals(candidate, currentKey);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(currentKey);
            if (candidate is not null) CryptographicOperations.ZeroMemory(candidate);
        }
    }

    public void Close()
    {
        writeGate.Wait();
        try { CloseLocked(); }
        finally { writeGate.Release(); }
    }

    public Task CloseAsync()
    {
        var acquired = writeGate.WaitAsync();
        return Task.Run(async () =>
        {
            await acquired.ConfigureAwait(false);
            try { CloseLocked(); }
            finally { writeGate.Release(); }
        });
    }

    void CloseLocked()
    {
        lock (keyLock)
        {
            CryptographicOperations.ZeroMemory(key);
            key = [];
            data = new VaultData();
        }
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

    static VaultHeader ReadHeader(string filePath) => ReadHeaderWithBytes(filePath).Header;

    static (VaultHeader Header, byte[] RawBytes) ReadHeaderWithBytes(string filePath)
    {
        var bytes = AppFile.ReadBytes(filePath, MaxFileSize);
        var header = AppFile.Parse<VaultHeader>(bytes);
        if (header.Format != VaultHeader.FormatName || header.Version != 1 || header.Kdf.Name != KdfParams.Pbkdf2 || header.Cipher != VaultHeader.CipherName)
            throw new InvalidDataException("不认识的密钥库格式");
        ValidateIterations(header.Kdf.Iterations);
        if (header.Kdf.Salt.Length != SaltSize || header.Nonce.Length != NonceSize || header.Data.Length < TagSize)
            throw new InvalidDataException("密钥库参数异常");
        return (header, bytes);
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
    public static byte[] ReadBytes(string path, int limit)
    {
        using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        var length = fs.Length;
        if (length <= 0 || length > limit) throw new InvalidDataException("文件为空或超过大小限制");
        var bytes = new byte[(int)length];
        fs.ReadExactly(bytes);
        return bytes;
    }

    public static T Read<T>(string path, int limit) where T : class => Parse<T>(ReadBytes(path, limit));

    public static T Parse<T>(byte[] bytes) where T : class
    {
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
