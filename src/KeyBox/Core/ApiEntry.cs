using System.ComponentModel;
using System.Globalization;
using System.Runtime.CompilerServices;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace KeyBox.Core;

public enum EntryFilter { All, Pinned, Testable, Stale, MissingEnvVar }

public static class EntryFilterInfo
{
    public static string Label(EntryFilter filter) => filter switch
    {
        EntryFilter.Pinned => "置顶",
        EntryFilter.Testable => "可测",
        EntryFilter.Stale => "待轮换",
        EntryFilter.MissingEnvVar => "缺变量名",
        _ => "全部",
    };

    public static bool IsFiltered(string query, EntryFilter filter) =>
        filter != EntryFilter.All || !string.IsNullOrWhiteSpace(query);

    public static string SidebarEmptyHint(int totalEntries, string query, EntryFilter filter)
    {
        if (totalEntries == 0) return "保存的 Key 会列在这里";
        bool hasQuery = !string.IsNullOrWhiteSpace(query);
        if (filter == EntryFilter.All) return hasQuery ? "没有匹配的 Key" : "当前筛选下没有 Key";
        return hasQuery ? $"「{Label(filter)}」筛选下没有匹配的 Key" : $"「{Label(filter)}」筛选下没有 Key";
    }

    public static string DetailEmptyDescription(int totalEntries, int visibleEntries, string query, EntryFilter filter)
    {
        if (totalEntries == 0)
            return "可以手动新增、按 Ctrl+Shift+V 智能粘贴，或从环境变量导入，确认后保存到本机加密库。";
        if (visibleEntries > 0)
            return "在左边选一个，或者换个搜索词。";
        bool hasQuery = !string.IsNullOrWhiteSpace(query);
        if (filter == EntryFilter.All)
            return hasQuery ? "当前搜索没有匹配的 Key，可以换个搜索词或重置筛选。" : "在左边选一个，或者换个搜索词。";
        return hasQuery
            ? $"当前「{Label(filter)}」筛选与搜索隐藏了全部 Key，可重置筛选查看全部。"
            : $"当前「{Label(filter)}」筛选隐藏了全部 Key，可重置筛选查看全部。";
    }
}

public sealed record VaultStats(int Total, int Pinned, int Testable, int MissingEnvVar, int Stale)
{
    public const int StaleDaysThreshold = 180;

    // The two sidebar badges don't need the full settings summary or endpoint eligibility.
    public static (int Stale, int MissingEnvVar) SidebarCounts(IEnumerable<ApiEntry> entries, DateTime now)
    {
        int stale = 0, missing = 0;
        foreach (var entry in entries)
        {
            if (entry.IsStale(now)) stale++;
            if (entry.IsMissingEnvVar) missing++;
        }
        return (stale, missing);
    }

    public static VaultStats Compute(IEnumerable<ApiEntry> entries, DateTime now)
    {
        int total = 0, pinned = 0, testable = 0, missingEnv = 0, stale = 0;
        foreach (var entry in entries)
        {
            total++;
            if (entry.Pinned) pinned++;
            if (KeyTester.CanTest(entry)) testable++;
            if (entry.IsMissingEnvVar) missingEnv++;
            if (entry.IsStale(now)) stale++;
        }
        return new VaultStats(total, pinned, testable, missingEnv, stale);
    }

    public string SummaryText => Total == 0
        ? "暂无条目"
        : $"共 {Total} 个 · 置顶 {Pinned} · 可测 {Testable} · 未填变量名 {MissingEnvVar} · 超 {StaleDaysThreshold} 天未轮换 {Stale}";
}

public sealed partial class ApiEntry : INotifyPropertyChanged, IJsonOnDeserialized
{
    string name = "", provider = "", key = "", baseUrl = "", envVar = "", consoleUrl = "", notes = "";
    DateTime updated = DateTime.Now;
    bool updatedAssigned;
    DateTime? secretRotatedAt;
    DateTime? lastCopied;
    bool pinned;

    public string Id { get; set; } = Guid.NewGuid().ToString("N");
    public string Name { get => name; set { if (Set(ref name, value)) Raise(nameof(Initial), nameof(DisplayName)); } }
    public string Provider { get => provider; set { if (Set(ref provider, value)) Raise(nameof(Subtitle), nameof(Color), nameof(Initial), nameof(DisplayName)); } }
    public string Key { get => key; set { if (Set(ref key, value)) Raise(nameof(MaskedKey)); } }
    public string BaseUrl { get => baseUrl; set => Set(ref baseUrl, value); }
    public string EnvVar { get => envVar; set { if (Set(ref envVar, value)) Raise(nameof(Subtitle), nameof(IsMissingEnvVar)); } }
    public string ConsoleUrl { get => consoleUrl; set => Set(ref consoleUrl, value); }
    public string Notes { get => notes; set => Set(ref notes, value); }
    public DateTime Created { get; set; } = DateTime.Now;
    public DateTime Updated
    {
        get => updated;
        set { updated = value; updatedAssigned = true; Raise(nameof(Updated), nameof(EffectiveSecretRotatedAt), nameof(IsCurrentlyStale), nameof(StaleTooltip)); }
    }
    public DateTime? SecretRotatedAt
    {
        get => secretRotatedAt;
        set { if (Set(ref secretRotatedAt, value)) Raise(nameof(EffectiveSecretRotatedAt), nameof(IsCurrentlyStale), nameof(StaleTooltip)); }
    }
    public DateTime? LastCopied { get => lastCopied; set { if (Set(ref lastCopied, value)) Raise(nameof(LastCopiedText)); } }
    // Only written when true so existing vaults (and the Mac app) see the same shape until a key is pinned.
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
    public bool Pinned { get => pinned; set { if (Set(ref pinned, value)) Raise(nameof(PinLabel), nameof(PinGlyph), nameof(PinTip)); } }

    void IJsonOnDeserialized.OnDeserialized()
    {
        if (!updatedAssigned) updated = Created;
    }

    [JsonIgnore] public DateTime EffectiveSecretRotatedAt => SecretRotatedAt ?? (updatedAssigned && Updated != default ? Updated : Created);
    [JsonIgnore] public bool IsCurrentlyStale => IsStale(DateTime.Now);
    [JsonIgnore] public string StaleTooltip => $"密钥已 {SecretAgeDays(DateTime.Now)} 天未轮换，建议检查轮换";
    [JsonIgnore] public bool IsMissingEnvVar => string.IsNullOrWhiteSpace(EnvVar);

    public int SecretAgeDays(DateTime now) => CalendarDays(EffectiveSecretRotatedAt, now);
    public bool IsStale(DateTime now) => SecretAgeDays(now) >= VaultStats.StaleDaysThreshold;

    /// <summary>A vault written on a Mac set to UTC stores "Z" times, which .NET reads as UTC instead of local.</summary>
    public static DateTime LocalTime(DateTime time) => time.Kind == DateTimeKind.Utc ? time.ToLocalTime() : time;

    /// <summary>Counts days the way people do: last night is one day ago this morning, even if only hours passed.</summary>
    static int CalendarDays(DateTime from, DateTime now) => Math.Max(0, (LocalTime(now).Date - LocalTime(from).Date).Days);

    [JsonIgnore] public string DisplayName => Name.Trim().Length > 0 ? Name.Trim() : Provider.Trim().Length > 0 ? Provider.Trim() : "未命名";
    [JsonIgnore] public string Initial => DisplayName.Substring(0, char.IsSurrogate(DisplayName[0]) ? 2 : 1).ToUpperInvariant();
    [JsonIgnore] public string Subtitle => string.Join(" · ", new[] { Provider.Trim(), EnvVar.Trim() }.Where(s => s.Length > 0));
    [JsonIgnore] public string Color => Providers.ColorFor(Provider, DisplayName);
    [JsonIgnore] public string MaskedKey => Mask(Key);
    [JsonIgnore] public string LastCopiedText => LastCopied is { } t ? FormatTime(t) : "从未";
    [JsonIgnore] public string PinLabel => Pinned ? "取消置顶" : "置顶";
    [JsonIgnore] public string PinGlyph => Pinned ? "\uE77A" : "\uE718";
    [JsonIgnore] public string PinTip => Pinned ? "取消置顶，回到普通排序" : "置顶，排在列表最前面";

    public static string FormatTime(DateTime time) => LocalTime(time).ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);

    public static string Mask(string secret)
    {
        secret = secret.Trim();
        if (secret.Length == 0) return "（空）";
        if (secret.Length <= 12) return new string('•', 10);
        int shown = secret.Length < 20 ? 2 : 4; // never give away half of a shorter key
        return secret[..shown] + new string('•', 12) + secret[^shown..];
    }

    public ApiEntry Clone()
    {
        var copy = new ApiEntry();
        copy.CopyFrom(this);
        copy.Id = Id;
        copy.Created = Created;
        copy.updated = updated;
        copy.updatedAssigned = updatedAssigned;
        copy.SecretRotatedAt = SecretRotatedAt;
        copy.LastCopied = LastCopied;
        copy.Pinned = Pinned;
        return copy;
    }

    /// <summary>Copies the user-editable fields.</summary>
    public void CopyFrom(ApiEntry other)
    {
        Name = other.Name.Trim();
        Provider = other.Provider.Trim();
        Key = other.Key.Trim();
        BaseUrl = other.BaseUrl.Trim();
        EnvVar = other.EnvVar.Trim();
        ConsoleUrl = other.ConsoleUrl.Trim();
        Notes = other.Notes.TrimEnd();
    }

    /// <summary>
    /// Applies a validated draft to create a new entry or update an existing one.
    /// Sets <see cref="SecretRotatedAt"/> on new entries and on edits only when the trimmed Key changes;
    /// metadata-only edits preserve the effective rotation timestamp so stale status is not reset.
    /// </summary>
    public static ApiEntry ApplyEdit(ApiEntry? existing, ApiEntry draft, DateTime now)
    {
        var saved = existing is null ? draft.Clone() : existing.Clone();
        if (existing is not null) saved.CopyFrom(draft);
        if (saved.Name.Trim().Length == 0) saved.Name = saved.DisplayName;
        if (existing is null)
        {
            saved.Created = now;
            saved.Updated = now;
            saved.SecretRotatedAt = now;
        }
        else
        {
            bool keyChanged = !string.Equals(existing.Key.Trim(), draft.Key.Trim(), StringComparison.Ordinal);
            var preservedRotation = existing.EffectiveSecretRotatedAt;
            saved.Updated = now;
            saved.SecretRotatedAt = keyChanged ? now : preservedRotation;
        }
        return saved;
    }

    /// <summary>Compares the trimmed user-editable fields against another entry snapshot.</summary>
    public bool HasSameEditableFields(ApiEntry other) =>
        string.Equals(Name.Trim(), other.Name.Trim(), StringComparison.Ordinal)
        && string.Equals(Provider.Trim(), other.Provider.Trim(), StringComparison.Ordinal)
        && string.Equals(Key.Trim(), other.Key.Trim(), StringComparison.Ordinal)
        && string.Equals(BaseUrl.Trim(), other.BaseUrl.Trim(), StringComparison.Ordinal)
        && string.Equals(EnvVar.Trim(), other.EnvVar.Trim(), StringComparison.Ordinal)
        && string.Equals(ConsoleUrl.Trim(), other.ConsoleUrl.Trim(), StringComparison.Ordinal)
        && string.Equals(Notes.TrimEnd(), other.Notes.TrimEnd(), StringComparison.Ordinal);

    [GeneratedRegex(@" 副本(?: [0-9]+)?$", RegexOptions.CultureInvariant)]
    private static partial Regex CopySuffix();

    /// <summary>"X" → "X 副本" → "X 副本 2", instead of stacking suffixes when a copy is copied.</summary>
    static string NextCopyName(string name, IEnumerable<string> takenNames)
    {
        var stem = CopySuffix().Replace(name, "");
        var taken = takenNames.ToHashSet(StringComparer.OrdinalIgnoreCase);
        var candidate = stem + " 副本";
        for (int n = 2; taken.Contains(candidate); n++) candidate = $"{stem} 副本 {n}";
        return candidate;
    }

    /// <summary>Creates a fresh unsaved draft carrying this entry's non-secret configuration (key cleared).</summary>
    public ApiEntry CreateDuplicateDraft(IEnumerable<string>? takenNames = null) => new()
    {
        Name = NextCopyName(DisplayName, takenNames ?? []),
        Provider = Provider,
        Key = "",
        BaseUrl = BaseUrl,
        EnvVar = EnvVar,
        ConsoleUrl = ConsoleUrl,
        Notes = Notes,
    };

    /// <summary>Formats a concise Chinese relative age with a rotation reminder past 180 days.</summary>
    public static string FormatRelativeAge(DateTime updated, DateTime now)
    {
        int days = CalendarDays(updated, now);
        if (days == 0) return "今天";
        if (days == 1) return "昨天";
        if (days < 30) return $"{days} 天前";
        if (days < VaultStats.StaleDaysThreshold) return $"{days / 30} 个月前";
        return $"{days} 天前 · 建议检查轮换";
    }

    public static string FormatRelativeAge(ApiEntry entry, DateTime now) =>
        FormatRelativeAge(entry.EffectiveSecretRotatedAt, now);

    // Split once per edit, including the full-width space a Chinese IME types.
    public static string[] SearchTerms(string query) => string.IsNullOrWhiteSpace(query)
        ? [] : query.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);

    public bool Matches(string query, EntryFilter filter = EntryFilter.All, DateTime? now = null) =>
        MatchesTerms(SearchTerms(query), filter, now);

    public bool Matches(string query) => MatchesTerms(SearchTerms(query));

    public bool MatchesTerms(ReadOnlySpan<string> terms, EntryFilter filter = EntryFilter.All, DateTime? now = null)
    {
        if (filter == EntryFilter.Pinned && !Pinned) return false;
        if (filter == EntryFilter.Stale && !IsStale(now ?? DateTime.Now)) return false;
        if (filter == EntryFilter.MissingEnvVar && !IsMissingEnvVar) return false;
        foreach (var term in terms)
        {
            bool hit = Name.Contains(term, StringComparison.OrdinalIgnoreCase)
                || Provider.Contains(term, StringComparison.OrdinalIgnoreCase)
                || EnvVar.Contains(term, StringComparison.OrdinalIgnoreCase)
                || BaseUrl.Contains(term, StringComparison.OrdinalIgnoreCase)
                || Notes.Contains(term, StringComparison.OrdinalIgnoreCase);
            if (!hit) return false;
        }
        return filter != EntryFilter.Testable || KeyTester.CanTest(this);
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    bool Set<T>(ref T field, T value, [CallerMemberName] string property = "")
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return false;
        field = value;
        Raise(property);
        return true;
    }

    void Raise(params string[] names)
    {
        foreach (var n in names) PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(n));
    }
}
