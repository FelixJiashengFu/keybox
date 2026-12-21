import AppKit

/// Copies secrets marked as concealed/transient (a convention some clipboard managers
/// honour), and clears the clipboard again after a delay if it still
/// holds what we put there.
@MainActor
enum SecureClipboard {
    static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private static var ourChangeCount: Int?
    private static var clearTask: Task<Void, Never>?

    static func copySecret(_ text: String, clearAfter seconds: Int) -> Bool {
        let pb = NSPasteboard.general
        let item = NSPasteboardItem()
        guard item.setData(Data(), forType: concealed), item.setData(Data(), forType: transient),
              item.setString(text, forType: .string) else { return false }
        clearTask?.cancel()
        ourChangeCount = nil
        pb.clearContents()
        guard pb.writeObjects([item]) else { return false }
        ourChangeCount = pb.changeCount
        guard seconds > 0 else { return true }
        clearTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            if !Task.isCancelled { clearIfOurs() }
        }
        return true
    }

    /// Returns true if the pasteboard still holds the last secret we copied.
    static var stillOwnsClipboard: Bool {
        guard let count = ourChangeCount else { return false }
        return NSPasteboard.general.changeCount == count
    }

    /// Ordinary copy for things that are not secret (a Base URL).
    static func copyPlain(_ text: String) {
        clearTask?.cancel()
        clearTask = nil
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        ourChangeCount = nil
    }

    /// Clears the clipboard only if nobody has copied anything else since our last secret.
    static func clearIfOurs() {
        clearTask?.cancel()
        if let count = ourChangeCount, NSPasteboard.general.changeCount == count {
            NSPasteboard.general.clearContents()
        }
        ourChangeCount = nil
    }
}
