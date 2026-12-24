using System.IO;
using System.Runtime.InteropServices;
using System.Windows;

namespace KeyBox.Core;

/// <summary>
/// Copies secrets so that Windows clipboard history (Win+V) and cloud clipboard skip them,
/// and clears the clipboard again after a delay if it still holds what we put there.
/// </summary>
public static partial class SecureClipboard
{
    const string Marker = "KeyBox.ProtectedCopy";
    static readonly SecureClipboardController controller = new(new Win32ClipboardBackend());

    [LibraryImport("user32.dll", EntryPoint = "RegisterClipboardFormatW", StringMarshalling = StringMarshalling.Utf16)]
    private static partial uint RegisterClipboardFormat(string name);

    [LibraryImport("user32.dll")]
    private static partial uint GetClipboardSequenceNumber();

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool IsClipboardFormatAvailable(uint format);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool OpenClipboard(IntPtr owner);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool EmptyClipboard();

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool CloseClipboard();

    public static Task CopyAsync(string text, int clearAfterSeconds, CancellationToken cancellationToken = default) =>
        controller.CopyAsync(text, clearAfterSeconds, cancellationToken);

    public static Task<string> ReadPasteAsync(CancellationToken cancellationToken = default) =>
        controller.ReadPasteAsync(cancellationToken);

    /// <summary>Returns true if the clipboard still holds the last secret we copied.</summary>
    public static bool StillOwnsClipboard() => controller.StillOwnsClipboard();

    /// <summary>Ordinary copy for things that are not secret (a Base URL).</summary>
    public static Task CopyPlainAsync(string text, CancellationToken cancellationToken = default) =>
        controller.CopyPlainAsync(text, cancellationToken);

    /// <summary>Clears the clipboard asynchronously only if it still contains the last secret we copied.</summary>
    public static Task ClearIfOursAsync(CancellationToken cancellationToken = default) =>
        controller.ClearIfOursAsync(cancellationToken);

    /// <summary>Fast single-attempt synchronous clear for window shutdown when the WPF Dispatcher is stopping.</summary>
    public static void ClearIfOursImmediate() => controller.ClearIfOursImmediate();

    sealed class Win32ClipboardBackend : ISecureClipboardBackend
    {
        uint? markerId;
        uint MarkerId => markerId ??= RegisterClipboardFormat(Marker);

        public void SetProtectedText(string text)
        {
            var data = new DataObject();
            data.SetText(text, TextDataFormat.UnicodeText);
            data.SetData(Marker, new MemoryStream(new byte[4]));
            data.SetData("ExcludeClipboardContentFromMonitorProcessing", new MemoryStream(new byte[4]));
            data.SetData("CanIncludeInClipboardHistory", new MemoryStream(BitConverter.GetBytes(0)));
            data.SetData("CanUploadToCloudClipboard", new MemoryStream(BitConverter.GetBytes(0)));
            Clipboard.SetDataObject(data, copy: true);
        }

        public string GetText() => Clipboard.GetText(TextDataFormat.UnicodeText);

        public void SetPlainText(string text) => Clipboard.SetDataObject(text, copy: true);

        public uint GetSequenceNumber() => GetClipboardSequenceNumber();

        public bool TryOpenClipboard() => OpenClipboard(IntPtr.Zero);

        public bool IsMarkerFormatAvailable() => IsClipboardFormatAvailable(MarkerId);

        public bool EmptyClipboard() => SecureClipboard.EmptyClipboard();

        public void CloseClipboard() => SecureClipboard.CloseClipboard();
    }
}
