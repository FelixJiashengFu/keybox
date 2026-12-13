using System.Diagnostics;
using KeyBox.Core;

static class SmartFillChecks
{
    public static void Run(Action<string, bool> check)
    {
        static EnvCandidate? Parse(string input) => SmartPaste.Parse(input, []).Candidates.SingleOrDefault();
        const string key = "sk-ant-fake-for-tests";
        check("raw API key and base64 padding", Parse(key)?.Value == key && Parse("aBcdEFG==")?.Value == "aBcdEFG==");
        check("header extraction", new[] { "Authorization: Bearer ", "Bearer ", "X-Api-Key:\t", "x-goog-api-key: ", "api-key:" }
            .All(p => Parse(p + key)?.Value == key));
        check("dotenv, Bash, PowerShell, JSON extraction", new[]
        {
            "\uFEFFANTHROPIC_API_KEY=" + key, " export ANTHROPIC_API_KEY='" + key + "' # test",
            "$env:ANTHROPIC_API_KEY = \"" + key + "\"", "{\"ANTHROPIC_API_KEY\":\"" + key + "\"}"
        }.All(line => Parse(line) is { Name: "ANTHROPIC_API_KEY", Guess.Name: "Anthropic", Value: key }));
        check("do not guess on prefix/name conflict", Parse("OPENAI_API_KEY=" + key) is { Conflict: true, Guess: null });
        check("no interpolation, commands, placeholders or redirected bases", new[]
        {
            "A_KEY=$(id)", "A_KEY=$OTHER", "A_KEY='abc';foo", "A_KEY=abc && foo", "A_KEY=#",
            "A_KEY=\"aa\"foo", "PATH=/bin", "A_KEY=", "A_KEY=[redacted]", "A_KEY=abc def",
            "BASE_URL=https://test.invalid", "Bearer abc def", "A_TOKEN=abc\u0001", "export A_TOKEN=ab\\cd",
            "bad-name_KEY=hello", "A_KEY=****", "a\u202Ebc", "{\"A_KEY\":12}", "{\"K_KEY\":\"a\\nb\"}"
        }.All(s => Parse(s) == null));
        check("reject empty assignments, duplicate JSON properties and malformed Unicode", new[]
        {
            "A_KEY==", "PATH=", """{"A_KEY":"\udfff"}""", """{"\udfff":"x"}""", """{"A_KEY":"x","A_KEY":"y"}"""
        }.All(s => SmartPaste.Parse(s, []).Error != null));
        var batch = SmartPaste.Parse("# ignore\r\nA_TOKEN=" + key + "\nB_KEY=" + key +
            "\nPATH=unused\nGITHUB_TOKEN=ghp_example", [new ApiEntry { Key = key }]);
        check("masked review dedupes by exact value and recognizes saved secrets", batch.Candidates.Count == 2 &&
            batch.Repeated == 1 && batch.Skipped == 1 && batch.Candidates.Count(c => c.AlreadyStored) == 1 &&
            !batch.Candidates[0].ToString().Contains(key));
        check("batch limits and malformed JSON", new[] { new string('x', SmartPaste.MaxBytes + 1),
            new string('x', 16385), string.Concat(Enumerable.Repeat("X_TOKEN=foo\n", 501)), "{\"bad\"}" }
            .All(text => SmartPaste.Parse(text, []).Error != null));
        check("only literal secret variables offered", Providers.All.All(p => EnvScanner.IsSecretName(p.EnvVar)) &&
            new[] { "PATH", "SHELL", "NODE_OPTIONS", "IMG_KEY;cmd", "MY_TOKEN_SIZE", "MY_SECRET_URL" }
                .All(n => !EnvScanner.IsSecretName(n)));
        check("each preset round-trips four literal forms into its expected target", Providers.All.All(p =>
        {
            const string value = "synthetic-example";
            string[] forms = [
                Snippets.Bash(p.EnvVar, value), Snippets.PowerShell(p.EnvVar, value), Snippets.DotEnv(p.EnvVar, value),
                System.Text.Json.JsonSerializer.Serialize(new Dictionary<string, string> { [p.EnvVar] = value })
            ];
            return forms.All(source =>
            {
                if (Parse(source) is not { } item || item.Guess != p || item.Value != value) return false;
                var entry = new ApiEntry();
                new DraftFill(entry).SetKey(item.Value, item.Name);
                return entry.Provider == p.Name && entry.Name == p.Name && entry.EnvVar == p.EnvVar
                    && entry.BaseUrl == p.BaseUrl && entry.ConsoleUrl == p.ConsoleUrl &&
                    (p.Test != TestKind.None) == KeyTester.CanTest(entry) && KeyTester.ConfirmationTarget(entry) == null;
            });
        }));
        check("snippets reject control codes, invalid names and unsafe substitution", new Action[]
        {
            () => Snippets.PowerShell("X;run", "abc"), () => Snippets.Bash("X", "a\nb"),
            () => Snippets.PowerShell("X", "word\u2019"), () => Snippets.Cmd("X", "%X%"),
            () => Snippets.DotEnv("X", "$(x)"), () => Snippets.TemporaryShell("PATH", key)
        }.All(Rejected));

        var draft = new ApiEntry();
        var fill = new DraftFill(draft);
        draft.PropertyChanged += (_, e) => fill.Changed(e.PropertyName);
        fill.SetKey(key);
        check("prefix generates a named draft", draft.Name == "Anthropic" && draft.EnvVar == "ANTHROPIC_API_KEY" && draft.BaseUrl == "https://api.anthropic.com");
        draft.Name = "My account";
        draft.ConsoleUrl = "https://my.example";
        fill.SetKey("ghp_example");
        check("replacing key updates automatic fields, preserving edits", draft.Name == "My account" &&
            draft.ConsoleUrl == "https://my.example" && draft.Provider == "GitHub" && draft.EnvVar == "GITHUB_TOKEN");
        fill.SetKey("opaque");
        check("stale defaults removed", draft.Provider == "" && draft.EnvVar == "" && draft.BaseUrl == "");
        fill.SetKey(key, "OPENAI_API_KEY");
        check("conflicting clues do not autofill a host", fill.Conflict && draft.Provider == "" && draft.BaseUrl == "");
        fill.SetKey("opaque", "DEEPSEEK_API_KEY");
        check("variable-only inference", !fill.Conflict && draft.Provider == "DeepSeek");
        draft.BaseUrl = "https://api.openai.com/v1";
        check("host conflicts preserved and surfaced", fill.Conflict && draft.Provider == "" && draft.BaseUrl == "https://api.openai.com/v1");
        fill.SetKey("opaque");
        check("official host inference", !fill.Conflict && draft.Provider == "OpenAI");
        draft.Provider = "Custom";
        draft.EnvVar = "LOCAL_TOKEN";
        fill.SetKey(key);
        check("manual choices survive a paste", draft.Provider == "Custom" && draft.EnvVar == "LOCAL_TOKEN");

        var start = Snippets.TemporaryShell("KEYBOX_TEST_TOKEN", key);
        check("temporary terminal uses fixed arguments and child-only environment", !start.UseShellExecute &&
            start.Arguments.Length == 0 && start.ArgumentList.SequenceEqual(["-NoLogo", "-NoProfile"]) &&
            start.Environment["KEYBOX_TEST_TOKEN"] == key && System.IO.Path.IsPathFullyQualified(start.FileName));
        // Verify the process actually receives the variable. No value is printed, copied or put on the command line.
        start.CreateNoWindow = true;
        start.ArgumentList.Add("-Command");
        start.ArgumentList.Add("if ($env:KEYBOX_TEST_TOKEN.Length -eq 21) { exit 0 } else { exit 1 }");
        using var child = Process.Start(start)!;
        check("temporary terminal receives a synthetic value", child.WaitForExit(10000) && child.ExitCode == 0);
    }

    static bool Rejected(Action work)
    {
        try { work(); return false; }
        catch (ArgumentException) { return true; }
    }
}
