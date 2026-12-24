using System.Collections.ObjectModel;
using System.Collections.Specialized;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Security;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Threading;
using KeyBox.Core;
using Microsoft.Win32;

namespace KeyBox;

public enum ToastSeverity { Success, Info, Error }

public partial class MainWindow : Window
{
    const int RevealDurationSeconds = 30;

    readonly DataPaths paths;
    readonly AppSettings settings;
    Vault? vault;

    sealed class EntryCollection : ObservableCollection<ApiEntry>
    {
        public void ReplaceAll(IEnumerable<ApiEntry> items)
        {
            CheckReentrancy();
            Items.Clear();
            foreach (var item in items) Items.Add(item);
            OnPropertyChanged(new PropertyChangedEventArgs(nameof(Count)));
            OnPropertyChanged(new PropertyChangedEventArgs("Item[]"));
            OnCollectionChanged(new NotifyCollectionChangedEventArgs(NotifyCollectionChangedAction.Reset));
        }

        public void AddRange(IEnumerable<ApiEntry> items)
        {
            CheckReentrancy();
            bool any = false;
            foreach (var item in items) { Items.Add(item); any = true; }
            if (!any) return;
            OnPropertyChanged(new PropertyChangedEventArgs(nameof(Count)));
            OnPropertyChanged(new PropertyChangedEventArgs("Item[]"));
            OnCollectionChanged(new NotifyCollectionChangedEventArgs(NotifyCollectionChangedAction.Reset));
        }
    }

    readonly EntryCollection entries = [];
    readonly ListCollectionView view;
    readonly ContextMenu entryMenu;
    readonly MenuItem pinMenuItem;

    ApiEntry? editing;          // the stored entry being edited; null while adding a new one
    ApiEntry? editBaseline;     // initial snapshot used to detect unsaved edits
    ApiEntry? draft;            // what the edit form is bound to
    DraftFill? fill;
    readonly DraftStash draftStash = new();
    bool settingKey;
    bool saving;
    bool settingLockPassword;
    bool masterRevealed;
    bool confirmRevealed;
    bool editKeyRevealed;
    int lockGeneration;
    bool quickUnlocking;
    bool allowClose;
    Task closingTask = Task.CompletedTask;

    bool keyRevealed;
    EntryFilter activeFilter = EntryFilter.All;
    int revealSecondsRemaining;
    int clipboardSecondsRemaining;
    string clipboardCopiedLabel = "";
    int failedAttempts;
    DateTime lastActivity = DateTime.Now;
    CursorPoint lastCursor;
    CancellationTokenSource? testCts;

    readonly DispatcherTimer idleTimer = new() { Interval = TimeSpan.FromSeconds(10) };
    readonly DispatcherTimer toastTimer = new() { Interval = TimeSpan.FromSeconds(3.5) };
    readonly DispatcherTimer revealTimer = new() { Interval = TimeSpan.FromSeconds(1) };
    readonly DispatcherTimer clipboardBannerTimer = new() { Interval = TimeSpan.FromSeconds(1) };

    public MainWindow(DataPaths paths)
    {
        InitializeComponent();
        this.paths = paths;
        settings = AppSettings.Load(paths.Settings);

        view = (ListCollectionView)CollectionViewSource.GetDefaultView(entries);
        view.Filter = o => ((ApiEntry)o).Matches(SearchBox.Text, activeFilter);
        view.Culture = CultureInfo.GetCultureInfo("zh-CN");
        view.SortDescriptions.Add(new SortDescription(nameof(ApiEntry.Pinned), ListSortDirection.Descending));
        view.SortDescriptions.Add(new SortDescription(nameof(ApiEntry.DisplayName), ListSortDirection.Ascending));
        // Live sorting moves a row when it is pinned or unpinned without resetting the view,
        // so the current selection and the detail scroll position stay put.
        view.IsLiveSorting = true;
        view.LiveSortingProperties.Add(nameof(ApiEntry.Pinned));
        EntryList.ItemsSource = view;
        ProviderBox.ItemsSource = Providers.All.Select(p => p.Name).ToList();

        entryMenu = (ContextMenu)FindResource("EntryMenu");
        pinMenuItem = (MenuItem)entryMenu.Items[0];
        entryMenu.Opened += (_, _) =>
        {
            if (entryMenu.PlacementTarget is FrameworkElement { DataContext: ApiEntry entry })
                pinMenuItem.Header = entry.PinLabel;
        };

        InputManager.Current.PreProcessInput += OnAnyInput;
        SystemEvents.SessionSwitch += OnSessionSwitch;
        SystemEvents.PowerModeChanged += OnPowerMode;
        Deactivated += (_, _) => HideSensitiveInputs();
        idleTimer.Tick += (_, _) => CheckIdle();
        idleTimer.Start();
        toastTimer.Tick += (_, _) => { toastTimer.Stop(); Toast.Visibility = Visibility.Collapsed; };
        revealTimer.Tick += (_, _) => OnRevealTick();
        clipboardBannerTimer.Tick += (_, _) => OnClipboardBannerTick();
        PreviewKeyDown += OnShortcut;
        Loaded += async (_, _) =>
        {
            ShowLockScreen();
            if (!IsCreating && DeviceUnlock.IsEnabled(paths)) await QuickUnlockAsync();
        };
        Closing += OnClosing;
        Closed += OnClosed;
    }

    ApiEntry? Current => DetailView.DataContext as ApiEntry;
    bool IsCreating => !Vault.Exists(paths.Vault);
    bool IsDraftDirty => draft is not null && editBaseline is not null && !draft.HasSameEditableFields(editBaseline);

    // ───────────────────────── lock / unlock ─────────────────────────

    string CurrentMasterPassword => masterRevealed ? MasterPlainBox.Text : MasterBox.Password;
    string CurrentConfirmPassword => confirmRevealed ? ConfirmPlainBox.Text : ConfirmBox.Password;

    void FocusMasterInput(bool selectAll = false)
    {
        if (masterRevealed)
        {
            if (selectAll) MasterPlainBox.SelectAll();
            MasterPlainBox.Focus();
        }
        else
        {
            if (selectAll) MasterBox.SelectAll();
            MasterBox.Focus();
        }
    }

    void ClearLockInputs()
    {
        settingLockPassword = true;
        try
        {
            MasterBox.Clear();
            MasterPlainBox.Clear();
            ConfirmBox.Clear();
            ConfirmPlainBox.Clear();
        }
        finally { settingLockPassword = false; }
        SetMasterRevealed(false);
        SetConfirmRevealed(false);
        UpdateCreatePasswordCues();
    }

    void SetMasterRevealed(bool revealed)
    {
        settingLockPassword = true;
        try
        {
            if (revealed)
            {
                MasterPlainBox.Text = MasterBox.Password;
                MasterBox.Visibility = Visibility.Collapsed;
                MasterPlainBox.Visibility = Visibility.Visible;
            }
            else
            {
                if (masterRevealed) MasterBox.Password = MasterPlainBox.Text;
                MasterPlainBox.Visibility = Visibility.Collapsed;
                MasterBox.Visibility = Visibility.Visible;
            }
            masterRevealed = revealed;
        }
        finally { settingLockPassword = false; }
        MasterRevealGlyph.Text = revealed ? "\uED1A" : "\uE890";
        MasterRevealButton.ToolTip = revealed ? "隐藏" : "显示";
    }

    void SetConfirmRevealed(bool revealed)
    {
        settingLockPassword = true;
        try
        {
            if (revealed)
            {
                ConfirmPlainBox.Text = ConfirmBox.Password;
                ConfirmBox.Visibility = Visibility.Collapsed;
                ConfirmPlainBox.Visibility = Visibility.Visible;
            }
            else
            {
                if (confirmRevealed) ConfirmBox.Password = ConfirmPlainBox.Text;
                ConfirmPlainBox.Visibility = Visibility.Collapsed;
                ConfirmBox.Visibility = Visibility.Visible;
            }
            confirmRevealed = revealed;
        }
        finally { settingLockPassword = false; }
        ConfirmRevealGlyph.Text = revealed ? "\uED1A" : "\uE890";
        ConfirmRevealButton.ToolTip = revealed ? "隐藏" : "显示";
    }

    void ToggleMasterRevealClick(object sender, RoutedEventArgs e)
    {
        SetMasterRevealed(!masterRevealed);
        if (masterRevealed)
        {
            MasterPlainBox.Focus();
            MasterPlainBox.CaretIndex = MasterPlainBox.Text.Length;
        }
        else
        {
            MasterBox.Focus();
        }
    }

    void ToggleConfirmRevealClick(object sender, RoutedEventArgs e)
    {
        SetConfirmRevealed(!confirmRevealed);
        if (confirmRevealed)
        {
            ConfirmPlainBox.Focus();
            ConfirmPlainBox.CaretIndex = ConfirmPlainBox.Text.Length;
        }
        else
        {
            ConfirmBox.Focus();
        }
    }

    void LockPasswordChanged(object sender, RoutedEventArgs e)
    {
        if (settingLockPassword) return;
        UpdateCreatePasswordCues();
    }

    void MasterPlainChanged(object sender, TextChangedEventArgs e)
    {
        if (settingLockPassword) return;
        settingLockPassword = true;
        try { MasterBox.Password = MasterPlainBox.Text; }
        finally { settingLockPassword = false; }
        UpdateCreatePasswordCues();
    }

    void ConfirmPlainChanged(object sender, TextChangedEventArgs e)
    {
        if (settingLockPassword) return;
        settingLockPassword = true;
        try { ConfirmBox.Password = ConfirmPlainBox.Text; }
        finally { settingLockPassword = false; }
        UpdateCreatePasswordCues();
    }

    void UpdateCreatePasswordCues()
    {
        var pw = CurrentMasterPassword;
        var cf = CurrentConfirmPassword;

        if (pw.Length >= 8)
        {
            LengthCueText.Text = $"✓ 已满足至少 8 位（{pw.Length} 位）";
            LengthCueText.SetResourceReference(ForegroundProperty, "SystemFillColorSuccessBrush");
        }
        else
        {
            LengthCueText.Text = pw.Length == 0 ? "○ 至少 8 位字符" : $"○ 至少 8 位字符（还差 {8 - pw.Length} 位）";
            LengthCueText.SetResourceReference(ForegroundProperty, "TextFillColorSecondaryBrush");
        }

        if (cf.Length == 0)
        {
            MatchCueText.Text = "○ 两次输入一致";
            MatchCueText.SetResourceReference(ForegroundProperty, "TextFillColorSecondaryBrush");
        }
        else if (pw == cf)
        {
            MatchCueText.Text = "✓ 两次输入一致";
            MatchCueText.SetResourceReference(ForegroundProperty, "SystemFillColorSuccessBrush");
        }
        else
        {
            MatchCueText.Text = "✗ 两次输入不一致";
            MatchCueText.SetResourceReference(ForegroundProperty, "SystemFillColorCriticalBrush");
        }
    }

    void HideSensitiveInputs()
    {
        HideKey();
        if (editKeyRevealed) SetEditKeyRevealed(false);
        if (masterRevealed) SetMasterRevealed(false);
        if (confirmRevealed) SetConfirmRevealed(false);
    }

    void ShowLockScreen(string? message = null)
    {
        VaultView.Visibility = Visibility.Collapsed;
        LockView.Visibility = Visibility.Visible;
        ClearLockInputs();
        bool creating = IsCreating;
        ConfirmPanel.Visibility = CreateHint.Visibility = RestoreFromFileButton.Visibility = creating ? Visibility.Visible : Visibility.Collapsed;
        LockSubtitle.Text = message ?? (creating ? "第一次使用：先设置一个主密码" : "输入主密码解锁");
        UnlockButton.Content = creating ? "创建密钥匣" : "解锁";
        QuickUnlockButton.Visibility = !creating && DeviceUnlock.IsEnabled(paths) ? Visibility.Visible : Visibility.Collapsed;
        HideRecoveryPanel();
        LockError.Visibility = Visibility.Collapsed;
        Dispatcher.BeginInvoke(() => MasterBox.Focus(), DispatcherPriority.Input);
    }

    void ShowLockError(string text)
    {
        LockError.Text = text;
        LockError.Visibility = Visibility.Visible;
    }

    void ShowRecoveryPanel(string errorText)
    {
        bool canRestore = Vault.HasValidBackup(paths.Vault);
        RecoveryMessage.Text = canRestore
            ? errorText + " 自动备份（vault.json.bak）可用，可直接恢复。"
            : errorText + " 未找到可用的自动备份（vault.json.bak）。";
        RestoreBackupButton.Visibility = Shown(canRestore);
        RecoveryNote.Visibility = Visibility.Visible;
        RestoreColumn.Width = canRestore ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
        RestoreGapColumn.Width = canRestore ? new GridLength(8) : new GridLength(0);
        RecoveryPanel.Visibility = Visibility.Visible;
        LockError.Visibility = Visibility.Collapsed;
    }

    void HideRecoveryPanel()
    {
        RecoveryPanel.Visibility = Visibility.Collapsed;
        RecoveryMessage.Text = "";
    }

    void SetLockBusy(bool busy, string? buttonText = null)
    {
        UnlockButton.IsEnabled = QuickUnlockButton.IsEnabled = RestoreBackupButton.IsEnabled
            = RestoreFromFileButton.IsEnabled = RecoveryRestoreFileButton.IsEnabled = !busy;
        UnlockButton.Content = buttonText ?? (IsCreating ? "创建密钥匣" : "解锁");
    }

    void PasswordKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter) return;
        e.Handled = true;
        if ((sender == MasterBox || sender == MasterPlainBox) && ConfirmPanel.Visibility == Visibility.Visible && CurrentConfirmPassword.Length == 0)
            (confirmRevealed ? (Control)ConfirmPlainBox : ConfirmBox).Focus();
        else
            UnlockClick(sender, e);
    }

    async void UnlockClick(object sender, RoutedEventArgs e)
    {
        if (!UnlockButton.IsEnabled) return;
        var password = CurrentMasterPassword;
        bool creating = IsCreating;
        if (creating)
        {
            if (password.Length < 8) { ShowLockError("主密码至少 8 位。可以用一句只有你知道的话。"); return; }
            if (password != CurrentConfirmPassword) { ShowLockError("两次输入的主密码不一样。"); return; }
        }
        else if (password.Length == 0) { ShowLockError("请输入主密码。"); return; }

        SetLockBusy(true, creating ? "正在创建…" : "正在解锁…");
        LockError.Visibility = Visibility.Collapsed;
        var generation = lockGeneration;
        try
        {
            await closingTask;
            if (generation != lockGeneration) { ShowLockScreen(); return; }
            var opened = await Task.Run(() => creating ? Vault.Create(paths.Vault, password) : Vault.Open(paths.Vault, password));
            if (generation != lockGeneration) { opened.Close(); ShowLockScreen(); return; }
            failedAttempts = 0;
            OnUnlocked(opened);
            if (creating) ShowToast("密钥匣已创建，开始添加你的第一个 Key 吧", ToastSeverity.Success);
        }
        catch (WrongPasswordException)
        {
            HideRecoveryPanel();
            failedAttempts++;
            await Task.Delay(Math.Min(failedAttempts, 6) * 300); // slow down guessing
            ShowLockError("主密码不对，再试一次。");
            FocusMasterInput(selectAll: true);
        }
        catch (Exception ex) when (ex is IOException or InvalidDataException or JsonException or FormatException or UnauthorizedAccessException)
        {
            if (creating)
                ShowLockError("无法创建密钥库。请检查磁盘空间和文件访问权限。");
            else
                ShowRecoveryPanel(Vault.DescribeOpenError(ex));
        }
        finally
        {
            SetLockBusy(false);
        }
    }

    async void RestoreBackupClick(object sender, RoutedEventArgs e)
    {
        if (!RestoreBackupButton.IsEnabled || IsCreating) return;
        var password = CurrentMasterPassword;
        if (password.Length == 0)
        {
            ShowLockError("请输入主密码以验证并恢复备份。");
            FocusMasterInput();
            return;
        }

        SetLockBusy(true, "正在恢复…");
        LockError.Visibility = Visibility.Collapsed;
        var generation = lockGeneration;
        try
        {
            if (!closingTask.IsCompleted)
            {
                await closingTask;
                if (generation != lockGeneration || vault is not null) return;
            }
            var opened = await Task.Run(() => Vault.RestoreFromBackup(paths.Vault, password));
            if (generation != lockGeneration) { opened.Close(); ShowLockScreen(); return; }
            failedAttempts = 0;
            OnUnlocked(opened);
            ShowToast("已从自动备份恢复密钥库");
        }
        catch (WrongPasswordException)
        {
            failedAttempts++;
            await Task.Delay(Math.Min(failedAttempts, 6) * 300); // slow down guessing
            ShowLockError("主密码不对，再试一次。");
            FocusMasterInput(selectAll: true);
        }
        catch (Exception ex) when (ex is IOException or InvalidDataException or JsonException or FormatException or UnauthorizedAccessException)
        {
            ShowRecoveryPanel(Vault.DescribeOpenError(ex));
        }
        finally
        {
            SetLockBusy(false);
        }
    }

    async void RestoreFromFileClick(object sender, RoutedEventArgs e)
    {
        if (!UnlockButton.IsEnabled || vault is not null) return;
        var dialog = new Microsoft.Win32.OpenFileDialog
        {
            Title = "选择加密备份文件",
            Filter = "KeyBox 加密密钥库 (*.json)|*.json|所有文件 (*.*)|*.*",
            CheckFileExists = true,
        };
        if (dialog.ShowDialog(this) != true) return;

        var generation = lockGeneration;
        if (!closingTask.IsCompleted)
        {
            SetLockBusy(true, "正在准备…");
            try { await closingTask; }
            finally { SetLockBusy(false); }
            if (generation != lockGeneration || vault is not null) return;
        }

        var restoreDialog = BackupRestoreWindow.ForLockedRestore(dialog.FileName, paths.Vault, replacingExisting: Vault.Exists(paths.Vault));
        restoreDialog.Owner = this;
        if (restoreDialog.ShowDialog() == true && restoreDialog.RestoredVault is { } opened)
        {
            if (generation != lockGeneration || vault is not null)
            {
                opened.Close();
                return;
            }
            failedAttempts = 0;
            OnUnlocked(opened);
            ShowToast("已从加密备份恢复并解锁密钥库");
        }
    }

    void OpenDataFolderClick(object sender, RoutedEventArgs e)
    {
        try
        {
            Directory.CreateDirectory(paths.Dir);
            Process.Start(new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"))
            {
                UseShellExecute = false,
                ArgumentList = { paths.Dir },
            });
        }
        catch (Exception ex) when (ex is Win32Exception or IOException or UnauthorizedAccessException)
        {
            ShowLockError("无法打开数据文件夹，请手动检查文件权限。");
        }
    }

    async void QuickUnlockClick(object sender, RoutedEventArgs e) => await QuickUnlockAsync();

    async Task QuickUnlockAsync()
    {
        if (quickUnlocking || !UnlockButton.IsEnabled || vault is not null) return;
        quickUnlocking = true;
        UnlockButton.IsEnabled = QuickUnlockButton.IsEnabled = false;
        QuickUnlockButton.Content = "正在解锁…";
        LockError.Visibility = Visibility.Collapsed;
        var generation = lockGeneration;
        try
        {
            if (!closingTask.IsCompleted)
            {
                await closingTask;
                if (generation != lockGeneration || vault is not null) return;
            }
            var opened = await Task.Run(() => DeviceUnlock.TryOpen(paths));
            if (generation != lockGeneration)
            {
                opened?.Close();
                return;
            }
            if (opened is null)
            {
                QuickUnlockButton.Visibility = Visibility.Collapsed;
                ShowLockError("本机免密解锁已失效（主密码可能改过），请输入主密码。");
                return;
            }
            OnUnlocked(opened);
        }
        finally
        {
            quickUnlocking = false;
            UnlockButton.IsEnabled = QuickUnlockButton.IsEnabled = true;
            QuickUnlockButton.Content = "用本机 Windows 账户解锁";
        }
    }

    void OnUnlocked(Vault opened)
    {
        vault = opened;
        HideRecoveryPanel();
        ClearLockInputs();
        SearchBox.Text = "";
        SetActiveFilter(EntryFilter.All, refresh: false);
        entries.ReplaceAll(opened.Data.Entries);
        LockView.Visibility = Visibility.Collapsed;
        VaultView.Visibility = Visibility.Visible;
        lastActivity = DateTime.Now;
        UpdateListStatus();
        if (view.Count > 0) EntryList.SelectedIndex = 0;
        else ShowEmpty();
        if (draftStash.TryRestore(opened) is { } restored)
        {
            var target = restored.EditingId is null ? null : entries.FirstOrDefault(x => x.Id == restored.EditingId);
            if (target is not null)
            {
                EntryList.SelectedItem = target;
                EntryList.ScrollIntoView(target);
            }
            BeginEdit(target, restoredDraft: restored.Draft,
                restoredBaseline: target is not null ? restored.Baseline : new ApiEntry(), recovered: true);
            return;
        }
        SearchBox.Focus();
    }

    void Lock(string? reason = null, bool stashDirtyDraft = false)
    {
        lockGeneration++;
        saving = false;
        if (vault is not { } closing) { ClearLockInputs(); return; }
        vault = null;
        CancelTest();
        foreach (var w in OwnedWindows.Cast<Window>().ToList())
        {
            if (w is ImportWindow importWindow) importWindow.ForceClose();
            else w.Close();
        }
        _ = SecureClipboard.ClearIfOursAsync();
        DismissClipboardBanner();
        if (stashDirtyDraft && IsDraftDirty && draft is not null && editBaseline is not null)
            draftStash.Stash(closing, editing?.Id, draft, editBaseline);
        else
            draftStash.Clear();
        if (draft is not null) EndEdit();
        entries.Clear();
        SearchBox.Clear();
        SetActiveFilter(EntryFilter.All, refresh: false);
        DetailView.DataContext = null;
        KeyText.Text = "";
        ToastText.Text = TestResultText.Text = EnvStatus.Text = EditTitle.Text = EditError.Text = "";
        keyRevealed = false;
        revealSecondsRemaining = 0;
        revealTimer.Stop();
        UpdateRevealCountdown();
        Toast.Visibility = Visibility.Collapsed;
        UpdateInteractionState();
        ShowLockScreen(reason);
        closingTask = DrainCloseAsync(closingTask, closing);
    }

    static async Task DrainCloseAsync(Task previous, Vault closing)
    {
        await previous.ConfigureAwait(false);
        await closing.CloseAsync().ConfigureAwait(false);
    }

    async void RequestLock()
    {
        if (vault is null) return;
        if (saving) { Lock(); return; }
        if (!await ConfirmLeaveDirtyEditAsync()) return;
        Lock();
    }

    void LockClick(object sender, RoutedEventArgs e) => RequestLock();

    // Only real input counts as activity: WPF also raises synthetic mouse moves (e.g. after a
    // layout change under a resting cursor), which would otherwise keep the vault unlocked forever.
    void OnAnyInput(object sender, PreProcessInputEventArgs e)
    {
        switch (e.StagingItem.Input)
        {
            case KeyEventArgs or MouseButtonEventArgs or MouseWheelEventArgs or TouchEventArgs or StylusDownEventArgs:
                lastActivity = DateTime.Now;
                break;
            case MouseEventArgs when GetCursorPos(out var p) && p != lastCursor:
                lastCursor = p;
                lastActivity = DateTime.Now;
                break;
        }
    }

    [StructLayout(LayoutKind.Sequential)] record struct CursorPoint(int X, int Y);
    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool GetCursorPos(out CursorPoint point);

    void CheckIdle()
    {
        if (vault is null || settings.AutoLockMinutes <= 0) return;
        if (DateTime.Now - lastActivity >= TimeSpan.FromMinutes(settings.AutoLockMinutes))
            Lock($"空闲 {settings.AutoLockMinutes} 分钟，已自动锁定", stashDirtyDraft: true);
    }

    void OnSessionSwitch(object sender, SessionSwitchEventArgs e)
    {
        if (e.Reason is SessionSwitchReason.SessionLock or SessionSwitchReason.ConsoleDisconnect or SessionSwitchReason.RemoteDisconnect)
            Dispatcher.BeginInvoke(() => Lock("Windows 会话已锁定或断开", stashDirtyDraft: true), DispatcherPriority.Send);
    }

    void OnPowerMode(object sender, PowerModeChangedEventArgs e)
    {
        if (e.Mode == PowerModes.Suspend)
            Dispatcher.BeginInvoke(() => Lock("电脑休眠时已自动锁定", stashDirtyDraft: true), DispatcherPriority.Send);
    }

    void OnClosing(object? sender, CancelEventArgs e)
    {
        if (allowClose || vault is null || !IsDraftDirty || draft is null) return;
        e.Cancel = true;
        if (saving) return;
        _ = ConfirmAndCloseAsync();
    }

    async Task ConfirmAndCloseAsync()
    {
        if (!await ConfirmLeaveDirtyEditAsync()) return;
        allowClose = true;
        Close();
    }

    void OnClosed(object? sender, EventArgs e)
    {
        lockGeneration++;
        draftStash.Clear();
        CancelTest();
        idleTimer.Stop();
        revealTimer.Stop();
        toastTimer.Stop();
        clipboardBannerTimer.Stop();
        SecureClipboard.ClearIfOursImmediate();
        var closing = vault;
        vault = null;
        closing?.Close();
        closingTask.GetAwaiter().GetResult();
        SystemEvents.SessionSwitch -= OnSessionSwitch;
        SystemEvents.PowerModeChanged -= OnPowerMode;
        InputManager.Current.PreProcessInput -= OnAnyInput;
    }

    void OnShortcut(object sender, KeyEventArgs e)
    {
        if (vault is null) return;
        bool noMod = Keyboard.Modifiers == ModifierKeys.None;
        bool ctrl = Keyboard.Modifiers == ModifierKeys.Control;
        bool ctrlShift = Keyboard.Modifiers == (ModifierKeys.Control | ModifierKeys.Shift);
        if (ctrl && e.Key == Key.L) RequestLock();
        else if (saving) return;
        else if (ctrlShift && e.Key == Key.V && draft is null) PasteClick(this, e);
        else if (ctrlShift && e.Key == Key.C && draft is null && Current is { } copyTarget) CopyKey(copyTarget);
        else if (ctrl && e.Key == Key.E && draft is null && Current is { } editTarget) BeginEdit(editTarget);
        else if (ctrl && e.Key == Key.D && draft is null && Current is { } duplicateTarget) BeginDuplicate(duplicateTarget);
        else if (ctrlShift && e.Key == Key.I && draft is null) ImportClick(this, e);
        else if (ctrl && e.Key == Key.OemComma && draft is null) SettingsClick(this, e);
        else if (ctrl && e.Key == Key.F && draft is null) { SearchBox.Focus(); SearchBox.SelectAll(); }
        else if (ctrl && e.Key == Key.N && draft is null) BeginEdit(null);
        else if (ctrl && e.Key == Key.S && draft is not null) SaveEditClick(this, e);
        else if (noMod && e.Key == Key.Escape && draft is not null) CancelEditClick(this, e);
        else if (noMod && e.Key == Key.Escape && draft is null && SearchBox.IsKeyboardFocused && SearchBox.Text.Length > 0) SearchBox.Text = "";
        else if (noMod && e.Key == Key.Escape && draft is null && SearchBox.IsKeyboardFocused && SearchBox.Text.Length == 0 && activeFilter != EntryFilter.All)
        {
            SetActiveFilter(EntryFilter.All, refresh: true);
            if (EntryList.SelectedItem is null && view.Count > 0) EntryList.SelectedIndex = 0;
            else if (EntryList.SelectedItem is null) ShowEmpty();
        }
        else if (noMod && e.Key == Key.Enter && draft is null && (SearchBox.IsKeyboardFocused || EntryList.IsKeyboardFocusWithin) && EntryList.SelectedItem is ApiEntry hit) CopyKey(hit);
        else if (noMod && e.Key == Key.Down && draft is null && SearchBox.IsKeyboardFocused && view.Count > 0)
        {
            if (EntryList.SelectedIndex < 0) EntryList.SelectedIndex = 0;
            (EntryList.ItemContainerGenerator.ContainerFromIndex(EntryList.SelectedIndex) as ListBoxItem)?.Focus();
        }
        else if (noMod && e.Key == Key.Up && draft is null && EntryList.IsKeyboardFocusWithin && EntryList.SelectedIndex == 0)
        {
            SearchBox.Focus();
            SearchBox.SelectAll();
        }
        else return;
        e.Handled = true;
    }

    // ───────────────────────── list ─────────────────────────

    // Commit the encrypted file before updating the list. A failed save must leave no
    // phantom entry that could be written by an unrelated action such as copying a key.
    async Task<bool> TryPersistAsync(Vault targetVault, List<ApiEntry> next, int generation, Action? onError = null, bool rotateBackup = true)
    {
        try
        {
            await targetVault.SaveAsync(next, rotateBackup: rotateBackup);
            return generation == lockGeneration && vault == targetVault;
        }
        catch (InvalidOperationException) when (generation != lockGeneration || vault != targetVault)
        {
            return false;
        }
        catch (Exception ex) when (ex is IOException or InvalidDataException or UnauthorizedAccessException or SecurityException)
        {
            if (generation == lockGeneration && vault == targetVault) onError?.Invoke();
            return false;
        }
    }

    /// <summary>Runs a save that blocks other edits. A failure is reported once through <paramref name="onError"/>
    /// (a dialog by default); a lock during the save is neither a success nor an error.</summary>
    async Task<bool> RunGuardedPersistAsync(Vault targetVault, List<ApiEntry> next, Action onSaved, Action? onError = null)
    {
        var generation = lockGeneration;
        saving = true;
        UpdateInteractionState();
        try
        {
            if (!await TryPersistAsync(targetVault, next, generation, onError ?? ShowSaveError)) return false;
            onSaved();
            return true;
        }
        finally
        {
            if (generation == lockGeneration)
            {
                saving = false;
                UpdateInteractionState();
            }
        }
    }

    void ShowSaveError() =>
        MessageBox.Show(this, "保存失败，未更改密钥库。请检查磁盘空间、文件权限及 16 MiB 大小限制。", "密钥匣", MessageBoxButton.OK, MessageBoxImage.Error);

    void RefreshList()
    {
        view.Refresh();
        UpdateListStatus();
    }

    void UpdateListStatus()
    {
        var stats = VaultStats.Compute(entries, DateTime.Now);
        FilterBar.Visibility = Shown(entries.Count > 0);
        FilterStaleButton.Visibility = Shown(stats.Stale > 0 || activeFilter == EntryFilter.Stale);
        FilterStaleButton.Content = stats.Stale > 0 ? $"待轮换 {stats.Stale}" : "待轮换";
        FilterMissingEnvButton.Visibility = Shown(stats.MissingEnvVar > 0 || activeFilter == EntryFilter.MissingEnvVar);
        FilterMissingEnvButton.Content = stats.MissingEnvVar > 0 ? $"缺变量名 {stats.MissingEnvVar}" : "缺变量名";
        CountText.Text = entries.Count == 0 ? "" : view.Count == entries.Count ? $"{entries.Count} 个" : $"{view.Count} / {entries.Count}";
        SearchHint.Visibility = SearchBox.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        ListHint.Text = EntryFilterInfo.SidebarEmptyHint(entries.Count, SearchBox.Text, activeFilter);
        ListEmptyPanel.Visibility = Shown(view.Count == 0);
        ListResetFilterButton.Visibility = Shown(entries.Count > 0 && view.Count == 0 && EntryFilterInfo.IsFiltered(SearchBox.Text, activeFilter));
    }

    void ResetFiltersClick(object sender, RoutedEventArgs e) => ResetFilters();

    void ResetFilters()
    {
        if (vault is null || draft is not null || saving) return;
        bool hadSearch = SearchBox.Text.Length > 0;
        SetActiveFilter(EntryFilter.All, refresh: !hadSearch);
        if (hadSearch) SearchBox.Text = "";
        if (view.Count > 0) EntryList.SelectedIndex = 0;
        else ShowEmpty();
    }

    void FilterClick(object sender, RoutedEventArgs e)
    {
        if (vault is null || draft is not null || saving) return;
        var next = sender == FilterPinnedButton ? EntryFilter.Pinned
            : sender == FilterTestableButton ? EntryFilter.Testable
            : sender == FilterStaleButton ? EntryFilter.Stale
            : sender == FilterMissingEnvButton ? EntryFilter.MissingEnvVar
            : EntryFilter.All;
        SetActiveFilter(next, refresh: true);
        EnsureSelection();
    }

    void SetActiveFilter(EntryFilter filter, bool refresh)
    {
        activeFilter = filter;
        FilterAllButton.Tag = filter == EntryFilter.All ? "active" : null;
        FilterPinnedButton.Tag = filter == EntryFilter.Pinned ? "active" : null;
        FilterTestableButton.Tag = filter == EntryFilter.Testable ? "active" : null;
        FilterStaleButton.Tag = filter == EntryFilter.Stale ? "active" : null;
        FilterMissingEnvButton.Tag = filter == EntryFilter.MissingEnvVar ? "active" : null;
        if (refresh) RefreshList();
    }

    /// <summary>Keeps a visible row selected after the list changed, or shows the empty page.</summary>
    void EnsureSelection(int preferredIndex = 0)
    {
        if (EntryList.SelectedItem is not null) return;
        if (view.Count > 0) EntryList.SelectedIndex = Math.Clamp(preferredIndex, 0, view.Count - 1);
        else ShowEmpty();
    }

    void ApplyFilterFromSettings(EntryFilter filter)
    {
        if (vault is null || draft is not null || saving) return;
        if (SearchBox.Text.Length > 0) SearchBox.Text = "";
        SetActiveFilter(filter, refresh: true);
        EnsureSelection();
        if (EntryList.SelectedItem is { } selected) EntryList.ScrollIntoView(selected);
        Activate();
        EntryList.Focus();
    }

    void SearchChanged(object sender, TextChangedEventArgs e)
    {
        if (vault is null) return;
        RefreshList();
        EnsureSelection();
    }

    void EntrySelected(object sender, SelectionChangedEventArgs e)
    {
        if (draft is not null) return;
        if (EntryList.SelectedItem is ApiEntry entry) ShowDetail(entry);
        else ShowEmpty();
    }

    void Select(ApiEntry entry)
    {
        if (!view.Contains(entry))
        {
            SearchBox.Text = "";
            SetActiveFilter(EntryFilter.All, refresh: true);
        }
        EntryList.SelectedItem = entry;
        EntryList.ScrollIntoView(entry);
        ShowDetail(entry);
    }

    void EntryDoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (((FrameworkElement)sender).DataContext is ApiEntry entry) CopyKey(entry);
    }

    static ApiEntry? MenuTarget(object sender) => (sender as FrameworkElement)?.DataContext as ApiEntry;
    void MenuCopyClick(object sender, RoutedEventArgs e) { if (MenuTarget(sender) is { } x) CopyKey(x); }
    void MenuEditClick(object sender, RoutedEventArgs e) { if (MenuTarget(sender) is { } x) { Select(x); BeginEdit(x); } }
    void MenuDuplicateClick(object sender, RoutedEventArgs e) { if (MenuTarget(sender) is { } x) { Select(x); BeginDuplicate(x); } }
    void MenuDeleteClick(object sender, RoutedEventArgs e) { if (MenuTarget(sender) is { } x) DeleteEntry(x); }
    void MenuPinClick(object sender, RoutedEventArgs e) { if (MenuTarget(sender) is { } x) TogglePin(x); }

    void PinClick(object sender, RoutedEventArgs e) { if (Current is { } x) TogglePin(x); }

    async void TogglePin(ApiEntry entry)
    {
        if (vault is not { } currentVault || draft is not null || saving || !entries.Contains(entry)) return;
        var targetPinned = !entry.Pinned;
        var next = entries.Select(x =>
        {
            if (x != entry) return x;
            var clone = x.Clone();
            clone.Pinned = targetPinned;
            return clone;
        }).ToList();
        await RunGuardedPersistAsync(currentVault, next, () =>
        {
            int index = view.IndexOf(entry);
            entry.Pinned = targetPinned;
            if (activeFilter == EntryFilter.Pinned)
            {
                // The row leaves this list. Live shaping would only notice on a later dispatcher
                // pass, after the count and selection had already been read.
                RefreshList();
                EnsureSelection(index);
            }
            else
            {
                // Live sorting moves the row on a later dispatcher pass; scroll once it is there.
                Dispatcher.BeginInvoke(() => { if (view.Contains(entry)) EntryList.ScrollIntoView(entry); }, DispatcherPriority.Loaded);
            }
            ShowToast(entry.Pinned ? $"已置顶「{entry.DisplayName}」，排在列表最前" : $"已取消置顶「{entry.DisplayName}」");
        });
    }

    // ───────────────────────── detail ─────────────────────────

    void ShowEmpty()
    {
        CancelTest();
        DetailView.DataContext = null;
        DetailView.Visibility = EditView.Visibility = Visibility.Collapsed;
        EmptyView.Visibility = Visibility.Visible;
        bool none = entries.Count == 0;
        bool canReset = !none && view.Count == 0 && EntryFilterInfo.IsFiltered(SearchBox.Text, activeFilter);
        EmptyTitle.Text = none ? "还没有保存任何 API Key" : "没有选中的 Key";
        EmptyText.Text = EntryFilterInfo.DetailEmptyDescription(entries.Count, view.Count, SearchBox.Text, activeFilter);
        EmptyPasteButton.Visibility = Shown(none);
        EmptyResetFilterButton.Visibility = Shown(canReset);
    }

    void ShowDetail(ApiEntry entry)
    {
        CancelTest();
        keyRevealed = false;
        revealSecondsRemaining = 0;
        revealTimer.Stop();
        DetailView.DataContext = entry;
        UpdateKeyText();
        DetailProviderText.Visibility = Shown(!string.IsNullOrWhiteSpace(entry.Provider)
            && !string.Equals(entry.Provider.Trim(), entry.DisplayName, StringComparison.Ordinal));
        BaseUrlCard.Visibility = Shown(entry.BaseUrl.Length > 0);
        EnvCard.Visibility = Shown(entry.EnvVar.Length > 0);
        ConsoleCard.Visibility = Shown(IsWebUrl(entry.ConsoleUrl));
        NotesCard.Visibility = Shown(entry.Notes.Length > 0);
        EnvStatus.Text = EnvStatusText(entry);
        EnvActions.IsEnabled = EnvScanner.IsSecretName(entry.EnvVar) && Snippets.IsKey(entry.Key);
        bool testable = KeyTester.CanTest(entry);
        TestButton.IsEnabled = testable;
        TestResultText.Text = KeyTester.UnavailableReason(entry) ?? "";
        TestHint.Text = testable ? "点击后发送 Key" + (entry.Provider == "DeepSeek" ? "并查询余额" : "") + "  ·  "
            + (entry.BaseUrl.Length > 0 ? entry.BaseUrl : Providers.Find(entry.Provider)?.BaseUrl) : "";
        TestHint.Visibility = Shown(testable);
        TestResultText.SetResourceReference(ForegroundProperty, "TextFillColorSecondaryBrush");
        UpdateRotationBanner(entry);
        UpdateMeta(entry);
        EmptyView.Visibility = EditView.Visibility = Visibility.Collapsed;
        DetailView.Visibility = Visibility.Visible;
        DetailView.ScrollToTop();
    }

    void UpdateRotationBanner(ApiEntry entry)
    {
        var now = DateTime.Now;
        bool stale = entry.IsStale(now);
        RotationBanner.Visibility = Shown(stale);
        if (!stale) return;
        RotationBannerText.Text = $"该密钥已 {entry.SecretAgeDays(now)} 天未轮换（超过 {VaultStats.StaleDaysThreshold} 天），建议前往控制台轮换后更新。";
        RotationConsoleButton.Visibility = Shown(IsWebUrl(entry.ConsoleUrl));
    }

    static Visibility Shown(bool visible) => visible ? Visibility.Visible : Visibility.Collapsed;

    static bool IsWebUrl(string s) =>
        s.Trim().Length <= 2048 && !s.Trim().Any(c => char.IsControl(c) || char.IsWhiteSpace(c) || c is '\\' or '"' or '@' or '?' or '#')
        && Uri.TryCreate(s.Trim(), UriKind.Absolute, out var u) && u.UserInfo.Length == 0 && u.Host.Length > 0
        && (u.Scheme == Uri.UriSchemeHttps || (u.Scheme == Uri.UriSchemeHttp && u.Host is "localhost" or "127.0.0.1" or "[::1]"));

    void UpdateKeyText()
    {
        if (Current is not { } entry)
        {
            UpdateRevealCountdown();
            return;
        }
        KeyText.Text = keyRevealed ? entry.Key : entry.MaskedKey;
        RevealGlyph.Text = keyRevealed ? "\uED1A" : "\uE890";
        RevealButton.ToolTip = keyRevealed ? "隐藏" : "显示 30 秒";
        UpdateRevealCountdown();
    }

    void UpdateRevealCountdown()
    {
        if (keyRevealed && revealSecondsRemaining > 0)
        {
            RevealCountdownText.Text = $"{revealSecondsRemaining} 秒";
            RevealCountdownText.Visibility = Visibility.Visible;
        }
        else
        {
            RevealCountdownText.Text = "";
            RevealCountdownText.Visibility = Visibility.Collapsed;
        }
    }

    void OnRevealTick()
    {
        if (!keyRevealed)
        {
            revealTimer.Stop();
            revealSecondsRemaining = 0;
            UpdateRevealCountdown();
            return;
        }
        revealSecondsRemaining--;
        if (revealSecondsRemaining <= 0)
            HideKey();
        else
            UpdateRevealCountdown();
    }

    void UpdateMeta(ApiEntry entry) =>
        MetaText.Text = $"创建于 {entry.Created:yyyy-MM-dd HH:mm}　·　修改于 {entry.Updated:yyyy-MM-dd HH:mm}　·　密钥轮换 {ApiEntry.FormatRelativeAge(entry, DateTime.Now)}　·　上次复制 {entry.LastCopiedText}";

    static string EnvStatusText(ApiEntry entry)
    {
        if (!EnvScanner.IsSecretName(entry.EnvVar) || !Snippets.IsKey(entry.Key))
            return "请使用密钥变量名（例如 MY_API_KEY 或 MY_TOKEN）和单行 ASCII Key。";
        var current = Environment.GetEnvironmentVariable(entry.EnvVar, EnvironmentVariableTarget.User);
        if (current is null) return $"Windows 用户环境变量里还没有 {entry.EnvVar}";
        return current.Trim() == entry.Key ? $"✓ 用户环境变量 {entry.EnvVar} 就是这个 Key" : $"用户环境变量里的 {entry.EnvVar} 是另一个值";
    }

    void HideKey()
    {
        if (!keyRevealed && revealSecondsRemaining == 0) return;
        keyRevealed = false;
        revealSecondsRemaining = 0;
        revealTimer.Stop();
        UpdateKeyText();
    }

    void RevealClick(object sender, RoutedEventArgs e)
    {
        keyRevealed = !keyRevealed;
        revealTimer.Stop();
        if (keyRevealed)
        {
            revealSecondsRemaining = RevealDurationSeconds;
            revealTimer.Start();
        }
        else
        {
            revealSecondsRemaining = 0;
        }
        UpdateKeyText();
    }

    void StartClipboardBanner(string what, int seconds)
    {
        clipboardBannerTimer.Stop();
        if (seconds <= 0)
        {
            DismissClipboardBanner();
            return;
        }
        clipboardCopiedLabel = what;
        clipboardSecondsRemaining = seconds;
        UpdateClipboardBannerText();
        ClipboardBanner.Visibility = Visibility.Visible;
        clipboardBannerTimer.Start();
    }

    void UpdateClipboardBannerText() =>
        ClipboardBannerText.Text = $"剪贴板中的{clipboardCopiedLabel}将在 {clipboardSecondsRemaining} 秒后自动清除";

    void OnClipboardBannerTick()
    {
        if (!SecureClipboard.StillOwnsClipboard())
        {
            DismissClipboardBanner();
            return;
        }
        clipboardSecondsRemaining--;
        if (clipboardSecondsRemaining <= 0)
            DismissClipboardBanner();
        else
            UpdateClipboardBannerText();
    }

    void ClearClipboardClick(object sender, RoutedEventArgs e)
    {
        _ = SecureClipboard.ClearIfOursAsync();
        DismissClipboardBanner();
    }

    void DismissClipboardBanner()
    {
        clipboardBannerTimer.Stop();
        clipboardSecondsRemaining = 0;
        clipboardCopiedLabel = "";
        ClipboardBanner.Visibility = Visibility.Collapsed;
        ClipboardBannerText.Text = "";
    }

    async void CopySecret(ApiEntry entry, string text, string what)
    {
        if (vault is not { } currentVault || draft is not null || !entries.Contains(entry)) return;
        var generation = lockGeneration;
        var clearSeconds = settings.ClipboardSeconds;
        try { await SecureClipboard.CopyAsync(text, clearSeconds); }
        catch (OperationCanceledException) { return; }
        catch (ExternalException)
        {
            if (generation == lockGeneration && vault == currentVault)
                ShowToast("无法写入剪贴板，请重试。", ToastSeverity.Error);
            return;
        }
        if (generation != lockGeneration || vault != currentVault) return;
        StartClipboardBanner(what, clearSeconds);
        ShowToast(clearSeconds > 0 ? $"已复制{what}，{clearSeconds} 秒后自动从剪贴板清除" : $"已复制{what}", ToastSeverity.Success);
        if (saving || !entries.Contains(entry)) return;

        var previous = entry.LastCopied;
        var stampedAt = DateTime.Now;
        entry.LastCopied = stampedAt;
        if (Current == entry) UpdateMeta(entry);

        if (!await TryPersistAsync(currentVault, entries.ToList(), generation, rotateBackup: false))
        {
            if (generation != lockGeneration || vault != currentVault) return;
            if (entry.LastCopied == stampedAt)
            {
                entry.LastCopied = previous;
                if (Current == entry) UpdateMeta(entry);
            }
            ShowToast("已复制，但未能保存复制时间。", ToastSeverity.Error);
        }
    }

    void CopyKey(ApiEntry entry) => CopySecret(entry, entry.Key, "「" + entry.DisplayName + "」的 Key");
    void CopyKeyClick(object sender, RoutedEventArgs e) { if (Current is { } x) CopyKey(x); }
    void CopyPowerShellClick(object sender, RoutedEventArgs e) { if (Current is { } x) CopySecret(x, Snippets.PowerShell(x.EnvVar, x.Key), " PowerShell 命令"); }
    void CopyBashClick(object sender, RoutedEventArgs e) { if (Current is { } x) CopySecret(x, Snippets.Bash(x.EnvVar, x.Key), " Bash 命令"); }
    void CopyDotEnvClick(object sender, RoutedEventArgs e)
    {
        if (Current is not { } x) return;
        try { CopySecret(x, Snippets.DotEnv(x.EnvVar, x.Key), " .env 行"); }
        catch (ArgumentException) { EnvStatus.Text = "可能触发变量展开，无法安全生成 .env 行。"; }
    }

    void ShellClick(object sender, RoutedEventArgs e)
    {
        if (Current is not { } x || vault is null || !EnvActions.IsEnabled) return;
        if (MessageBox.Show(this, $"为新的 PowerShell 窗口设置 {x.EnvVar}？\n\n仅该终端及其子进程继承此变量。锁定密钥匣不会撤销它，用完请关闭这些进程。",
            "临时 PowerShell", MessageBoxButton.OKCancel, MessageBoxImage.Information, MessageBoxResult.Cancel) != MessageBoxResult.OK
            || Current != x || vault is null) return;
        try { using var shell = Process.Start(Snippets.TemporaryShell(x.EnvVar, x.Key)); }
        catch (Exception ex) when (ex is Win32Exception or InvalidOperationException or ArgumentException)
        { EnvStatus.Text = "无法启动系统 PowerShell，请检查系统设置和密钥变量名。"; }
    }

    async void CopyBaseUrlClick(object sender, RoutedEventArgs e)
    {
        if (vault is not { } currentVault || Current is not { } x) return;
        var generation = lockGeneration;
        var baseUrl = x.BaseUrl;
        try { await SecureClipboard.CopyPlainAsync(baseUrl); }
        catch (OperationCanceledException) { return; }
        catch (ExternalException)
        {
            if (generation == lockGeneration && vault == currentVault)
                ShowToast("无法写入剪贴板，请重试。", ToastSeverity.Error);
            return;
        }
        if (generation != lockGeneration || vault != currentVault) return;
        DismissClipboardBanner();
        ShowToast("已复制 Base URL", ToastSeverity.Success);
    }

    async void WriteEnvClick(object sender, RoutedEventArgs e)
    {
        if (Current is not { } entry) return;
        var name = entry.EnvVar;
        var value = entry.Key;
        if (!EnvScanner.IsSecretName(name) || !Snippets.IsKey(value))
        {
            MessageBox.Show(this, "环境变量名只能包含英文字母、数字和下划线，且不能以数字开头。", "密钥匣", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }
        var existing = Environment.GetEnvironmentVariable(name, EnvironmentVariableTarget.User);
        var note = existing is null ? "" : existing.Trim() == value ? "它现在已经是这个值。\n\n" : "这会覆盖它现在的值。\n\n";
        var message = $"把「{entry.DisplayName}」的 Key 写入 Windows 用户环境变量 {name}？\n\n{note}"
            + "注意：环境变量以明文存在注册表（HKCU\\Environment）里，你这个 Windows 账户下运行的程序都能读到。"
            + "写入后，新打开的终端和程序才会看到它。";
        if (MessageBox.Show(this, message, "写入用户环境变量", MessageBoxButton.OKCancel, MessageBoxImage.Warning, MessageBoxResult.Cancel) != MessageBoxResult.OK
            || Current != entry || vault is null) return;

        WriteEnvButton.IsEnabled = false;
        WriteEnvButton.Content = "正在写入…";
        try
        {
            await Task.Run(() => Environment.SetEnvironmentVariable(name, value, EnvironmentVariableTarget.User));
            if (Current == entry) ShowToast($"已写入用户环境变量 {name}，新开的终端生效", ToastSeverity.Success);
        }
        catch (Exception ex) when (ex is SecurityException or UnauthorizedAccessException or ArgumentException)
        {
            if (Current == entry) ShowToast("写入失败，请检查变量及系统权限。", ToastSeverity.Error);
        }
        finally
        {
            WriteEnvButton.Content = "写入用户环境变量";
            WriteEnvButton.IsEnabled = true;
            if (Current == entry) EnvStatus.Text = EnvStatusText(entry);
        }
    }

    void ConsoleLinkClick(object sender, RoutedEventArgs e)
    {
        if (Current is { } x && IsWebUrl(x.ConsoleUrl))
            Process.Start(new ProcessStartInfo(x.ConsoleUrl.Trim()) { UseShellExecute = true });
    }

    async void TestClick(object sender, RoutedEventArgs e)
    {
        if (vault is null || Current is not { } entry) return;
        var snapshot = entry.Clone();
        var target = KeyTester.ConfirmationTarget(snapshot);
        if (target != null && MessageBox.Show(this, $"此地址为自定义地址，或识别信息不一致。继续会把完整 Key 发给\n\n{target}\n\n确认信任此目标并仅测试这一次？",
            "核对接收密钥的服务器", MessageBoxButton.OKCancel, MessageBoxImage.Warning, MessageBoxResult.Cancel) != MessageBoxResult.OK) return;
        if (vault is null || Current != entry) return;
        CancelTest();
        using var cts = testCts = new CancellationTokenSource();
        TestButton.IsEnabled = false;
        TestProgress.Visibility = Visibility.Visible;
        CancelTestButton.Visibility = Visibility.Visible;
        TestResultText.Text = "正在测试…";
        TestResultText.SetResourceReference(ForegroundProperty, "TextFillColorSecondaryBrush");
        try
        {
            var result = await KeyTester.TestAsync(snapshot, cts.Token, confirmedOrigin: target);
            if (cts.IsCancellationRequested) return;
            TestResultText.Text = (result.Ok ? "✓ " : "✗ ") + result.Message;
            TestResultText.SetResourceReference(ForegroundProperty, result.Ok ? "SystemFillColorSuccessBrush" : "SystemFillColorCriticalBrush");
        }
        catch (OperationCanceledException) { }
        finally
        {
            if (testCts == cts)
            {
                testCts = null;
                TestProgress.Visibility = Visibility.Collapsed;
                CancelTestButton.Visibility = Visibility.Collapsed;
                TestButton.IsEnabled = Current is { } c && KeyTester.CanTest(c);
            }
        }
    }

    void CancelTestClick(object sender, RoutedEventArgs e)
    {
        CancelTest();
        TestResultText.Text = "已取消测试";
        TestResultText.SetResourceReference(ForegroundProperty, "TextFillColorSecondaryBrush");
    }

    void CancelTest()
    {
        testCts?.Cancel();
        testCts = null;
        TestProgress.Visibility = Visibility.Collapsed;
        CancelTestButton.Visibility = Visibility.Collapsed;
        TestButton.IsEnabled = Current is { } c && KeyTester.CanTest(c);
    }

    void DeleteClick(object sender, RoutedEventArgs e) { if (Current is { } x) DeleteEntry(x); }

    async void DeleteEntry(ApiEntry entry)
    {
        if (vault is null || draft is not null || saving || !entries.Contains(entry)) return;
        if (MessageBox.Show(this, $"删除「{entry.DisplayName}」？删除后无法恢复。", "删除 API Key",
                MessageBoxButton.OKCancel, MessageBoxImage.Warning, MessageBoxResult.Cancel) != MessageBoxResult.OK
            || vault is not { } currentVault || draft is not null || saving || !entries.Contains(entry)) return;
        int index = Math.Max(0, view.IndexOf(entry));
        var next = entries.Where(x => x != entry).ToList();
        await RunGuardedPersistAsync(currentVault, next, () =>
        {
            entries.Remove(entry);
            RefreshList();
            EnsureSelection(index);
            ShowToast("已删除「" + entry.DisplayName + "」");
        });
    }

    // ───────────────────────── add / edit ─────────────────────────

    void AddClick(object sender, RoutedEventArgs e) => BeginEdit(null);
    void EditClick(object sender, RoutedEventArgs e) { if (Current is { } x) BeginEdit(x); }
    void DuplicateClick(object sender, RoutedEventArgs e) { if (Current is { } x) BeginDuplicate(x); }
    void BeginDuplicate(ApiEntry entry) => BeginEdit(null, restoredDraft: entry.CreateDuplicateDraft(), restoredBaseline: new ApiEntry());

    void BeginEdit(ApiEntry? entry, ApiEntry? restoredDraft = null, ApiEntry? restoredBaseline = null, bool recovered = false)
    {
        if (vault is null || saving) return;
        CancelTest();
        editing = entry;
        editBaseline = restoredBaseline?.Clone() ?? entry?.Clone() ?? new ApiEntry();
        draft = restoredDraft ?? entry?.Clone() ?? new ApiEntry();
        HideKey();
        SetEditKeyRevealed(false);
        fill = new DraftFill(draft);
        SetPassword(draft.Key);
        draft.PropertyChanged += DraftChanged;
        EditView.DataContext = draft;
        EditTitle.Text = entry is null ? "新增 API Key" : "编辑「" + entry.DisplayName + "」";
        RecoveryBanner.Visibility = Shown(recovered);
        ShowEditError(null);
        KeyGuessHint.Visibility = Visibility.Collapsed;
        UpdateInteractionState();
        EmptyView.Visibility = DetailView.Visibility = Visibility.Collapsed;
        EditView.Visibility = Visibility.Visible;
        EditView.ScrollToTop();
        Dispatcher.BeginInvoke(() => (entry is null ? (Control)KeyInput : NameInput).Focus(), DispatcherPriority.Input);
    }

    void DismissRecoveryClick(object sender, RoutedEventArgs e) => RecoveryBanner.Visibility = Visibility.Collapsed;

    void ShowEditError(string? message)
    {
        EditError.Text = message ?? "";
        EditError.Visibility = Visibility.Visible;
        EditErrorBanner.Visibility = Shown(!string.IsNullOrEmpty(message));
    }

    void DraftChanged(object? sender, PropertyChangedEventArgs e)
    {
        ShowEditError(null);
        if (fill is null) return;
        fill.Changed(e.PropertyName);
        UpdateFillHint();
    }

    void UpdateFillHint()
    {
        if (fill is null) return;
        KeyGuessHint.Text = fill.Hint;
        KeyGuessHint.Visibility = Shown(fill.Hint.Length > 0);
        KeyGuessHint.SetResourceReference(ForegroundProperty,
            fill.Conflict ? "SystemFillColorCriticalBrush" : "AccentTextFillColorPrimaryBrush");
    }

    void SetEditKeyRevealed(bool revealed)
    {
        settingKey = true;
        try
        {
            if (revealed)
            {
                KeyPlainInput.Text = KeyInput.Password;
                KeyInput.Visibility = Visibility.Collapsed;
                KeyPlainInput.Visibility = Visibility.Visible;
            }
            else
            {
                if (editKeyRevealed) KeyInput.Password = KeyPlainInput.Text;
                KeyPlainInput.Visibility = Visibility.Collapsed;
                KeyInput.Visibility = Visibility.Visible;
            }
            editKeyRevealed = revealed;
        }
        finally { settingKey = false; }
        EditKeyRevealGlyph.Text = revealed ? "\uED1A" : "\uE890";
        EditKeyRevealButton.ToolTip = revealed ? "隐藏" : "显示";
    }

    void ToggleEditKeyRevealClick(object sender, RoutedEventArgs e)
    {
        SetEditKeyRevealed(!editKeyRevealed);
        if (editKeyRevealed)
        {
            KeyPlainInput.Focus();
            KeyPlainInput.CaretIndex = KeyPlainInput.Text.Length;
        }
        else
        {
            KeyInput.Focus();
        }
    }

    void SetPassword(string value)
    {
        settingKey = true;
        try
        {
            KeyInput.Password = value;
            KeyPlainInput.Text = value;
        }
        finally { settingKey = false; }
    }

    void KeyInputChanged(object sender, RoutedEventArgs e)
    {
        if (settingKey || fill is null) return;
        fill.SetKey(KeyInput.Password);
        ShowEditError(null);
        UpdateFillHint();
    }

    void KeyPlainInputChanged(object sender, TextChangedEventArgs e)
    {
        if (settingKey || fill is null) return;
        settingKey = true;
        try { KeyInput.Password = KeyPlainInput.Text; }
        finally { settingKey = false; }
        fill.SetKey(KeyPlainInput.Text);
        ShowEditError(null);
        UpdateFillHint();
    }

    void FillFrom(EnvCandidate item)
    {
        if (fill is null) return;
        SetPassword(item.Value);
        fill.SetKey(item.Value, item.Name);
        ShowEditError(null);
        UpdateFillHint();
    }

    void KeyPasting(object sender, DataObjectPastingEventArgs e)
    {
        e.CancelCommand(); // PasswordBox must never silently truncate a batch at its first newline.
        if (vault is null || draft is null) return;
        var text = e.DataObject.GetData(DataFormats.UnicodeText, autoConvert: false) as string ?? "";
        var paste = SmartPaste.Parse(text, entries);
        if (paste.Error == null && paste.Candidates.Count == 1 && paste.Skipped + paste.Repeated == 0)
        {
            FillFrom(paste.Candidates[0]);
            return;
        }
        ShowEditError(paste.Error ?? "检测到多条内容。请退出编辑后按 Ctrl+Shift+V 预览批量导入。");
    }

    async void PasteClick(object sender, RoutedEventArgs e)
    {
        if (vault is not { } currentVault || draft != null || saving) return;
        var generation = lockGeneration;
        string text;
        try { text = await SecureClipboard.ReadPasteAsync(); }
        catch (OperationCanceledException) { return; }
        catch (ExternalException)
        {
            if (generation == lockGeneration && vault == currentVault)
                ShowToast("剪贴板暂时不可用，请重试。", ToastSeverity.Error);
            return;
        }
        if (generation != lockGeneration || vault != currentVault || draft != null || saving) return;
        var paste = SmartPaste.Parse(text, entries);
        if (paste.Error != null) { ShowToast(paste.Error, ToastSeverity.Error); return; }
        if (paste.Candidates.Count == 1 && paste.Repeated + paste.Skipped == 0)
        {
            var item = paste.Candidates[0];
            if (item.AlreadyStored)
            {
                Select(entries.First(x => x.Key.Trim() == item.Value));
                ShowToast("这个 Key 已保存，已定位到原条目。", ToastSeverity.Info);
                return;
            }
            BeginEdit(null);
            FillFrom(item);
        }
        else ReviewImport(paste.Candidates, paste);
    }

    string? Validate(ApiEntry d)
    {
        var key = d.Key.Trim();
        if (key.Length == 0) return "API Key 不能为空。";
        if (!Snippets.IsKey(key)) return "Key 须为单行 ASCII 字符，不能含空格，最长 16 KiB。";
        if (d.BaseUrl.Trim().Length > 0 && !IsWebUrl(d.BaseUrl)) return "请使用 HTTPS Base URL 或本机地址，去掉账号、查询参数和片段。";
        if (d.ConsoleUrl.Trim().Length > 0 && !IsWebUrl(d.ConsoleUrl)) return "请使用 HTTPS 控制台网址，去掉账号、查询参数和片段。";
        if (d.EnvVar.Trim().Length > 0 && !Snippets.IsValidName(d.EnvVar.Trim())) return "环境变量名只能包含英文字母、数字和下划线，且不能以数字开头。";
        var twin = entries.FirstOrDefault(x => x != editing && x.Key.Trim() == key);
        if (twin is not null) return $"这个 Key 已经保存在「{twin.DisplayName}」里了。";
        return null;
    }

    async void SaveEditClick(object sender, RoutedEventArgs e) => await TrySaveDraftAsync();

    async Task<bool> TrySaveDraftAsync()
    {
        if (draft is null || vault is not { } currentVault || saving) return false;
        ShowEditError(null);
        if (Validate(draft) is { } error)
        {
            ShowEditError(error);
            return false;
        }

        bool isNew = editing is null;
        var saved = ApiEntry.ApplyEdit(editing, draft, DateTime.Now);
        var next = entries.ToList();
        var index = editing is null ? -1 : next.IndexOf(editing);
        if (index < 0) next.Add(saved);
        else next[index] = saved;

        return await RunGuardedPersistAsync(currentVault, next, () =>
        {
            if (index < 0) entries.Add(saved);
            else entries[index] = saved;
            EndEdit();
            RefreshList();
            Select(saved);
            ShowToast(isNew ? "已保存「" + saved.DisplayName + "」" : "已更新「" + saved.DisplayName + "」");
        }, onError: () => ShowEditError("保存失败：无法写入密钥库，您的修改已保留，请检查磁盘空间、文件权限及 16 MiB 大小限制后重试。"));
    }

    async Task<bool> ConfirmLeaveDirtyEditAsync()
    {
        if (!IsDraftDirty || draft is null) return true;
        var hasName = draft.Name.Trim().Length > 0 || draft.Provider.Trim().Length > 0;
        var target = editing is not null ? draft.DisplayName : hasName ? draft.DisplayName : null;
        var message = target is not null
            ? $"离开编辑前，是否保存对「{target}」的修改？"
            : "离开编辑前，是否保存当前未保存的新建密钥？";
        var result = MessageBox.Show(this, message, "有未保存的更改",
            MessageBoxButton.YesNoCancel, MessageBoxImage.Warning, MessageBoxResult.Cancel);
        if (vault is null || draft is null) return false;
        return result switch
        {
            MessageBoxResult.Yes => await TrySaveDraftAsync(),
            MessageBoxResult.No => true,
            _ => false,
        };
    }

    async void CancelEditClick(object sender, RoutedEventArgs e)
    {
        if (saving) return;
        if (!await ConfirmLeaveDirtyEditAsync()) return;
        if (draft is not null)
        {
            EndEdit();
            if (EntryList.SelectedItem is ApiEntry entry) ShowDetail(entry);
            else ShowEmpty();
        }
    }

    void EndEdit()
    {
        if (draft is not null) draft.PropertyChanged -= DraftChanged;
        draft = null;
        editBaseline = null;
        fill = null;
        SetEditKeyRevealed(false);
        SetPassword("");
        KeyGuessHint.Text = "";
        ShowEditError(null);
        RecoveryBanner.Visibility = Visibility.Collapsed;
        editing = null;
        EditView.DataContext = null;
        EditView.Visibility = Visibility.Collapsed;
        UpdateInteractionState();
    }

    void UpdateInteractionState()
    {
        bool inEdit = draft is not null;
        SetListEnabled(!inEdit && !saving);
        PinButton.IsEnabled = EditButton.IsEnabled = DuplicateButton.IsEnabled = DeleteButton.IsEnabled = RotationEditButton.IsEnabled = !saving;
        SaveButton.IsEnabled = CancelButton.IsEnabled = !saving;
    }

    void SetListEnabled(bool enabled) =>
        EntryList.IsEnabled = SearchBox.IsEnabled = FilterBar.IsEnabled = ListResetFilterButton.IsEnabled = EmptyResetFilterButton.IsEnabled = AddButton.IsEnabled = PasteButton.IsEnabled = ImportButton.IsEnabled = SettingsButton.IsEnabled = enabled;

    // ───────────────────────── dialogs ─────────────────────────

    void ImportClick(object sender, RoutedEventArgs e)
    {
        if (vault is null || saving) return;
        ReviewImport(EnvScanner.Scan(entries));
    }

    void ReviewImport(List<EnvCandidate> candidates, SmartPaste? paste = null)
    {
        if (vault is null || saving) return;
        var dialog = new ImportWindow(candidates, paste, PersistImportAsync) { Owner = this };
        dialog.ShowDialog();
        if (dialog.RequestedManualAdd && vault is not null && !saving)
            BeginEdit(null);
    }

    async Task<ImportSaveResult> PersistImportAsync(List<EnvCandidate> selected)
    {
        if (vault is not { } currentVault || saving) return ImportSaveResult.Abort;
        var seen = new HashSet<string>(entries.Select(e => e.Key.Trim()), StringComparer.Ordinal);
        var added = selected
            .Where(c => !c.AlreadyStored && seen.Add(c.Value))
            .Select(EnvScanner.ToEntry)
            .ToList();
        if (added.Count == 0) return ImportSaveResult.Ok;

        var next = new List<ApiEntry>(entries.Count + added.Count);
        next.AddRange(entries);
        next.AddRange(added);
        bool failed = false;
        bool saved = await RunGuardedPersistAsync(currentVault, next, () =>
        {
            entries.AddRange(added);
            UpdateListStatus();
            Select(added[0]);
            ShowToast($"已导入 {added.Count} 个 Key");
        }, onError: () => failed = true);
        return saved ? ImportSaveResult.Ok
            : failed ? ImportSaveResult.Fail("保存失败：无法写入密钥库，您的勾选已保留，请检查磁盘空间、文件权限及 16 MiB 大小限制后重试。")
            : ImportSaveResult.Abort; // locked meanwhile
    }

    void SettingsClick(object sender, RoutedEventArgs e)
    {
        if (vault is null || saving) return;
        EntryFilter? requestedFilter = null;
        new SettingsWindow(paths, settings, vault, ReloadFromVault, filter => requestedFilter = filter) { Owner = this }.ShowDialog();
        if (requestedFilter is { } filter) ApplyFilterFromSettings(filter);
    }

    void ReloadFromVault()
    {
        if (vault is null) return;
        CancelTest();
        HideKey();
        if (draft is not null) EndEdit();
        SearchBox.Text = "";
        SetActiveFilter(EntryFilter.All, refresh: false);
        entries.ReplaceAll(vault.Data.Entries);
        UpdateListStatus();
        EnsureSelection();
    }

    void ShowToast(string text, ToastSeverity severity = ToastSeverity.Success)
    {
        ToastText.Text = text;
        (ToastGlyph.Text, var brushKey) = severity switch
        {
            ToastSeverity.Info => ("\uE946", "AccentTextFillColorPrimaryBrush"),
            ToastSeverity.Error => ("\uE783", "SystemFillColorCriticalBrush"),
            _ => ("\uE73E", "SystemFillColorSuccessBrush"),
        };
        ToastGlyph.SetResourceReference(ForegroundProperty, brushKey);
        Toast.Visibility = Visibility.Visible;
        toastTimer.Stop();
        toastTimer.Start();
    }
}
