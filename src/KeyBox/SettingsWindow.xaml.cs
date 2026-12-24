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
    readonly Action<EntryFilter>? onSelectFilter;
    bool loading = true;

    public SettingsWindow(DataPaths paths, AppSettings settings, Vault vault, Action<EntryFilter>? onSelectFilter = null)
    {
        InitializeComponent();
        this.paths = paths;
        this.settings = settings;
        this.vault = vault;
        this.onSelectFilter = onSelectFilter;

        SelectByTag(AutoLockBox, settings.AutoLockMinutes, " 分钟");
        SelectByTag(ClipboardBox, settings.ClipboardSeconds, " 秒");
        QuickUnlockCheck.IsChecked = DeviceUnlock.IsEnabled(paths);
        var stats = VaultStats.Compute(vault.Data.Entries, DateTime.Now);
        StatsText.Text = "密钥库概览：" + stats.SummaryText;
        MissingEnvFilterButton.Content = $"未填变量名 {stats.MissingEnvVar}";
        MissingEnvFilterButton.IsEnabled = stats.MissingEnvVar > 0 && onSelectFilter is not null;
        StaleFilterButton.Content = $"超 {VaultStats.StaleDaysThreshold} 天未轮换 {stats.Stale}";
        StaleFilterButton.IsEnabled = stats.Stale > 0 && onSelectFilter is not null;
        HygieneFilterPanel.Visibility = stats.Total > 0 ? Visibility.Visible : Visibility.Collapsed;
        DataPathText.Text = paths.Dir;
        var version = Assembly.GetExecutingAssembly().GetName().Version?.ToString(3);
        AboutText.Text = $"密钥匣 KeyBox {version}\n"
            + $"加密：AES-256-GCM，密钥由主密码经 PBKDF2-HMAC-SHA256（{Vault.DefaultIterations:N0} 次迭代）派生。\n"
            + "密钥库保存在本机。点击测试时会向目标地址发送 Key。修改主密码后，本机自动备份也使用新密码。";
        loading = false;
        PreviewKeyDown += OnWindowPreviewKeyDown;
        Closed += (_, _) => ClearPasswordFields();
    }

    void OnWindowPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Escape || Keyboard.Modifiers != ModifierKeys.None) return;
        if (AutoLockBox.IsDropDownOpen || ClipboardBox.IsDropDownOpen || !ChangeButton.IsEnabled) return;
        e.Handled = true;
        Close();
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
        var active = sender == CurrentBox ? PasswordBoxTarget.Current
            : sender == NewBox ? PasswordBoxTarget.New
            : PasswordBoxTarget.Repeat;
        switch (PasswordChangePolicy.NextFocusOrSubmit(active, NewBox.Password.Length == 0, RepeatBox.Password.Length == 0))
        {
            case PasswordBoxTarget.New:
                NewBox.Focus();
                break;
            case PasswordBoxTarget.Repeat:
                RepeatBox.Focus();
                break;
            default:
                ChangePasswordClick(sender, e);
                break;
        }
    }

    async void ChangePasswordClick(object sender, RoutedEventArgs e)
    {
        if (!ChangeButton.IsEnabled) return;
        if (!vault.IsOpen) { ClearPasswordFields(); return; }
        var current = CurrentBox.Password;
        var next = NewBox.Password;
        if (next.Length < 8) { Status("新主密码至少 8 位。", false); return; }
        if (next != RepeatBox.Password) { Status("两次输入的新主密码不一样。", false); return; }
        if (next.Normalize() == current.Normalize()) { Status("新主密码和当前的一样。", false); return; }

        ChangeButton.IsEnabled = QuickUnlockCheck.IsEnabled = false;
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
            ChangeButton.IsEnabled = QuickUnlockCheck.IsEnabled = true;
        }
    }

    void ApplyFieldAction(PasswordFieldAction action)
    {
        if (action.ClearCurrent) CurrentBox.Clear();
        if (action.ClearNew) NewBox.Clear();
        if (action.ClearRepeat) RepeatBox.Clear();
        if (action.FocusCurrent && IsVisible) CurrentBox.Focus();
    }

    void ClearPasswordFields()
    {
        CurrentBox.Clear();
        NewBox.Clear();
        RepeatBox.Clear();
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

    void ExportBackupClick(object sender, RoutedEventArgs e)
    {
        var dialog = new SaveFileDialog
        {
            Title = "导出加密备份",
            Filter = "KeyBox 加密密钥库 (*.json)|*.json",
            DefaultExt = ".json",
            FileName = $"keybox-backup-{DateTime.Now:yyyyMMdd-HHmmss}.json",
            OverwritePrompt = true,
        };
        if (dialog.ShowDialog(this) != true) return;
        try
        {
            Vault.ExportEncryptedBackup(paths.Vault, dialog.FileName);
            ExportStatus.Text = "已导出加密备份：" + dialog.FileName;
            ExportStatus.SetResourceReference(ForegroundProperty, "SystemFillColorSuccessBrush");
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException or System.Text.Json.JsonException)
        {
            ExportStatus.Text = ex is InvalidDataException ? ex.Message : "导出失败，请检查目标路径权限与磁盘空间。";
            ExportStatus.SetResourceReference(ForegroundProperty, "SystemFillColorCriticalBrush");
        }
        ExportStatus.Visibility = Visibility.Visible;
    }

    void OpenFolderClick(object sender, RoutedEventArgs e) =>
        Process.Start(new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"))
        {
            UseShellExecute = false,
            ArgumentList = { paths.Dir },
        });
}
