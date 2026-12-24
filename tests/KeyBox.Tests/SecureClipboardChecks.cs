using System.Collections.Concurrent;
using System.Diagnostics;
using System.Runtime.InteropServices;
using KeyBox.Core;

static class SecureClipboardChecks
{
    public static async Task RunAsync(Action<string, bool> check)
    {
        Console.WriteLine("SecureClipboard");

        // 1. CopyAsync, ReadPasteAsync, and CopyPlainAsync succeed after 5 CLIPBRD_E_CANT_OPEN failures
        //    without blocking the calling single-threaded SynchronizationContext between attempts.
        var contention = await RunOnSingleThreadPumpAsync(async pump =>
        {
            var backend = new FakeClipboardBackend();
            var delays = new List<TimeSpan>();
            var controller = new SecureClipboardController(
                backend,
                delayAsync: async (d, ct) =>
                {
                    delays.Add(d);
                    await Task.Delay(5, ct);
                });

            backend.FailNextSetProtected = 5;
            int interleavedFrames = 0;
            bool probeRanBeforeCompletion = false;
            var copyTask = controller.CopyAsync("sk-secret-value", clearAfterSeconds: 0);
            pump.PostFrameProbe(() =>
            {
                interleavedFrames++;
                if (!copyTask.IsCompleted) probeRanBeforeCompletion = true;
            });
            await copyTask;
            bool copyOk = backend.Text == "sk-secret-value"
                && backend.IsProtected
                && backend.SetProtectedAttempts == 6
                && controller.StillOwnsClipboard()
                && delays.Count == 5
                && delays.All(d => d == SecureClipboardController.DefaultRetryDelay)
                && interleavedFrames > 0
                && probeRanBeforeCompletion;

            delays.Clear();
            backend.FailNextGetText = 5;
            var pasted = await controller.ReadPasteAsync();
            bool pasteOk = pasted == "sk-secret-value"
                && backend.GetTextAttempts == 6
                && delays.Count == 5;

            delays.Clear();
            backend.FailNextSetPlain = 5;
            await controller.CopyPlainAsync("https://api.openai.com");
            bool plainOk = backend.Text == "https://api.openai.com"
                && !backend.IsProtected
                && !controller.StillOwnsClipboard()
                && backend.SetPlainAttempts == 6
                && delays.Count == 5;

            bool allOnPumpThread = backend.ThreadIds.All(id => id == pump.ThreadId);
            return (copyOk, pasteOk, plainOk, allOnPumpThread);
        });

        check("CopyAsync succeeds after 5 CLIPBRD_E_CANT_OPEN attempts without blocking caller thread",
            contention.copyOk);
        check("ReadPasteAsync succeeds after 5 CLIPBRD_E_CANT_OPEN attempts",
            contention.pasteOk);
        check("CopyPlainAsync succeeds after 5 CLIPBRD_E_CANT_OPEN attempts",
            contention.plainOk);
        check("all clipboard operations resume on the calling STA/UI thread",
            contention.allOnPumpThread);

        // 2. Exhausting all 12 retries propagates CLIPBRD_E_CANT_OPEN; other errors propagate immediately.
        {
            var backend = new FakeClipboardBackend { FailNextSetProtected = 20 };
            var controller = new SecureClipboardController(backend, delayAsync: (_, _) => Task.CompletedTask);
            bool threwClipbrd = false;
            try { await controller.CopyAsync("sk-fail", 30); }
            catch (ExternalException ex) when (ex.ErrorCode == SecureClipboardController.ClipbrdECantOpen) { threwClipbrd = true; }
            check("CopyAsync throws CLIPBRD_E_CANT_OPEN after 12 retries (13 attempts)",
                threwClipbrd && backend.SetProtectedAttempts == SecureClipboardController.MaxClipboardRetries + 1);

            backend.FailNextGetText = 20;
            bool pasteThrew = false;
            try { await controller.ReadPasteAsync(); }
            catch (ExternalException ex) when (ex.ErrorCode == SecureClipboardController.ClipbrdECantOpen) { pasteThrew = true; }
            check("ReadPasteAsync throws CLIPBRD_E_CANT_OPEN after 12 retries",
                pasteThrew && backend.GetTextAttempts == SecureClipboardController.MaxClipboardRetries + 1);

            backend.NonRetryableErrorOnNextSetPlain = true;
            bool immediateThrow = false;
            try { await controller.CopyPlainAsync("https://example.com"); }
            catch (ExternalException ex) when (ex.ErrorCode != SecureClipboardController.ClipbrdECantOpen) { immediateThrow = true; }
            check("non-CLIPBRD_E_CANT_OPEN ExternalException fails immediately without retrying",
                immediateThrow && backend.SetPlainAttempts == 1);
        }

        // 3. Permanently locked clipboard backs off exponentially and terminates after the retry cap.
        {
            var backend = new FakeClipboardBackend { PermanentlyLocked = true };
            var recordedDelays = new List<TimeSpan>();
            var controller = new SecureClipboardController(
                backend,
                delayAsync: (d, _) => { recordedDelays.Add(d); return Task.CompletedTask; });

            await controller.CopyAsync("sk-locked", clearAfterSeconds: 0);
            bool cleared = await controller.ClearIfOursAsync();
            var expectedDelays = Enumerable.Repeat(SecureClipboardController.DefaultClearRetryDelay, SecureClipboardController.InitialClearAttempts - 1)
                .Concat(SecureClipboardController.DefaultClearBackoffDelays)
                .ToList();

            check("ClearIfOursAsync backs off exponentially and stops after retry cap on locked clipboard",
                !cleared
                && backend.OpenAttempts == SecureClipboardController.InitialClearAttempts + SecureClipboardController.DefaultClearBackoffDelays.Length
                && recordedDelays.SequenceEqual(expectedDelays)
                && backend.EmptyCalls == 0);
        }

        // 4. ClearIfOursAsync checks ownership under OpenClipboard/CloseClipboard lock and stops early on sequence change.
        {
            var backend = new FakeClipboardBackend { FailNextOpen = 3 };
            var controller = new SecureClipboardController(backend, delayAsync: (_, _) => Task.CompletedTask);
            await controller.CopyAsync("sk-clear-on-4", clearAfterSeconds: 0);
            bool cleared = await controller.ClearIfOursAsync();
            check("ClearIfOursAsync clears clipboard once lock frees and closes handle",
                cleared && backend.OpenAttempts == 4 && backend.EmptyCalls == 1 && backend.CloseCalls == 1 && !backend.IsOpen && !controller.StillOwnsClipboard());

            var backend2 = new FakeClipboardBackend { PermanentlyLocked = true };
            int delayCalls = 0;
            var controller2 = new SecureClipboardController(
                backend2,
                delayAsync: (_, _) =>
                {
                    delayCalls++;
                    if (delayCalls == 6) backend2.SimulateExternalCopy("someone-else");
                    return Task.CompletedTask;
                });
            await controller2.CopyAsync("sk-external-overwrite", clearAfterSeconds: 0);
            bool stopped = await controller2.ClearIfOursAsync();
            check("ClearIfOursAsync stops early when clipboard sequence changes externally",
                stopped && backend2.EmptyCalls == 0 && backend2.Text == "someone-else" && !controller2.StillOwnsClipboard());
        }

        // 5. Concurrency: starting CopyAsync or CopyPlainAsync cancels an earlier pending auto-clear.
        {
            var backend = new FakeClipboardBackend();
            var firstAutoClearGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var controller = new SecureClipboardController(
                backend,
                delayAsync: async (d, ct) =>
                {
                    if (d == TimeSpan.FromSeconds(1))
                        await firstAutoClearGate.Task.WaitAsync(ct);
                    else
                        await Task.Delay(Timeout.InfiniteTimeSpan, ct);
                });

            await controller.CopyAsync("sk-first", clearAfterSeconds: 1);
            var firstAutoClear = controller.PendingAutoClearTask!;
            await controller.CopyAsync("sk-second", clearAfterSeconds: 30);
            firstAutoClearGate.TrySetResult();
            await firstAutoClear;
            check("CopyAsync cancels earlier pending auto-clear so newer secret stays intact",
                firstAutoClear.IsCompletedSuccessfully && backend.Text == "sk-second" && backend.EmptyCalls == 0 && controller.StillOwnsClipboard());

            var secondAutoClear = controller.PendingAutoClearTask!;
            await controller.CopyPlainAsync("https://api.deepseek.com");
            await secondAutoClear;
            check("CopyPlainAsync cancels earlier pending auto-clear so plain text stays intact",
                secondAutoClear.IsCompletedSuccessfully && backend.Text == "https://api.deepseek.com" && backend.EmptyCalls == 0 && !controller.StillOwnsClipboard());
        }

        // 6. Synchronous clear for OnClosed: brief blocking retries, because nothing can retry after exit.
        {
            var backend = new FakeClipboardBackend { PermanentlyLocked = true };
            int delayCount = 0;
            var exitDelays = new List<TimeSpan>();
            var controller = new SecureClipboardController(
                backend,
                delayAsync: (_, ct) =>
                {
                    delayCount++;
                    return Task.Delay(Timeout.InfiniteTimeSpan, ct);
                },
                exitDelay: exitDelays.Add);

            await controller.CopyAsync("sk-shutdown", clearAfterSeconds: 30);
            var pending = controller.PendingAutoClearTask!;
            bool lockedResult = controller.ClearIfOursOnExit();
            await pending;
            check("ClearIfOursOnExit cancels the pending auto-clear and stops after a bounded number of retries",
                !lockedResult && backend.OpenAttempts == SecureClipboardController.InitialClearAttempts
                && exitDelays.Count == SecureClipboardController.InitialClearAttempts - 1
                && exitDelays.Aggregate(TimeSpan.Zero, (sum, d) => sum + d) < TimeSpan.FromMilliseconds(250)
                && delayCount == 1 && pending.IsCompletedSuccessfully);

            backend.PermanentlyLocked = false;
            exitDelays.Clear();
            await controller.CopyAsync("sk-shutdown-busy", clearAfterSeconds: 0);
            backend.FailNextOpen = 2;
            check("ClearIfOursOnExit still clears when another program releases the clipboard a moment later",
                controller.ClearIfOursOnExit() && exitDelays.Count == 2 && backend.EmptyCalls == 1 && !controller.StillOwnsClipboard());

            exitDelays.Clear();
            await controller.CopyAsync("sk-shutdown-ok", clearAfterSeconds: 0);
            check("ClearIfOursOnExit clears a free clipboard without waiting",
                controller.ClearIfOursOnExit() && exitDelays.Count == 0 && backend.EmptyCalls == 2);
        }

        // 7. Real Task.Delay frame-delay check under 12-attempt copy and 6-attempt clear contention.
        var framePerf = await RunOnSingleThreadPumpAsync(async pump =>
        {
            var backend = new FakeClipboardBackend();
            var controller = new SecureClipboardController(backend);
            // Warm up Task.Delay / JIT once before measuring steady-state frame duration.
            await Task.Delay(1);
            await controller.CopyAsync("sk-warmup", clearAfterSeconds: 0);
            await controller.ClearIfOursAsync();
            pump.ResetMax();

            backend.FailNextSetProtected = 11;
            backend.FailNextOpen = 5;
            await controller.CopyAsync("sk-perf-12", clearAfterSeconds: 0);
            bool cleared = await controller.ClearIfOursAsync();
            return (cleared, maxFrameMs: pump.MaxFrameDurationMs);
        });
        // One blocking retry would hold the thread for a whole 35-40 ms delay. Anything well below that is
        // scheduler noise on a busy CI machine, not a blocked UI thread.
        check($"async clipboard retries never block the UI thread for a retry delay ({framePerf.maxFrameMs:F2} ms)",
            framePerf.cleared && framePerf.maxFrameMs < 25.0);
    }

    static Task<T> RunOnSingleThreadPumpAsync<T>(Func<SingleThreadPump, Task<T>> work)
    {
        var tcs = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            var pump = new SingleThreadPump();
            SynchronizationContext.SetSynchronizationContext(pump);
            try
            {
                var task = work(pump);
                task.ContinueWith(_ => pump.Complete(), TaskScheduler.Default);
                pump.RunLoop();
                tcs.SetResult(task.GetAwaiter().GetResult());
            }
            catch (Exception ex)
            {
                tcs.SetException(ex);
            }
            finally
            {
                SynchronizationContext.SetSynchronizationContext(null);
            }
        })
        {
            IsBackground = true,
            Name = "SecureClipboardTestPump"
        };
        thread.Start();
        return tcs.Task;
    }

    sealed class SingleThreadPump : SynchronizationContext
    {
        readonly BlockingCollection<(SendOrPostCallback Callback, object? State)> queue = new();
        public int ThreadId { get; } = Environment.CurrentManagedThreadId;
        public double MaxFrameDurationMs { get; private set; }

        public void ResetMax() => MaxFrameDurationMs = 0;

        public override void Post(SendOrPostCallback d, object? state) => queue.Add((d, state));

        public void PostFrameProbe(Action probe) => Post(_ => probe(), null);

        public void Complete() => queue.CompleteAdding();

        public void RunLoop()
        {
            var sw = new Stopwatch();
            foreach (var (callback, state) in queue.GetConsumingEnumerable())
            {
                sw.Restart();
                callback(state);
                sw.Stop();
                if (sw.Elapsed.TotalMilliseconds > MaxFrameDurationMs)
                    MaxFrameDurationMs = sw.Elapsed.TotalMilliseconds;
            }
        }
    }

    sealed class FakeClipboardBackend : ISecureClipboardBackend
    {
        public string Text { get; private set; } = "";
        public bool IsProtected { get; private set; }
        public uint SequenceNumber { get; private set; } = 1;
        public bool IsOpen { get; private set; }

        public int FailNextSetProtected { get; set; }
        public int FailNextGetText { get; set; }
        public int FailNextSetPlain { get; set; }
        public int FailNextOpen { get; set; }
        public bool PermanentlyLocked { get; set; }
        public bool NonRetryableErrorOnNextSetPlain { get; set; }

        public int SetProtectedAttempts { get; private set; }
        public int GetTextAttempts { get; private set; }
        public int SetPlainAttempts { get; private set; }
        public int OpenAttempts { get; private set; }
        public int EmptyCalls { get; private set; }
        public int CloseCalls { get; private set; }
        public List<int> ThreadIds { get; } = [];

        static ExternalException CantOpen() =>
            new("CLIPBRD_E_CANT_OPEN", SecureClipboardController.ClipbrdECantOpen);

        public void SimulateExternalCopy(string text)
        {
            Text = text;
            IsProtected = false;
            SequenceNumber++;
        }

        public void SetProtectedText(string text)
        {
            ThreadIds.Add(Environment.CurrentManagedThreadId);
            SetProtectedAttempts++;
            if (FailNextSetProtected > 0)
            {
                FailNextSetProtected--;
                throw CantOpen();
            }
            Text = text;
            IsProtected = true;
            SequenceNumber++;
        }

        public string GetText()
        {
            ThreadIds.Add(Environment.CurrentManagedThreadId);
            GetTextAttempts++;
            if (FailNextGetText > 0)
            {
                FailNextGetText--;
                throw CantOpen();
            }
            return Text;
        }

        public void SetPlainText(string text)
        {
            ThreadIds.Add(Environment.CurrentManagedThreadId);
            SetPlainAttempts++;
            if (NonRetryableErrorOnNextSetPlain)
            {
                NonRetryableErrorOnNextSetPlain = false;
                throw new ExternalException("E_FAIL", unchecked((int)0x80004005));
            }
            if (FailNextSetPlain > 0)
            {
                FailNextSetPlain--;
                throw CantOpen();
            }
            Text = text;
            IsProtected = false;
            SequenceNumber++;
        }

        public uint GetSequenceNumber()
        {
            ThreadIds.Add(Environment.CurrentManagedThreadId);
            return SequenceNumber;
        }

        public bool TryOpenClipboard()
        {
            ThreadIds.Add(Environment.CurrentManagedThreadId);
            OpenAttempts++;
            if (PermanentlyLocked) return false;
            if (FailNextOpen > 0)
            {
                FailNextOpen--;
                return false;
            }
            IsOpen = true;
            return true;
        }

        public bool IsMarkerFormatAvailable() => IsProtected;

        public bool EmptyClipboard()
        {
            if (!IsOpen) throw new InvalidOperationException("Clipboard must be open before EmptyClipboard.");
            EmptyCalls++;
            Text = "";
            IsProtected = false;
            SequenceNumber++;
            return true;
        }

        public void CloseClipboard()
        {
            CloseCalls++;
            IsOpen = false;
        }
    }
}
