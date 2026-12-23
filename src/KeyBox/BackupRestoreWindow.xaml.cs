using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using KeyBox.Core;

namespace KeyBox;

public sealed record BackupImportOutcome(bool Replaced, int AddedCount, int SkippedCount, int EntryCount, bool KeyChanged, string SummaryMessage);

public partial class BackupRestoreWindow : Window
{
    readonly string backupFilePath;
    readonly string? targetVaultPath;
    readonly Vault? liveVault;
    readonly bool unlockedMode;
    bool passwordRevealed;
    bool syncingPassword;
    bool busy;
    int failedAttempts;

    public Vault? RestoredVault { get; private set; }
    public BackupImportOutcome? ImportOutcome { get; private set; }

    BackupRestoreWindow(string backupFilePath, string? targetVaultPath, Vault? liveVault, bool replacingExisting)
    {
        InitializeComponent();
        this.backupFilePath = backupFilePath;
        this.targetVaultPath = targetVaultPath;
        this.liveVault = liveVault;
        unlockedMode = liveVault is not null;

        FileNameText.Text = Path.GetFileName(backupFilePath);
        FilePathText.Text = backupFilePath;

        if (unlockedMode)
        {
            Title = "从加密备份导入/恢复";
            HeadingText.Text = "从加密备份导入/恢复";
            SummaryText.Text = "输入该备份文件的主密码。系统会先验证解密，再按所选方式合并或替换当前密钥库。";
            ModePanel.Visibility = Visibility.Visible;
            UpdateModeUi();
        }
        else
        {
            Title = "从加密备份恢复";
            HeadingText.Text = "从加密备份恢复";
            SummaryText.Text = replacingExisting
                ? "输入该备份文件的主密码。验证通过后会将损坏的 vault.json 另存为备份副本，并恢复解锁。"
                : "输入该备份文件的主密码。验证通过后会写入本机 vault.json 并直接解锁。";
            ConfirmButton.Content = "恢复并解锁";
        }

        Closed += (_, _) => ClearPasswordInputs();
        Loaded += (_, _) => Dispatcher.BeginInvoke(() => FocusPasswordInput(selectAll: false), DispatcherPriority.Input);
    }

    public static BackupRestoreWindow ForLockedRestore(string backupFilePath, string targetVaultPath, bool replacingExisting) =>
        new(backupFilePath, targetVaultPath, liveVault: null, replacingExisting);

    public static BackupRestoreWindow ForUnlockedImport(string backupFilePath, Vault liveVault) =>
        new(backupFilePath, targetVaultPath: null, liveVault, replacingExisting: false);

    string CurrentPassword => passwordRevealed ? PasswordPlainBox.Text : PasswordBox.Password;

    void ClearPasswordInputs()
    {
        syncingPassword = true;
        try
        {
            PasswordBox.Clear();
            PasswordPlainBox.Clear();
        }
        finally { syncingPassword = false; }
    }

    void FocusPasswordInput(bool selectAll)
    {
        if (!IsVisible) return;
        if (passwordRevealed)
        {
            if (selectAll) PasswordPlainBox.SelectAll();
            PasswordPlainBox.Focus();
        }
        else
        {
            if (selectAll) PasswordBox.SelectAll();
            PasswordBox.Focus();
        }
    }

    void ToggleRevealClick(object sender, RoutedEventArgs e)
    {
        syncingPassword = true;
        try
        {
            if (!passwordRevealed)
            {
                PasswordPlainBox.Text = PasswordBox.Password;
                PasswordBox.Visibility = Visibility.Collapsed;
                PasswordPlainBox.Visibility = Visibility.Visible;
            }
            else
            {
                PasswordBox.Password = PasswordPlainBox.Text;
                PasswordPlainBox.Clear();
                PasswordPlainBox.Visibility = Visibility.Collapsed;
                PasswordBox.Visibility = Visibility.Visible;
            }
            passwordRevealed = !passwordRevealed;
        }
        finally { syncingPassword = false; }
        RevealGlyph.Text = passwordRevealed ? "\uED1A" : "\uE890";
        RevealButton.ToolTip = passwordRevealed ? "隐藏" : "显示";
        FocusPasswordInput(selectAll: false);
        if (passwordRevealed) PasswordPlainBox.CaretIndex = PasswordPlainBox.Text.Length;
    }

    void PasswordPlainChanged(object sender, TextChangedEventArgs e)
    {
        if (syncingPassword) return;
        syncingPassword = true;
        try { PasswordBox.Password = PasswordPlainBox.Text; }
        finally { syncingPassword = false; }
    }

    void ModeRadioChanged(object sender, RoutedEventArgs e)
    {
        if (!IsLoaded) return;
        UpdateModeUi();
    }

    void UpdateModeUi()
    {
        if (ReplaceRadio.IsChecked == true)
        {
            ModeNoteText.Text = "将用备份中的全部条目替换当前密钥库，并切换到备份文件的主密码。替换前会把当前 vault.json 备存为 vault.json.bak。";
            ConfirmButton.Content = "替换密钥库";
        }
        else
        {
            ModeNoteText.Text = "仅导入当前密钥库中尚未存在的条目；保留现有条目与当前主密码。";
            ConfirmButton.Content = "合并条目";
        }
    }

    void PasswordKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter) return;
        e.Handled = true;
        if (!busy) ConfirmClick(sender, e);
    }

    void SetBusy(bool value, string? actionText = null)
    {
        busy = value;
        ConfirmButton.IsEnabled = CancelButton.IsEnabled = RevealButton.IsEnabled = !value;
        PasswordBox.IsEnabled = PasswordPlainBox.IsEnabled = !value;
        MergeRadio.IsEnabled = ReplaceRadio.IsEnabled = !value;
        BusyProgress.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
        if (actionText is not null)
            ConfirmButton.Content = actionText;
        else if (unlockedMode)
            UpdateModeUi();
        else
            ConfirmButton.Content = "恢复并解锁";
    }

    void ShowError(string message)
    {
        ErrorText.Text = message;
        ErrorText.Visibility = Visibility.Visible;
    }

    async void ConfirmClick(object sender, RoutedEventArgs e)
    {
        if (busy) return;
        var password = CurrentPassword;
        if (password.Length == 0)
        {
            ShowError("请输入该备份文件的主密码。");
            FocusPasswordInput(selectAll: false);
            return;
        }

        ErrorText.Visibility = Visibility.Collapsed;
        bool replaceMode = unlockedMode && ReplaceRadio.IsChecked == true;
        SetBusy(true, unlockedMode ? (replaceMode ? "正在替换…" : "正在合并…") : "正在恢复…");
        try
        {
            if (!unlockedMode)
            {
                var opened = await Task.Run(() => Vault.RestoreFromFile(backupFilePath, targetVaultPath!, password));
                if (!IsVisible) { opened.Close(); return; }
                RestoredVault = opened;
                DialogResult = true;
                return;
            }

            if (liveVault is null || !liveVault.IsOpen)
            {
                ShowError("密钥库已锁定，请先重新解锁。");
                return;
            }

            if (replaceMode)
            {
                var result = await liveVault.ReplaceFromFileAsync(backupFilePath, password);
                if (!IsVisible) return;
                ImportOutcome = new BackupImportOutcome(
                    Replaced: true,
                    AddedCount: 0,
                    SkippedCount: 0,
                    EntryCount: result.EntryCount,
                    KeyChanged: result.KeyChanged,
                    SummaryMessage: $"已从备份替换当前密钥库（共 {result.EntryCount} 个条目），原文件已备存为 vault.json.bak。");
                DialogResult = true;
                return;
            }

            var incomingEntries = await Task.Run(() =>
            {
                var opened = Vault.Open(backupFilePath, password);
                try { return opened.Data.Entries.Select(entry => entry.Clone()).ToList(); }
                finally { opened.Close(); }
            });
            if (!IsVisible || !liveVault.IsOpen) return;

            var merged = Vault.MergeEntries(liveVault.Data.Entries, incomingEntries);
            if (merged.AddedCount == 0)
            {
                var msg = incomingEntries.Count == 0
                    ? "备份中没有需要合并的新条目。"
                    : $"备份中的 {merged.SkippedCount} 个条目均已存在，未做修改。";
                ImportOutcome = new BackupImportOutcome(false, 0, merged.SkippedCount, liveVault.Data.Entries.Count, false, msg);
                DialogResult = true;
                return;
            }

            await liveVault.SaveAsync(merged.Merged, rotateBackup: true);
            if (!IsVisible || !liveVault.IsOpen) return;
            var summary = merged.SkippedCount > 0
                ? $"已从备份合并 {merged.AddedCount} 个条目（跳过 {merged.SkippedCount} 个已存在条目）。"
                : $"已从备份合并 {merged.AddedCount} 个条目。";
            ImportOutcome = new BackupImportOutcome(false, merged.AddedCount, merged.SkippedCount, merged.Merged.Count, false, summary);
            DialogResult = true;
        }
        catch (WrongPasswordException)
        {
            failedAttempts++;
            await Task.Delay(Math.Min(failedAttempts, 6) * 300);
            if (!IsVisible) return;
            ShowError("备份主密码不对，再试一次。");
            FocusPasswordInput(selectAll: true);
        }
        catch (InvalidOperationException)
        {
            if (!IsVisible) return;
            ShowError("密钥库已锁定，请先重新解锁。");
        }
        catch (Exception ex) when (ex is IOException or InvalidDataException or JsonException or FormatException or UnauthorizedAccessException)
        {
            if (!IsVisible) return;
            ShowError(Vault.DescribeOpenError(ex));
        }
        finally
        {
            if (IsVisible) SetBusy(false);
        }
    }
}
