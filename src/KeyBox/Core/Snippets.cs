using System.Diagnostics;
using System.IO;

namespace KeyBox.Core;

/// <summary>Produce literal assignments. Validate here too: imported and older vaults bypass the editor.</summary>
public static class Snippets
{
    public static bool IsValidName(string name) =>
        name.Length is > 0 and <= 256 && (char.IsAsciiLetter(name[0]) || name[0] == '_') &&
        name.All(c => char.IsAsciiLetterOrDigit(c) || c == '_');

    public static bool IsKey(string value) => value.Length is > 0 and <= 16_384 && value.All(c => c is >= '!' and <= '~');

    static void Validate(string name, string value)
    {
        if (!IsValidName(name) || value.Length is 0 or > 16_384 || value.Any(c => c is < ' ' or > '~'))
            throw new ArgumentException("变量名或值含不支持的字符。");
    }

    public static string PowerShell(string name, string value)
    {
        Validate(name, value);
        return $"$env:{name} = '{value.Replace("'", "''")}'";
    }

    public static string Bash(string name, string value)
    {
        Validate(name, value);
        return $"export {name}='{value.Replace("'", "'\\''")}'";
    }

    public static string Cmd(string name, string value)
    {
        Validate(name, value);
        if (value.IndexOfAny(['"', '%', '!']) >= 0) throw new ArgumentException("无法安全地生成 CMD 命令。");
        return $"set \"{name}={value}\"";
    }

    public static string DotEnv(string name, string value)
    {
        Validate(name, value);
        // dotenv readers differ on expansion. Don't generate references or command substitutions.
        if (value.Contains('$') || value.Contains((char)96)) throw new ArgumentException("无法安全地生成 .env 行。");
        return value.All(c => char.IsAsciiLetterOrDigit(c) || "-_./+:".Contains(c))
            ? $"{name}={value}"
            : $"{name}=\"{value.Replace("\\", "\\\\").Replace("\"", "\\\"")}\"";
    }

    // Only the child environment receives the value. Never put a key in arguments or a profile.
    public static ProcessStartInfo TemporaryShell(string name, string value)
    {
        if (!EnvScanner.IsSecretName(name) || !IsKey(value))
            throw new ArgumentException("请先设置有效的密钥变量名和 Key。");
        var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"))
        {
            UseShellExecute = false,
            WorkingDirectory = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            ArgumentList = { "-NoLogo", "-NoProfile" }
        };
        start.Environment[name] = value;
        return start;
    }
}
