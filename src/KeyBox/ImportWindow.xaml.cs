using System.ComponentModel;
using System.Windows;
using KeyBox.Core;

namespace KeyBox;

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
    bool updatingSelection;

    public ImportWindow(List<EnvCandidate> candidates, SmartPaste? paste = null)
    {
        InitializeComponent();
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
        NoneText.Visibility = rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        UpdateSelectionState();
    }

    public List<EnvCandidate> Selected { get; private set; } = [];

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
            UpdateSelectionState();
    }

    void ApplyBatchSelection(Action<IEnumerable<Row>> action)
    {
        updatingSelection = true;
        try { action(rows); }
        finally { updatingSelection = false; }
        UpdateSelectionState();
    }

    void UpdateSelectionState()
    {
        var importable = rows.Count(r => r.CanImport);
        var selected = rows.Count(r => r.CanImport && r.IsChecked);
        TriageBar.Visibility = importable > 0 ? Visibility.Visible : Visibility.Collapsed;
        SelectionSummary.Text = $"已选 {selected} / {importable} 项可导入";
        ImportButton.Content = $"导入所选（{selected}）";
        ImportButton.IsEnabled = selected > 0;
    }

    void SelectAllClick(object sender, RoutedEventArgs e) => ApplyBatchSelection(SelectAll);
    void DeselectAllClick(object sender, RoutedEventArgs e) => ApplyBatchSelection(DeselectAll);
    void SelectRecognizedClick(object sender, RoutedEventArgs e) => ApplyBatchSelection(SelectRecognizedOnly);

    void ImportClick(object sender, RoutedEventArgs e)
    {
        Selected = rows.Where(r => r.CanImport && r.IsChecked).Select(r => r.Candidate).ToList();
        if (Selected.Count == 0) return;
        DialogResult = true;
    }
}
