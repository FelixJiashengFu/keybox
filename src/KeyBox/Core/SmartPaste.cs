using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace KeyBox.Core;

/// <summary>Parse only plain, literal input from an explicit paste. No shell, evaluation, or URL import.</summary>
public sealed partial class SmartPaste
{
    public const int MaxBytes = 256 * 1024;
    const int MaxRows = 500;
    public List<EnvCandidate> Candidates { get; private set; } = [];
    public int Skipped { get; private set; }
    public int Repeated { get; private set; }
    public string? Error { get; private set; }

    [GeneratedRegex(@"^(?:(?:export[ \t]+|\$env:)?([A-Za-z_][A-Za-z0-9_]*)[ \t]*=[ \t]*)(.+)$",
        RegexOptions.CultureInvariant | RegexOptions.IgnoreCase | RegexOptions.NonBacktracking)]
    private static partial Regex Assignment();

    [GeneratedRegex(@"^(?:(?:Authorization:[ \t]*)?Bearer[ \t]+|(?:x-api-key|x-goog-api-key|api-key):[ \t]*)([^ \t]+)$",
        RegexOptions.CultureInvariant | RegexOptions.IgnoreCase | RegexOptions.NonBacktracking)]
    private static partial Regex Header();

    public static SmartPaste Parse(string text, IEnumerable<ApiEntry> stored)
    {
        var result = new SmartPaste();
        if (text.Length > MaxBytes || Encoding.UTF8.GetByteCount(text) > MaxBytes)
            return new() { Error = "内容超过 256 KiB，请分批粘贴。" };
        text = text.Trim().TrimStart('\uFEFF').TrimStart();
        var values = new List<(string Name, string Value)>();
        int rows = 0;

        void Add(string name, string? value)
        {
            if (value is null || !IsLiteral(value) || (name != "" && !EnvScanner.IsSecretName(name)))
                result.Skipped++;
            else values.Add((name, value));
        }

        if (text.StartsWith('{'))
        {
            try
            {
                using var doc = JsonDocument.Parse(text, new JsonDocumentOptions { MaxDepth = 4, AllowDuplicateProperties = false });
                foreach (var item in doc.RootElement.EnumerateObject())
                {
                    if (++rows > MaxRows) break;
                    Add(item.Name, item.Name.Length > 0 && item.Value.ValueKind == JsonValueKind.String
                        ? item.Value.GetString() : null);
                }
            }
            // Escaped, unpaired UTF-16 surrogates may fail when a property is read, after Parse.
            catch (Exception ex) when (ex is JsonException or InvalidOperationException or ArgumentException)
            { return new() { Error = "JSON 格式不正确。请粘贴变量名唯一、值为字符串的对象。" }; }
        }
        else
        {
            var lines = text.ReplaceLineEndings("\n").Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                .Where(s => !s.StartsWith('#')).Take(MaxRows + 1).ToArray();
            rows = lines.Length;
            if (rows <= MaxRows)
            {
                foreach (var line in lines)
                {
                    var header = Header().Match(line);
                    if (header.Success) { Add("", header.Groups[1].Value); continue; }
                    var assignment = Assignment().Match(line);
                    if (assignment.Success && EnvScanner.IsSecretName(assignment.Groups[1].Value))
                    {
                        Add(assignment.Groups[1].Value, Unquote(assignment.Groups[2].Value));
                        continue;
                    }
                    // Preserve base64 padding. Reject unrecognised assignments and arbitrary lines in a batch.
                    if ((!line.EndsWith('=') || (line.Length >= 8 && !EnvScanner.IsSecretName(line.TrimEnd('=')))) &&
                        (lines.Length == 1 || Providers.GuessFromKey(line) != null) &&
                        !line.TrimEnd('=').Contains('=') && !line.Contains(':'))
                        Add("", line);
                    else result.Skipped++;
                }
            }
        }

        if (rows > MaxRows) return new() { Error = "最多一次解析 500 项，请分批粘贴。" };
        result.Candidates = EnvScanner.Review(values, stored, pasted: true);
        result.Repeated = values.Count - result.Candidates.Count;
        if (result.Candidates.Count == 0)
            result.Error = "没有识别出 Key。请粘贴密钥、请求头或不含命令和变量引用的密钥赋值。";
        return result;
    }

    static bool IsLiteral(string value) => Snippets.IsKey(value) && value.TrimEnd('=').Length > 0 &&
        value.IndexOfAny(['$', (char)96, '\\', '"', '\'', ';', '|', '<', '>', '&', '(', ')', '{', '}']) < 0 &&
        !value.StartsWith('#') && !value.StartsWith('[') && !value.Contains("://") &&
        !value.Contains("****") && !value.Contains("...");

    static string? Unquote(string text)
    {
        if (text.Length == 0) return null;
        if (text[0] is '\'' or '"')
        {
            var end = text.IndexOf(text[0], 1);
            if (end < 0) return null;
            var tail = text[(end + 1)..].TrimStart();
            return tail.Length == 0 || tail.StartsWith('#') ? text[1..end] : null;
        }
        var space = text.IndexOfAny([' ', '\t']);
        if (space < 0) return text;
        return text[space..].TrimStart().StartsWith('#') ? text[..space] : null;
    }
}
