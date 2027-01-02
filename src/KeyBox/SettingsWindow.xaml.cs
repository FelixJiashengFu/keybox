using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Security.Cryptography;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using KeyBox.Core;
using Microsoft.Win32;

namespace KeyBox;

public partial class SettingsWindow : Window
{
    readonly DataPaths paths;
    readonly AppSettings settings;
    readonly Vault vault;
    readonly Action? onVaultChanged;
    readonly Action<EntryFilter>? onSelectFilter;
    readonly RevealableSecretField currentField;
    readonly RevealableSecretField newField;
    readonly RevealableSecretField repeatField;
    bool loading = true;
    bool changingPassword;
    bool exportingBackup;
    bool restoringBackup;
    bool allowClose;

    bool IsBusy => changingPassword || exportingBackup || restoringBackup;

    public SettingsWindow(DataPaths paths, AppSettings settings, Vault vault, Action? onVaultChanged = null, Action<EntryFilter>? onSelectFilter = null)
    {
        InitializeComponent();
        currentField = new(CurrentBox, CurrentPlainBox, CurrentRevealButton, CurrentRevealGlyph, secretLabel: "当前主密码");
        newField = new(NewBox, NewPlainBox, NewRevealButton, NewRevealGlyph, _ => UpdatePasswordCues(), secretLabel: "新主密码");
        repeatField = new(RepeatBox, RepeatPlainBox, RepeatRevealButton, RepeatRevealGlyph, _ => UpdatePasswordCues(), secretLabel: "确认新主密码");
        this.paths = paths;
        this.settings = settings;
        this.vault = vault;
        this.onVaultChanged = onVaultChanged;
        this.onSelectFilter = onSelectFilter;

        SelectByTag(AutoLockBox, settings.AutoLockMinutes, " 分钟");
        SelectByTag(ClipboardBox, settings.ClipboardSeconds, " 秒");
        QuickUnlockCheck.IsChecked = DeviceUnlock.IsEnabled(paths);
        RefreshStats();
        DataPathText.Text = paths.Dir;
        var version = Assembly.GetExecutingAssembly().GetName().Version?.ToString(3);
        AboutText.Text = $"密钥匣 KeyBox {version}\n"
            + $"加密：AES-256-GCM，密钥由主密码经 PBKDF2-HMAC-SHA256（{Vault.DefaultIterations:N0} 次迭代）派生。\n"
            + "密钥库保存在本机。点击测试时会向目标地址发送 Key。修改主密码后，本机自动备份也使用新密码。";
        UpdatePasswordCues();
        loading = false;
        PreviewKeyDown += OnWindowPreviewKeyDown;
        Deactivated += (_, _) => HideSensitiveInputs();
        Closed += (_, _) => ClearPasswordFields();
    }

    public void ForceClose()
    {
        allowClose = true;
        Close();
    }

    // Password rekey and backup operations can't be interrupted halfway. Auto-lock calls ForceClose().
    protected override void OnClosing(CancelEventArgs e)
    {
        if (IsBusy && !allowClose && vault.IsOpen) e.Cancel = true;
        base.OnClosing(e);
    }

    void HideSensitiveInputs()
    {
        if (currentField.IsRevealed) currentField.SetRevealed(false);
        if (newField.IsRevealed) newField.SetRevealed(false);
        if (repeatField.IsRevealed) repeatField.SetRevealed(false);
    }

    void UpdatePasswordCues() =>
        PasswordValidationCues.Update(NewLengthCueText, NewMatchCueText, newField.Value, repeatField.Value);

    void OnWindowPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Escape || Keyboard.Modifiers != ModifierKeys.None) return;
        if (AutoLockBox.IsDropDownOpen || ClipboardBox.IsDropDownOpen || IsBusy) return;
        e.Handled = true;
        Close();
    }

    void RefreshStats()
    {
        var stats = VaultStats.Compute(vault.Data.Entries, DateTime.Now);
        StatsText.Text = "密钥库概览：" + stats.SummaryText;
        MissingEnvFilterButton.Content = $"未填变量名 {stats.MissingEnvVar}";
        MissingEnvFilterButton.IsEnabled = stats.MissingEnvVar > 0 && onSelectFilter is not null;
        StaleFilterButton.Content = $"超 {VaultStats.StaleDaysThreshold} 天未轮换 {stats.Stale}";
        StaleFilterButton.IsEnabled = stats.Stale > 0 && onSelectFilter is not null;
        HygieneFilterPanel.Visibility = stats.Total > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    void UpdateActionStates()
    {
        bool enabled = !IsBusy && vault.IsOpen;
        currentField.SetEnabled(enabled);
        newField.SetEnabled(enabled);
        repeatField.SetEnabled(enabled);
        ChangeButton.IsEnabled = enabled;
        QuickUnlockCheck.IsEnabled = enabled;
        ExportBackupButton.IsEnabled = enabled;
        ImportBackupButton.IsEnabled = enabled;
        ExportBackupButton.Content = exportingBackup ? "正在导出…" : "导出加密备份…";
        DataProgress.Visibility = exportingBackup || restoringBackup ? Visibility.Visible : Visibility.Collapsed;
    }

    // A value edited by hand in settings.json that is not in the list gets its own item.
    static void SelectByTag(ComboBox box, int value, string unit)
    {
        var match = box.Items.Cast<ComboBoxItem>().FirstOrDefault(i => (string)i.Tag == value.ToString());
        if (match is null)
        {
            match = new ComboBoxItem { Content = value + unit, Tag = value.ToString() };
            box.Items.Add(match);
        }
        box.SelectedItem = match;
    }

    static int TagOf(ComboBox box) => int.Parse((string)((ComboBoxItem)box.SelectedItem).Tag);

    void AutoLockChanged(object sender, SelectionChangedEventArgs e) => SavePreferences();
    void ClipboardChanged(object sender, SelectionChangedEventArgs e) => SavePreferences();

    void SavePreferences()
    {
        if (loading) return;
        var candidate = new AppSettings { AutoLockMinutes = TagOf(AutoLockBox), ClipboardSeconds = TagOf(ClipboardBox) };
        try
        {
            candidate.Save(paths.Settings);
            settings.AutoLockMinutes = candidate.AutoLockMinutes;
            settings.ClipboardSeconds = candidate.ClipboardSeconds;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            loading = true;
            SelectByTag(AutoLockBox, settings.AutoLockMinutes, " 分钟");
            SelectByTag(ClipboardBox, settings.ClipboardSeconds, " 秒");
            loading = false;
            MessageBox.Show(this, "设置保存失败，已恢复之前的设置。", "密钥匣", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
    }

    void QuickUnlockChanged(object sender, RoutedEventArgs e)
    {
        if (loading || !vault.IsOpen) return;
        try
        {
            if (QuickUnlockCheck.IsChecked == true) DeviceUnlock.Enable(paths, vault);
            else DeviceUnlock.Disable(paths);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or CryptographicException)
        {
            loading = true;
            QuickUnlockCheck.IsChecked = DeviceUnlock.IsEnabled(paths);
            loading = false;
            MessageBox.Show(this, "未能更改免密解锁。请检查文件权限后重试。", "密钥匣", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
    }

    void PasswordKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter) return;
        e.Handled = true;
        if (!vault.IsOpen || !ChangeButton.IsEnabled) return;
        var active = currentField.Owns(sender) ? PasswordBoxTarget.Current
            : newField.Owns(sender) ? PasswordBoxTarget.New
            : PasswordBoxTarget.Repeat;
        switch (PasswordChangePolicy.NextFocusOrSubmit(active, newField.Value.Length == 0, repeatField.Value.Length == 0))
        {
            case PasswordBoxTarget.New:
                newField.Focus();
                break;
            case PasswordBoxTarget.Repeat:
                repeatField.Focus();
                break;
            default:
                ChangePasswordClick(sender, e);
                break;
        }
    }

    async void ChangePasswordClick(object sender, RoutedEventArgs e)
    {
        if (IsBusy || !ChangeButton.IsEnabled) return;
        if (!vault.IsOpen) { ClearPasswordFields(); return; }
        var current = currentField.Value;
        var next = newField.Value;
        if (next.Length < 8) { Status("新主密码至少 8 位。", false); return; }
        if (next != repeatField.Value) { Status("两次输入的新主密码不一样。", false); return; }
        if (next.Normalize() == current.Normalize()) { Status("新主密码和当前的一样。", false); return; }

        changingPassword = true;
        UpdateActionStates();
        ChangeProgress.Visibility = Visibility.Visible;
        Status("正在修改…", null);
        bool changed = false;
        var outcome = PasswordChangeOutcome.FailedBeforeRekey;
        try
        {
            using var pending = await Task.Run<Vault.PendingKey?>(() => vault.CheckPassword(current) ? Vault.PrepareKey(next) : null);
            if (!IsVisible || !vault.IsOpen) { outcome = PasswordChangeOutcome.VaultLockedOrClosed; return; }
            if (pending is null) { outcome = PasswordChangeOutcome.WrongCurrentPassword; Status("当前主密码不对。", false); return; }
            await vault.RekeyAsync(pending);
            changed = true;
            if (!IsVisible || !vault.IsOpen) { outcome = PasswordChangeOutcome.VaultLockedOrClosed; return; }
            if (QuickUnlockCheck.IsChecked == true) DeviceUnlock.Enable(paths, vault);
            outcome = PasswordChangeOutcome.Succeeded;
            Status("主密码已修改。下次解锁请用新密码。", true);
        }
        catch (InvalidOperationException) when (!IsVisible || !vault.IsOpen)
        {
            outcome = PasswordChangeOutcome.VaultLockedOrClosed;
            return;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException
            or ArgumentException or CryptographicException)
        {
            outcome = changed ? PasswordChangeOutcome.FailedAfterRekey : PasswordChangeOutcome.FailedBeforeRekey;
            Status(changed ? "密码已修改，免密更新失败。请用新密码解锁。" : "修改失败，主文件仍用原密码。", false);
        }
        finally
        {
            ApplyFieldAction(PasswordChangePolicy.DecideFieldAction(outcome));
            ChangeProgress.Visibility = Visibility.Collapsed;
            changingPassword = false;
            UpdateActionStates();
        }
    }

    void ApplyFieldAction(PasswordFieldAction action)
    {
        if (action.ClearCurrent)
        {
            currentField.Clear();
            currentField.SetRevealed(false);
        }
        if (action.ClearNew)
        {
            newField.Clear();
            newField.SetRevealed(false);
        }
        if (action.ClearRepeat)
        {
            repeatField.Clear();
            repeatField.SetRevealed(false);
        }
        UpdatePasswordCues();
        if (action.FocusCurrent && IsVisible) currentField.Focus();
    }

    void ClearPasswordFields()
    {
        currentField.Clear();
        newField.Clear();
        repeatField.Clear();
        HideSensitiveInputs();
        UpdatePasswordCues();
    }

    void Status(string text, bool? ok)
    {
        ChangeStatus.Text = text;
        ChangeStatus.SetResourceReference(ForegroundProperty, ok switch
        {
            true => "SystemFillColorSuccessBrush",
            false => "SystemFillColorCriticalBrush",
            null => "TextFillColorSecondaryBrush",
        });
    }

    void MissingEnvFilterClick(object sender, RoutedEventArgs e)
    {
        onSelectFilter?.Invoke(EntryFilter.MissingEnvVar);
        Close();
    }

    void StaleFilterClick(object sender, RoutedEventArgs e)
    {
        onSelectFilter?.Invoke(EntryFilter.Stale);
        Close();
    }

    void SetDataStatus(string text, bool? ok)
    {
        ExportStatus.Text = text;
        ExportStatus.SetResourceReference(ForegroundProperty, ok switch
        {
            true => "SystemFillColorSuccessBrush",
            false => "SystemFillColorCriticalBrush",
            null => "TextFillColorSecondaryBrush",
        });
        ExportStatus.Visibility = Visibility.Visible;
    }

    async void ExportBackupClick(object sender, RoutedEventArgs e)
    {
        if (IsBusy || !vault.IsOpen) return;
        var dialog = new SaveFileDialog
        {
            Title = "导出加密备份",
            Filter = "KeyBox 加密密钥库 (*.json)|*.json",
            DefaultExt = ".json",
            FileName = $"keybox-backup-{DateTime.Now:yyyyMMdd-HHmmss}.json",
            OverwritePrompt = true,
        };
        if (dialog.ShowDialog(this) != true) return;
        if (IsBusy || !IsVisible || !vault.IsOpen) return;

        exportingBackup = true;
        UpdateActionStates();
        SetDataStatus("正在导出加密备份…", null);
        try
        {
            await vault.ExportEncryptedBackupAsync(dialog.FileName);
            if (!IsVisible || !vault.IsOpen) return;
            SetDataStatus("已导出加密备份：" + dialog.FileName, true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException
            or InvalidOperationException or System.Text.Json.JsonException)
        {
            if (!IsVisible) return;
            SetDataStatus(Vault.DescribeExportError(ex), false);
        }
        finally
        {
            exportingBackup = false;
            if (IsVisible) UpdateActionStates();
        }
    }

    void ImportRestoreBackupClick(object sender, RoutedEventArgs e)
    {
        if (IsBusy || !vault.IsOpen) return;
        var dialog = new OpenFileDialog
        {
            Title = "选择加密备份文件",
            Filter = "KeyBox 加密密钥库 (*.json)|*.json|所有文件 (*.*)|*.*",
            CheckFileExists = true,
        };
        if (dialog.ShowDialog(this) != true) return;
        if (IsBusy || !IsVisible || !vault.IsOpen) return;

        restoringBackup = true;
        UpdateActionStates();
        try
        {
            var restoreDialog = BackupRestoreWindow.ForUnlockedImport(dialog.FileName, vault);
            restoreDialog.Owner = this;
            if (restoreDialog.ShowDialog() != true || restoreDialog.ImportOutcome is not { } outcome) return;
            if (!IsVisible || !vault.IsOpen) return;

            var statusMessage = outcome.SummaryMessage;
            if (outcome.Replaced && outcome.KeyChanged && DeviceUnlock.IsEnabled(paths))
            {
                try
                {
                    DeviceUnlock.Enable(paths, vault);
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or CryptographicException)
                {
                    try { DeviceUnlock.Disable(paths); }
                    catch (Exception disableEx) when (disableEx is IOException or UnauthorizedAccessException) { }
                    loading = true;
                    QuickUnlockCheck.IsChecked = false;
                    loading = false;
                    statusMessage += " 免密解锁更新失败，已自动关闭。";
                }
            }

            RefreshStats();
            if (outcome.Replaced || outcome.AddedCount > 0)
                onVaultChanged?.Invoke();
            SetDataStatus(statusMessage, true);
        }
        finally
        {
            restoringBackup = false;
            if (IsVisible) UpdateActionStates();
        }
    }

    void OpenProjectClick(object sender, RoutedEventArgs e)
    {
        try
        {
            using var browser = Process.Start(new ProcessStartInfo("https://github.com/FelixJiashengFu/keybox") { UseShellExecute = true });
        }
        catch (System.ComponentModel.Win32Exception)
        {
            MessageBox.Show(this, "无法打开 GitHub，请检查默认浏览器。", "密钥匣", MessageBoxButton.OK, MessageBoxImage.Information);
        }
    }

    void OpenFolderClick(object sender, RoutedEventArgs e) =>
        Process.Start(new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"))
        {
            UseShellExecute = false,
            ArgumentList = { paths.Dir },
        });
}
