using System.Runtime.InteropServices;

namespace KeyBox.Core;

/// <summary>
/// Platform clipboard operations invoked on the WPF STA UI thread by <see cref="SecureClipboardController"/>.
/// </summary>
public interface ISecureClipboardBackend
{
    void SetProtectedText(string text);
    string GetText();
    void SetPlainText(string text);
    uint GetSequenceNumber();
    bool TryOpenClipboard();
    bool IsMarkerFormatAvailable();
    bool EmptyClipboard();
    void CloseClipboard();
}

/// <summary>
/// Coordinates non-blocking clipboard retries, generation-based cancellation, and bounded
/// exponential backoff auto-clear on the calling SynchronizationContext (WPF STA UI thread).
/// </summary>
public sealed class SecureClipboardController
{
    public const int ClipbrdECantOpen = unchecked((int)0x800401D0);
    public const int MaxClipboardRetries = 12;
    public const int InitialClearAttempts = 6;

    public static readonly TimeSpan DefaultRetryDelay = TimeSpan.FromMilliseconds(40);
    public static readonly TimeSpan DefaultClearRetryDelay = TimeSpan.FromMilliseconds(35);
    public static readonly TimeSpan[] DefaultClearBackoffDelays =
    [
        TimeSpan.FromSeconds(1),
        TimeSpan.FromSeconds(2),
        TimeSpan.FromSeconds(4),
        TimeSpan.FromSeconds(8),
        TimeSpan.FromSeconds(15),
        TimeSpan.FromSeconds(15),
        TimeSpan.FromSeconds(15),
        TimeSpan.FromSeconds(15),
        TimeSpan.FromSeconds(15),
        TimeSpan.FromSeconds(15),
    ];

    readonly ISecureClipboardBackend backend;
    readonly Func<TimeSpan, CancellationToken, Task> delayAsync;
    readonly Action<TimeSpan> exitDelay;
    readonly TimeSpan retryDelay;
    readonly TimeSpan clearRetryDelay;
    readonly IReadOnlyList<TimeSpan> clearBackoffDelays;

    uint copiedSequence;
    long operationGeneration;
    CancellationTokenSource? pendingCts;

    public SecureClipboardController(
        ISecureClipboardBackend backend,
        Func<TimeSpan, CancellationToken, Task>? delayAsync = null,
        TimeSpan? retryDelay = null,
        TimeSpan? clearRetryDelay = null,
        IReadOnlyList<TimeSpan>? clearBackoffDelays = null,
        Action<TimeSpan>? exitDelay = null)
    {
        this.backend = backend;
        this.delayAsync = delayAsync ?? ((delay, ct) => Task.Delay(delay, ct));
        this.exitDelay = exitDelay ?? Thread.Sleep;
        this.retryDelay = retryDelay ?? DefaultRetryDelay;
        this.clearRetryDelay = clearRetryDelay ?? DefaultClearRetryDelay;
        this.clearBackoffDelays = clearBackoffDelays ?? DefaultClearBackoffDelays;
    }

    /// <summary>Tracks the currently scheduled auto-clear task, if any (useful for deterministic testing).</summary>
    public Task? PendingAutoClearTask { get; private set; }

    public async Task CopyAsync(string text, int clearAfterSeconds, CancellationToken cancellationToken = default)
    {
        var (generation, opToken) = BeginOperation();
        using var linked = cancellationToken.CanBeCanceled
            ? CancellationTokenSource.CreateLinkedTokenSource(opToken, cancellationToken)
            : null;
        var ct = linked?.Token ?? opToken;

        await RetryAsync(() =>
        {
            backend.SetProtectedText(text);
            copiedSequence = backend.GetSequenceNumber();
        }, ct);

        if (generation != operationGeneration || opToken.IsCancellationRequested)
            return;

        if (clearAfterSeconds > 0)
            PendingAutoClearTask = RunAutoClearAsync(generation, TimeSpan.FromSeconds(clearAfterSeconds), opToken);
    }

    public async Task<string> ReadPasteAsync(CancellationToken cancellationToken = default)
    {
        var text = "";
        await RetryAsync(() => text = backend.GetText(), cancellationToken);
        return text;
    }

    /// <summary>Returns true if the clipboard still holds the last secret we copied.</summary>
    public bool StillOwnsClipboard() =>
        copiedSequence != 0 && copiedSequence == backend.GetSequenceNumber();

    /// <summary>Ordinary copy for things that are not secret (a Base URL).</summary>
    public async Task CopyPlainAsync(string text, CancellationToken cancellationToken = default)
    {
        var (_, opToken) = BeginOperation();
        copiedSequence = 0;
        using var linked = cancellationToken.CanBeCanceled
            ? CancellationTokenSource.CreateLinkedTokenSource(opToken, cancellationToken)
            : null;
        var ct = linked?.Token ?? opToken;

        await RetryAsync(() => backend.SetPlainText(text), ct);
    }

    /// <summary>Clears the clipboard asynchronously only if it still contains the last secret we copied.</summary>
    public async Task<bool> ClearIfOursAsync(CancellationToken cancellationToken = default)
    {
        var (generation, opToken) = BeginOperation();
        if (copiedSequence == 0) return true;

        using var linked = cancellationToken.CanBeCanceled
            ? CancellationTokenSource.CreateLinkedTokenSource(opToken, cancellationToken)
            : null;
        var ct = linked?.Token ?? opToken;

        return await ClearIfOursCoreAsync(generation, ct);
    }

    /// <summary>
    /// Synchronous clear for window shutdown, when no Dispatcher is left to run a later retry. Another
    /// program may hold the clipboard for a moment, and giving up here would leave the secret behind for
    /// good, so retry for a fraction of a second. Nothing is on screen any more to freeze.
    /// </summary>
    public bool ClearIfOursOnExit()
    {
        BeginOperation();
        for (int attempt = 1; ; attempt++)
        {
            if (TryClearIfStillOurs()) return true;
            if (attempt == InitialClearAttempts) return false;
            exitDelay(clearRetryDelay);
        }
    }

    (long Generation, CancellationToken Token) BeginOperation()
    {
        operationGeneration++;
        PendingAutoClearTask = null;
        var previous = pendingCts;
        var next = new CancellationTokenSource();
        pendingCts = next;
        if (previous is not null)
        {
            previous.Cancel();
            previous.Dispose();
        }
        return (operationGeneration, next.Token);
    }

    async Task RunAutoClearAsync(long generation, TimeSpan delay, CancellationToken ct)
    {
        try
        {
            await delayAsync(delay, ct);
            if (generation != operationGeneration || ct.IsCancellationRequested) return;
            await ClearIfOursCoreAsync(generation, ct);
        }
        catch (OperationCanceledException)
        {
            // Cancelled by a newer copy, plain copy, or explicit clear.
        }
    }

    async Task<bool> ClearIfOursCoreAsync(long generation, CancellationToken ct)
    {
        if (copiedSequence == 0) return true;

        for (int attempt = 0; attempt < InitialClearAttempts; attempt++)
        {
            if (generation != operationGeneration || ct.IsCancellationRequested) return false;
            if (TryClearIfStillOurs()) return true;
            if (attempt + 1 < InitialClearAttempts)
            {
                try { await delayAsync(clearRetryDelay, ct); }
                catch (OperationCanceledException) { return false; }
            }
        }

        // Bounded exponential backoff if another program keeps holding the clipboard open.
        foreach (var backoff in clearBackoffDelays)
        {
            if (generation != operationGeneration || ct.IsCancellationRequested) return false;
            if (copiedSequence == 0 || copiedSequence != backend.GetSequenceNumber())
            {
                copiedSequence = 0;
                return true;
            }
            try { await delayAsync(backoff, ct); }
            catch (OperationCanceledException) { return false; }
            if (generation != operationGeneration || ct.IsCancellationRequested) return false;
            if (TryClearIfStillOurs()) return true;
        }

        return false;
    }

    bool TryClearIfStillOurs()
    {
        if (copiedSequence == 0) return true;
        if (copiedSequence != backend.GetSequenceNumber())
        {
            copiedSequence = 0;
            return true;
        }
        // Check ownership and clear under the same lock. Don't read someone else's clipboard
        // or hold a second copy of the secret just to test whether the clipboard changed.
        if (backend.TryOpenClipboard())
        {
            try
            {
                if (copiedSequence != backend.GetSequenceNumber() ||
                    !backend.IsMarkerFormatAvailable() || backend.EmptyClipboard())
                {
                    copiedSequence = 0;
                    return true;
                }
            }
            finally
            {
                backend.CloseClipboard();
            }
        }
        return false;
    }

    // Another program can hold the clipboard open for a moment (CLIPBRD_E_CANT_OPEN).
    async Task RetryAsync(Action action, CancellationToken ct)
    {
        for (int attempt = 0; ; attempt++)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                action();
                return;
            }
            catch (ExternalException ex) when (ex.ErrorCode == ClipbrdECantOpen && attempt < MaxClipboardRetries)
            {
                await delayAsync(retryDelay, ct);
            }
        }
    }
}
