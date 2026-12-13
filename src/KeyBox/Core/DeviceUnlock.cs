using System.IO;
using System.Security.Cryptography;
using System.Text.Json;

namespace KeyBox.Core;

/// <summary>
/// Optional "unlock without the master password on this PC": the vault key, wrapped with
/// Windows DPAPI (CurrentUser), so only this Windows account on this machine can unwrap it.
/// </summary>
public static class DeviceUnlock
{
    sealed class DeviceKeyFile
    {
        public required byte[] Salt { get; set; }
        public required byte[] Key { get; set; }
    }

    public static bool IsEnabled(DataPaths paths) => File.Exists(paths.DeviceKey);

    public static void Enable(DataPaths paths, Vault vault)
    {
        var salt = vault.Salt;
        var key = vault.ExportKey();
        try
        {
            var wrapped = ProtectedData.Protect(key, salt, DataProtectionScope.CurrentUser);
            var file = new DeviceKeyFile { Salt = salt, Key = wrapped };
            AppFile.Write(paths.DeviceKey, JsonSerializer.SerializeToUtf8Bytes(file, Vault.Json));
        }
        finally { CryptographicOperations.ZeroMemory(key); }
    }

    public static void Disable(DataPaths paths) => File.Delete(paths.DeviceKey);

    /// <summary>Fall back to the master password for missing, stale or unreadable device keys.</summary>
    public static Vault? TryOpen(DataPaths paths)
    {
        if (!IsEnabled(paths)) return null;
        byte[]? key = null;
        try
        {
            var file = AppFile.Read<DeviceKeyFile>(paths.DeviceKey, 64 * 1024);
            if (file.Salt.Length != Vault.SaltSize || file.Key.Length == 0) throw new InvalidDataException();
            key = ProtectedData.Unprotect(file.Key, file.Salt, DataProtectionScope.CurrentUser);
            return Vault.OpenWithKey(paths.Vault, key);
        }
        catch (Exception ex) when (ex is WrongPasswordException or CryptographicException or InvalidDataException)
        {
            try { Disable(paths); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
            return null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return null; }
        finally
        {
            if (key is not null) CryptographicOperations.ZeroMemory(key);
        }
    }
}
