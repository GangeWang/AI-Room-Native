using AIROOMCore;
using System.Security.Cryptography;
using Xunit;

public sealed class BackupRecoveryTests
{
    [Fact]
    public void LocalBackupKeepsCiphertextAndRestorePausesAutomation()
    {
        var root = CoreTests.NewTempDirectory();
        try
        {
            var store = new LocalStateStore(root, new DpapiStateProtector(RandomNumberGenerator.GetBytes(32)));
            var state = new SavedState
            {
                AutoChat = new AutoChatSettings { Enabled = true },
                DailyOpening = new DailyOpeningSettings { Enabled = true },
                Schedules = [new ScheduledActivity { Enabled = true }],
                SchedulesPaused = false,
            };
            state.Settings.UserName = new string('a', 51 * 1024 * 1024);
            store.Save(state);
            var backup = store.Backup();
            using var saved = File.OpenRead(Path.Combine(root, "state.aesgcm"));
            using var copied = File.OpenRead(backup);
            Assert.True(copied.Length > 50 * 1024 * 1024);
            Assert.Equal(SHA256.HashData(saved), SHA256.HashData(copied));
            saved.Dispose();
            copied.Dispose();
            _ = store.Preview(backup);
            store.Save(new SavedState());
            var restored = store.Restore(backup);
            Assert.Equal(state.Settings.UserName.Length, restored.Settings.UserName.Length);
            Assert.False(restored.AutoChat!.Enabled);
            Assert.False(restored.DailyOpening!.Enabled);
            Assert.False(restored.Schedules![0].Enabled);
            Assert.True(restored.SchedulesPaused);
            Assert.Contains(store.Backups(), item => item.BeforeRestore);
        }
        finally { CoreTests.TryDelete(root); }
    }

    [Fact]
    public void OversizeExternalBackupFailsBeforeItCanReplaceState()
    {
        var root = CoreTests.NewTempDirectory();
        try
        {
            var store = new LocalStateStore(root, new DpapiStateProtector(RandomNumberGenerator.GetBytes(32)));
            store.Save(new SavedState { Settings = new NativeSettings { UserName = "目前資料" } });
            var path = Path.Combine(root, "external.airoombackup");
            using (var file = File.Create(path)) file.SetLength(129L * 1024 * 1024);
            Assert.Throws<PortableExportError>(() => store.Restore(path));
            Assert.Equal("目前資料", store.Load().Settings.UserName);
            Assert.Empty(store.Backups());
        }
        finally { CoreTests.TryDelete(root); }
    }

    [Fact]
    public void ImportCannotOverwriteAnExistingAttachmentWithDifferentBytes()
    {
        var root = CoreTests.NewTempDirectory();
        try
        {
            var store = new LocalStateStore(root, new DpapiStateProtector(RandomNumberGenerator.GetBytes(32)));
            var id = Guid.NewGuid();
            store.StoreAttachment([1, 2, 3], id);
            var incoming = new PortableExport(new SavedState(), new() { [id.ToString("D")] = [4, 5, 6] });

            Assert.Throws<StateProtectionError>(() => store.ImportPortable(incoming));
            Assert.Equal(new byte[] { 1, 2, 3 }, store.LoadAttachment(id));
        }
        finally { CoreTests.TryDelete(root); }
    }
}
