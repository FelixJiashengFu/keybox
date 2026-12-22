using System.IO;
using System.Threading;
using KeyBox.Core;

static class QuickUnlockChecks
{
    public static async Task RunAsync(Action<string, bool> check, string tmp)
    {
        var paths = new DataPaths(Path.Combine(tmp, "quick-unlock-async"));
        Directory.CreateDirectory(paths.Dir);

        var initial = Vault.Create(paths.Vault, "quick-unlock-pass", iterations: 100_000);
        initial.Data.Entries.Add(new ApiEntry { Name = "OpenAI", Provider = "OpenAI", Key = "sk-proj-quickunlock1234" });
        initial.Save();
        DeviceUnlock.Enable(paths, initial);
        initial.Close();

        // Verify DeviceUnlock.TryOpen executes off the calling thread when offloaded via Task.Run.
        int callerThreadId = Environment.CurrentManagedThreadId;
        var (workerThreadId, workerIsPool, opened) = await Task.Run(() =>
            (Environment.CurrentManagedThreadId, Thread.CurrentThread.IsThreadPoolThread, DeviceUnlock.TryOpen(paths)));
        check("quick unlock runs off caller thread via Task.Run",
            workerThreadId != callerThreadId && workerIsPool && opened is not null && opened.Data.Entries.Count == 1);
        opened?.Close();

        // Verify stale lockGeneration closes the opened vault immediately without unlocking.
        int lockGeneration = 0;
        int generation = lockGeneration;
        using var entered = new ManualResetEventSlim();
        using var release = new ManualResetEventSlim();
        var pending = Task.Run(() =>
        {
            entered.Set();
            release.Wait();
            return DeviceUnlock.TryOpen(paths);
        });
        entered.Wait();
        lockGeneration++; // simulated lock or window close while background unlock is in flight
        release.Set();
        var staleOpened = await pending;
        bool unlocked = false;
        if (generation != lockGeneration) staleOpened?.Close();
        else if (staleOpened is not null) unlocked = true;
        check("stale quick unlock closes opened vault without unlocking",
            !unlocked && staleOpened is not null && !staleOpened.IsOpen && staleOpened.Data.Entries.Count == 0);

        // Verify stale device key after password change fails cleanly off-thread and removes device.key.
        var rekeyed = Vault.Open(paths.Vault, "quick-unlock-pass");
        using (var pendingKey = Vault.PrepareKey("quick-unlock-pass-2"))
            rekeyed.Rekey(pendingKey);
        rekeyed.Close();
        var afterRekey = await Task.Run(() => DeviceUnlock.TryOpen(paths));
        check("stale device key returns null off-thread and disables quick unlock",
            afterRekey is null && !DeviceUnlock.IsEnabled(paths));
    }
}
