using System.Windows;
using KeyBox.Core;

namespace KeyBox;

public partial class ImportWindow : Window
{
    public sealed class Row(EnvCandidate candidate)
    {
        public EnvCandidate Candidate { get; } = candidate;
        public string Name => Candidate.Name.Length == 0 ? Candidate.Guess?.Name ?? "未命名" : Candidate.Name;
        public string Masked => ApiEntry.Mask(Candidate.Value);
        public bool CanImport => !Candidate.AlreadyStored;
        public bool IsChecked { get; set; } = !candidate.AlreadyStored && !candidate.Conflict && candidate.Guess != null;
        public string Note => Candidate.AlreadyStored ? "已经在密钥匣里了"
            : Candidate.Conflict ? "前缀与变量名冲突。勾选后仅保存 Key 和变量名，请手动确认服务商。"
            : Candidate.Guess is { } p ? "识别为 " + p.Name
            : "未识别服务商，导入后可以再编辑";
    }

    readonly List<Row> rows;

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
        Rows.ItemsSource = rows;
        NoneText.Visibility = rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        ImportButton.IsEnabled = rows.Any(r => r.CanImport);
    }

    public List<EnvCandidate> Selected { get; private set; } = [];

    void ImportClick(object sender, RoutedEventArgs e)
    {
        Selected = rows.Where(r => r.CanImport && r.IsChecked).Select(r => r.Candidate).ToList();
        if (Selected.Count == 0) { Summary.Text = "请先勾选要导入的 Key。"; return; }
        DialogResult = true;
    }
}
