using System.IO;
using System.Text.Json;

namespace KeyBox.Core;

/// <summary>Non-secret preferences (settings.json next to vault.json).</summary>
public sealed class AppSettings
{
    /// <summary>Lock after this many idle minutes; 0 = never.</summary>
    public int AutoLockMinutes { get; set; } = 5;
    /// <summary>Clear a copied key from the clipboard after this many seconds; 0 = never.</summary>
    public int ClipboardSeconds { get; set; } = 30;

    public static AppSettings Load(string path)
    {
        try
        {
            var settings = AppFile.Read<AppSettings>(path, 64 * 1024);
            if (settings.AutoLockMinutes is < 0 or > 60) settings.AutoLockMinutes = 5;
            if (settings.ClipboardSeconds is < 0 or > 120) settings.ClipboardSeconds = 30;
            return settings;
        }
        catch (Exception ex) when (ex is InvalidDataException or IOException or UnauthorizedAccessException)
        {
            return new();
        }
    }

    public void Save(string path) => AppFile.Write(path, JsonSerializer.SerializeToUtf8Bytes(this, Vault.Json));
}

/// <summary>Where KeyBox keeps its files. Default %APPDATA%\KeyBox; "--data DIR" overrides.</summary>
public sealed class DataPaths(string dir)
{
    public string Dir { get; } = Path.GetFullPath(dir);
    public string Vault => Path.Combine(Dir, "vault.json");
    public string Settings => Path.Combine(Dir, "settings.json");
    public string DeviceKey => Path.Combine(Dir, "device.key");

    public static DataPaths FromArgs(string[] args)
    {
        var i = Array.IndexOf(args, "--data");
        var dir = i >= 0 && i + 1 < args.Length
            ? args[i + 1]
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "KeyBox");
        Directory.CreateDirectory(dir);
        return new DataPaths(dir);
    }
}
