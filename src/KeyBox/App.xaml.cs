using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Windows;
using KeyBox.Core;
using Microsoft.Win32;

namespace KeyBox;

public partial class App : Application
{
    Mutex? instanceMutex;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        Glass.Apply(Resources);
        SystemEvents.UserPreferenceChanged += ThemeChanged;
        var paths = DataPaths.FromArgs(e.Args);

        // One window per vault: two instances saving the same file would overwrite each other.
        var id = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(paths.Dir.ToUpperInvariant())))[..16];
        instanceMutex = new Mutex(true, @"Local\KeyBox-" + id, out bool first);
        if (!first)
        {
            ActivateOtherInstance();
            Shutdown();
            return;
        }

        DispatcherUnhandledException += (_, args) =>
        {
            MessageBox.Show("操作未完成。请检查文件权限或稍后重试。", "密钥匣", MessageBoxButton.OK, MessageBoxImage.Error);
            args.Handled = true;
        };

        MainWindow = new MainWindow(paths);
        MainWindow.Show();
    }

    void ThemeChanged(object sender, UserPreferenceChangedEventArgs e) =>
        Dispatcher.BeginInvoke(() => Glass.Apply(Resources));

    protected override void OnExit(ExitEventArgs e)
    {
        SystemEvents.UserPreferenceChanged -= ThemeChanged;
        instanceMutex?.Dispose();
        base.OnExit(e);
    }

    static void ActivateOtherInstance()
    {
        var self = Process.GetCurrentProcess();
        foreach (var p in Process.GetProcessesByName(self.ProcessName))
        {
            if (p.Id == self.Id || p.MainWindowHandle == IntPtr.Zero) continue;
            // SW_RESTORE also shrinks a maximized window, so only use it to bring back a minimized one.
            if (IsIconic(p.MainWindowHandle)) ShowWindow(p.MainWindowHandle, 9 /* SW_RESTORE */);
            SetForegroundWindow(p.MainWindowHandle);
            return;
        }
    }

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool IsIconic(IntPtr hWnd);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetForegroundWindow(IntPtr hWnd);
}
