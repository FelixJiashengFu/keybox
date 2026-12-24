using System.ComponentModel;
using System.Windows;
using KeyBox.Core;

namespace KeyBox;

public readonly record struct ImportSaveResult(bool Succeeded, bool Aborted, string? ErrorMessage)
{
    public static ImportSaveResult Ok => new(true, false, null);
    public static ImportSaveResult Abort => new(false, true, null);
    public static ImportSaveResult Fail(string message) => new(false, false, message);
}

public partial class ImportWindow : Window
{
    public sealed class Row(EnvCandidate candidate) : INotifyPropertyChanged
    {
        bool isChecked = !candidate.AlreadyStored && !candidate.Conflict && candidate.Guess != null;

        public event PropertyChangedEventHandler? PropertyChanged;

        public EnvCandidate Candidate { get; } = candidate;
        public string Name => Candidate.Name.Length == 0 ? Candidate.Guess?.Name ?? "未命名" : Candidate.Name;
        public string Masked => ApiEntry.Mask(Candidate.Value);
        public bool CanImport => !Candidate.AlreadyStored;
        public bool IsConflict => !Candidate.AlreadyStored && Candidate.Conflict;
        public bool IsDefaultSelected => CanImport && !Candidate.Conflict && Candidate.Guess != null;

        public bool IsChecked
        {
            get => isChecked;
            set
            {
                var next = CanImport && value;
                if (isChecked == next) return;
                isChecked = next;
                PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(IsChecked)));
            }
        }

        string SourceLabel => Candidate.Pasted ? "来自 剪贴板" : "来自 用户环境变量";

        public string Note => SourceLabel + " · " + (Candidate.AlreadyStored ? "已经在密钥匣里了"
            : Candidate.Conflict ? "前缀与变量名冲突。勾选后仅保存 Key 和变量名，请手动确认服务商。"
            : Candidate.Guess is { } p ? "识别为 " + p.Name
            : "未识别服务商，导入后可以再编辑");
    }

    readonly List<Row> rows;
    readonly Func<List<EnvCandidate>, Task<ImportSaveResult>>? persistAsync;
    bool updatingSelection;
    bool isSaving;
    bool allowClose;

    public ImportWindow(List<EnvCandidate> candidates, SmartPaste? paste = null, Func<List<EnvCandidate>, Task<ImportSaveResult>>? persistAsync = null)
    {
        InitializeComponent();
        this.persistAsync = persistAsync;
        if (paste != null)
        {
            Title = Heading.Text = "智能粘贴 · 导入预览";
            Summary.Text = $"识别出 {candidates.Count} 个不同的 Key，合并重复 {paste.Repeated} 项，跳过 {paste.Skipped} 项。"
                + "请核对后导入。未识别或有冲突的条目需手动勾选。";
        }
        rows = candidates.Select(c => new Row(c)).ToList();
        foreach (var row in rows)
            row.PropertyChanged += RowPropertyChanged;
        Rows.ItemsSource = rows;
        RowsScroll.Visibility = rows.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        EmptyStatePanel.Visibility = rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        UpdateSelectionState();
    }

    public List<EnvCandidate> Selected { get; private set; } = [];
    public bool RequestedManualAdd { get; private set; }

    public void ForceClose()
    {
        allowClose = true;
        Close();
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        if (isSaving && !allowClose)
            e.Cancel = true;
        base.OnClosing(e);
    }

    public static void SelectAll(IEnumerable<Row> targetRows)
    {
        foreach (var row in targetRows)
            row.IsChecked = row.CanImport;
    }

    public static void DeselectAll(IEnumerable<Row> targetRows)
    {
        foreach (var row in targetRows)
            row.IsChecked = false;
    }

    public static void SelectRecognizedOnly(IEnumerable<Row> targetRows)
    {
        foreach (var row in targetRows)
            row.IsChecked = row.IsDefaultSelected;
    }

    void RowPropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (!updatingSelection && e.PropertyName == nameof(Row.IsChecked))
        {
            ShowImportError(null);
            UpdateSelectionState();
        }
    }

    void ApplyBatchSelection(Action<IEnumerable<Row>> action)
    {
        if (isSaving) return;
        ShowImportError(null);
        updatingSelection = true;
        try { action(rows); }
        finally { updatingSelection = false; }
        UpdateSelectionState();
    }

    void ShowImportError(string? message)
    {
        ImportErrorText.Text = message ?? "";
        ImportErrorBanner.Visibility = string.IsNullOrEmpty(message) ? Visibility.Collapsed : Visibility.Visible;
    }

    void SetSaving(bool saving)
    {
        isSaving = saving;
        SavingPanel.Visibility = saving ? Visibility.Visible : Visibility.Collapsed;
        TriageBar.IsEnabled = !saving;
        Rows.IsEnabled = !saving;
        EmptyAddButton.IsEnabled = !saving;
        CancelButton.IsEnabled = !saving;
        UpdateSelectionState();
    }

    void UpdateSelectionState()
    {
        var importable = rows.Count(r => r.CanImport);
        var selected = rows.Count(r => r.CanImport && r.IsChecked);
        TriageBar.Visibility = importable > 0 ? Visibility.Visible : Visibility.Collapsed;
        SelectionSummary.Text = $"已选 {selected} / {importable} 项可导入";
        ImportButton.Content = isSaving ? "正在保存…" : $"导入所选（{selected}）";
        ImportButton.IsEnabled = !isSaving && selected > 0;
    }

    void SelectAllClick(object sender, RoutedEventArgs e) => ApplyBatchSelection(SelectAll);
    void DeselectAllClick(object sender, RoutedEventArgs e) => ApplyBatchSelection(DeselectAll);
    void SelectRecognizedClick(object sender, RoutedEventArgs e) => ApplyBatchSelection(SelectRecognizedOnly);

    void AddManualClick(object sender, RoutedEventArgs e)
    {
        if (isSaving) return;
        RequestedManualAdd = true;
        allowClose = true;
        DialogResult = false;
    }

    async void ImportClick(object sender, RoutedEventArgs e)
    {
        if (isSaving) return;
        Selected = rows.Where(r => r.CanImport && r.IsChecked).Select(r => r.Candidate).ToList();
        if (Selected.Count == 0) return;
        if (persistAsync is null)
        {
            allowClose = true;
            DialogResult = true;
            return;
        }
        ShowImportError(null);
        SetSaving(true);
        try
        {
            var result = await persistAsync(Selected);
            if (allowClose || !IsLoaded) return;
            if (result.Aborted) return;
            if (result.Succeeded)
            {
                allowClose = true;
                DialogResult = true;
                return;
            }
            ShowImportError(result.ErrorMessage ?? "保存失败：无法写入密钥库，您的勾选已保留，请检查磁盘空间、文件权限及 16 MiB 大小限制后重试。");
        }
        finally
        {
            if (!allowClose && IsLoaded)
                SetSaving(false);
        }
    }
}
