using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Threading;

namespace KeyBox.Core;

/// <summary>
/// Copies secrets so that Windows clipboard history (Win+V) and cloud clipboard skip them,
/// and clears the clipboard again after a delay if it still holds what we put there.
/// </summary>
public static class SecureClipboard
{
    const string Marker = "KeyBox.ProtectedCopy";
    static readonly uint markerId = RegisterClipboardFormat(Marker);
    static uint copiedSequence;
    static DispatcherTimer? timer;

    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern uint RegisterClipboardFormat(string name);
    [DllImport("user32.dll")] static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] static extern bool IsClipboardFormatAvailable(uint format);
    [DllImport("user32.dll")] static extern bool OpenClipboard(IntPtr owner);
    [DllImport("user32.dll")] static extern bool EmptyClipboard();
    [DllImport("user32.dll")] static extern bool CloseClipboard();

    public static void Copy(string text, int clearAfterSeconds)
    {
        var data = new DataObject();
        data.SetText(text, TextDataFormat.UnicodeText);
        data.SetData(Marker, new MemoryStream(new byte[4]));
        data.SetData("ExcludeClipboardContentFromMonitorProcessing", new MemoryStream(new byte[4]));
        data.SetData("CanIncludeInClipboardHistory", new MemoryStream(BitConverter.GetBytes(0)));
        data.SetData("CanUploadToCloudClipboard", new MemoryStream(BitConverter.GetBytes(0)));
        Retry(() => Clipboard.SetDataObject(data, copy: true));
        copiedSequence = GetClipboardSequenceNumber();

        timer?.Stop();
        if (clearAfterSeconds <= 0) return;
        timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(clearAfterSeconds) };
        timer.Tick += RetryClear;
        timer.Start();
    }

    public static string ReadPaste()
    {
        var text = "";
        Retry(() => text = Clipboard.GetText(TextDataFormat.UnicodeText));
        return text;
    }

    /// <summary>Returns true if the clipboard still holds the last secret we copied.</summary>
    public static bool StillOwnsClipboard() =>
        copiedSequence != 0 && copiedSequence == GetClipboardSequenceNumber();

    /// <summary>Ordinary copy for things that are not secret (a Base URL).</summary>
    public static void CopyPlain(string text)
    {
        timer?.Stop();
        copiedSequence = 0;
        Retry(() => Clipboard.SetDataObject(text, copy: true));
    }

    /// <summary>Clears the clipboard only if it still contains the last secret we copied.</summary>
    public static void ClearIfOurs()
    {
        timer?.Stop();
        if (copiedSequence == 0) return;
        // Check ownership and clear under the same lock. Don't read someone else's clipboard
        // or hold a second copy of the secret just to test whether the clipboard changed.
        for (int attempt = 0; attempt < 6; attempt++)
        {
            if (OpenClipboard(IntPtr.Zero))
            {
                try
                {
                    if (copiedSequence != GetClipboardSequenceNumber() ||
                        !IsClipboardFormatAvailable(markerId) || EmptyClipboard())
                    {
                        copiedSequence = 0;
                        return;
                    }
                }
                finally { CloseClipboard(); }
            }
            Thread.Sleep(35);
        }
        // Retry later if another program kept it open, including during a lock.
        timer ??= new DispatcherTimer();
        timer.Interval = TimeSpan.FromSeconds(1);
        timer.Tick -= RetryClear;
        timer.Tick += RetryClear;
        timer.Start();
    }

    static void RetryClear(object? sender, EventArgs e) => ClearIfOurs();

    // Another program can hold the clipboard open for a moment (CLIPBRD_E_CANT_OPEN).
    static void Retry(Action action)
    {
        for (int attempt = 0; ; attempt++)
        {
            try { action(); return; }
            catch (ExternalException ex) when (ex.ErrorCode == unchecked((int)0x800401D0) && attempt < 12) { Thread.Sleep(40); }
        }
    }
}
