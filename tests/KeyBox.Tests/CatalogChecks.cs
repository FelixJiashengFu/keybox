using KeyBox.Core;

static class CatalogChecks
{
    public static void Run(Action<string, bool> check)
    {
        var all = Providers.All;
        check("catalog names and environment variables are unique", all.Length >= 50
            && all.Select(p => p.Name).Distinct(StringComparer.OrdinalIgnoreCase).Count() == all.Length
            && all.Select(p => p.EnvVar).Distinct(StringComparer.OrdinalIgnoreCase).Count() == all.Length);
        check("all preset names and variables round-trip", all.All(p => Providers.Find(p.Name) == p
            && Snippets.IsValidName(p.EnvVar) && Providers.GuessFromEnvVar(p.EnvVar.ToLowerInvariant()) == p));
        check("all preset prefixes round-trip", all.All(p => p.KeyPrefixes.All(prefix =>
            prefix.Length >= 3 && Providers.GuessFromKey(prefix + "sample") == p)));
        check("HTTPS consoles and exact API hosts", all.All(p =>
            Uri.TryCreate(p.ConsoleUrl, UriKind.Absolute, out var console) && console.Scheme == Uri.UriSchemeHttps
            && (p.BaseUrl == "" ? p.Test == TestKind.None : Providers.GuessFromBaseUrl(p.BaseUrl) == p)));
        check("compound and regional names match before generic names",
            Providers.GuessFromEnvVar("MY_AZURE_OPENAI_KEY")?.Name == "Azure OpenAI"
            && Providers.GuessFromEnvVar("KIMI_INTL_TOKEN")?.BaseUrl == "https://api.moonshot.ai/v1");
        check("unrelated substrings, invalid names and conflicting aliases do not guess",
            new[] { "NOTOPENAI_KEY", "GITHUB_GITLAB_TOKEN", "OPENAI;TOKEN", "SOMETHING_GH_TOKEN" }
                .All(s => Providers.GuessFromEnvVar(s) is null));
        check("HTTPS host is case-insensitive and accepts port 443", Providers.GuessFromBaseUrl("HTTPS://API.OpenAI.Com:443/v1/")?.Name == "OpenAI");
        check("unsafe, ambiguous or lookalike URLs are not inferred", new[]
        {
            "http://api.openai.com", "https://api.openai.com.example", "https://api.openai.com:8443",
            "https://api.openai.com@other.example", "https://other.example@api.openai.com",
            "https://api.openai.com./", "https://api.openai.com?token=sample", "https://api.openai.com/#test",
            "https://api.openai.com\\other.example", "https://api.openai.com/../v1", "https://api.openai.com/%2f",
            "https://api.openаi.com", // Cyrillic 'a'
        }.All(s => Providers.GuessFromBaseUrl(s) is null));
    }
}
