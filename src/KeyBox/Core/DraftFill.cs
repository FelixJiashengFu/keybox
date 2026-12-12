namespace KeyBox.Core;

/// <summary>Tracks which fields belong to a suggestion. A manual edit (even clearing a field)
/// takes ownership until the draft is closed. Never guess a destination from conflicting clues.</summary>
public sealed class DraftFill
{
    readonly ApiEntry draft;
    readonly HashSet<string> manual = [];
    string pastedName = "";
    bool applying;

    public DraftFill(ApiEntry draft)
    {
        this.draft = draft;
        var preset = Providers.Find(draft.Provider);
        if (draft.Provider.Length != 0) manual.Add(nameof(draft.Provider));
        if (draft.Name.Length != 0) manual.Add(nameof(draft.Name));
        if (draft.BaseUrl != (preset?.BaseUrl ?? "")) manual.Add(nameof(draft.BaseUrl));
        if (draft.EnvVar != (preset?.EnvVar ?? "")) manual.Add(nameof(draft.EnvVar));
        if (draft.ConsoleUrl != (preset?.ConsoleUrl ?? "")) manual.Add(nameof(draft.ConsoleUrl));
    }

    public string Hint { get; private set; } = "";
    public bool Conflict { get; private set; }

    public void SetKey(string key, string envName = "")
    {
        pastedName = envName;
        draft.Key = key;
        Refresh();
    }

    public void Changed(string? field)
    {
        if (applying || field is not (nameof(draft.Provider) or nameof(draft.Name) or nameof(draft.BaseUrl)
            or nameof(draft.EnvVar) or nameof(draft.ConsoleUrl))) return;
        manual.Add(field);
        Refresh();
    }

    void Refresh()
    {
        applying = true;
        try
        {
            bool Auto(string field) => !manual.Contains(field);
            var byKey = Providers.GuessFromKey(draft.Key);
            var byEnv = Providers.GuessFromEnvVar(Auto(nameof(draft.EnvVar)) ? pastedName : draft.EnvVar);
            var byUrl = Auto(nameof(draft.BaseUrl)) ? null : Providers.GuessFromBaseUrl(draft.BaseUrl);
            var selected = Auto(nameof(draft.Provider)) ? null : Providers.Find(draft.Provider);
            var clues = new[] { selected, byKey, byEnv, byUrl }.OfType<ProviderPreset>().Distinct().ToArray();
            Conflict = clues.Length > 1;
            var preset = Auto(nameof(draft.Provider)) && !Conflict ? clues.FirstOrDefault() : selected;
            if (Auto(nameof(draft.Provider))) draft.Provider = preset?.Name ?? "";
            if (Auto(nameof(draft.BaseUrl))) draft.BaseUrl = preset?.BaseUrl ?? "";
            if (Auto(nameof(draft.ConsoleUrl))) draft.ConsoleUrl = preset?.ConsoleUrl ?? "";
            if (Auto(nameof(draft.EnvVar))) draft.EnvVar = pastedName.Length > 0 ? pastedName : preset?.EnvVar ?? "";
            if (Auto(nameof(draft.Name))) draft.Name = preset?.Name ?? pastedName;
            Hint = Conflict
                ? "识别信息不一致（" + string.Join("、", clues.Select(p => p.Name)) + "）。请核对服务商和地址。"
                : preset is not null ? $"已匹配 {preset.Name}，手动修改的字段会保留。"
                : pastedName.Length > 0 ? "已提取变量名和 Key。请核对服务商。"
                : draft.Key.Length > 0 && draft.Provider.Length == 0 ? "无法确定服务商。可选择服务商或填写变量名、官方 Base URL。" : "";
        }
        finally { applying = false; }
    }
}
