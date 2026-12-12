using System.Collections;
using System.Text.RegularExpressions;

namespace KeyBox.Core;

public sealed record EnvCandidate(string Name, string Value, ProviderPreset? Guess, bool AlreadyStored,
    bool Conflict = false, bool Pasted = false)
{
    public override string ToString() => Name;
}

public static partial class EnvScanner
{
    [GeneratedRegex(@"(?:^|_)(?:API_?KEY|ACCESS_?KEY|KEY|TOKEN|SECRET|PAT|API_?TOKEN|AUTH_?TOKEN)(?:_\d+)?$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex SecretName();

    public static bool LooksLikeSecret(string name) => SecretName().IsMatch(name) ||
        Providers.All.Any(p => name.Equals(p.EnvVar, StringComparison.OrdinalIgnoreCase));

    public static bool IsSecretName(string name) => Snippets.IsValidName(name) && LooksLikeSecret(name);

    public static List<EnvCandidate> Scan(IEnumerable<ApiEntry> stored) =>
        Candidates(Environment.GetEnvironmentVariables(EnvironmentVariableTarget.User), stored);

    public static List<EnvCandidate> Candidates(IDictionary variables, IEnumerable<ApiEntry> stored) =>
        Review(variables.Cast<DictionaryEntry>()
            .Select(d => (Name: d.Key?.ToString() ?? "", Value: (d.Value?.ToString() ?? "").Trim()))
            .Where(v => v.Value.Length >= 8 && IsSecretName(v.Name) && Snippets.IsKey(v.Value))
            .OrderBy(v => v.Name, StringComparer.OrdinalIgnoreCase), stored, pasted: false)
            .OrderBy(c => c.AlreadyStored).ToList();

    public static List<EnvCandidate> Review(IEnumerable<(string Name, string Value)> values,
        IEnumerable<ApiEntry> stored, bool pasted)
    {
        var storedKeys = stored.Select(e => e.Key.Trim()).ToHashSet(StringComparer.Ordinal);
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var result = new List<EnvCandidate>();
        foreach (var (name, value) in values)
        {
            if (!seen.Add(value)) continue;
            var byName = Providers.GuessFromEnvVar(name);
            var byKey = Providers.GuessFromKey(value);
            var conflict = byKey != null && byName != null && byKey != byName;
            var guess = conflict ? null : byKey ?? byName;
            result.Add(new EnvCandidate(name, value, guess, storedKeys.Contains(value), conflict, pasted));
        }
        return result;
    }

    public static ApiEntry ToEntry(EnvCandidate c) => new()
    {
        Name = c.Guess?.Name ?? (c.Name.Length > 0 ? c.Name : "未命名"),
        Provider = c.Guess?.Name ?? "",
        Key = c.Value,
        EnvVar = c.Name.Length > 0 ? c.Name : c.Guess?.EnvVar ?? "",
        BaseUrl = c.Guess?.BaseUrl ?? "",
        ConsoleUrl = c.Guess?.ConsoleUrl ?? "",
        Notes = c.Pasted ? "" : "从用户环境变量 " + c.Name + " 导入",
    };
}
