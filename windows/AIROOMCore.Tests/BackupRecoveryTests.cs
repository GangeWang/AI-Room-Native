using AIROOMCore;
using System.Security.Cryptography;
using Xunit;

public sealed class BackupRecoveryTests
{
    [Fact]
    public void SafetyBackupMergesOnlyDraftsIntoTheNewerDiskState()
    {
        var root = CoreTests.NewTempDirectory();
        try
        {
            var store = new LocalStateStore(root, new DpapiStateProtector(RandomNumberGenerator.GetBytes(32)));
            var topic = new Conversation(MemberID.Claude) { Draft = "舊草稿" };
            var state = new SavedState { Settings = new NativeSettings { UserName = "新版磁碟設定" }, Conversations = [topic] };
            store.Save(state);
            var backup = store.Backup(drafts: [new(topic.Id, topic.Agent, topic.Title, false, "目前草稿", [])]);
            Assert.Equal("舊草稿", store.Load().Conversations[0].Draft);
            var restored = store.Restore(backup);
            Assert.Equal("新版磁碟設定", restored.Settings.UserName);
            Assert.Equal("目前草稿", restored.Conversations[0].Draft);
        }
        finally { CoreTests.TryDelete(root); }
    }

    [Fact]
    public void CorruptCurrentStateNeedsExactConfirmationBeforeRestore()
    {
        var root = CoreTests.NewTempDirectory();
        try
        {
            var store = new LocalStateStore(root, new DpapiStateProtector(RandomNumberGenerator.GetBytes(32)));
            store.Save(new SavedState { Settings = new NativeSettings { UserName = "已驗證備份" } });
            var valid = store.Backup();
            var current = Path.Combine(root, "state.aesgcm");
            File.WriteAllText(current, "無法驗證的原始檔");
            Assert.Throws<IOException>(() => store.Backup());
            var first = Assert.Throws<UnverifiedSafetyBackup>(() => store.Restore(valid));
            Assert.Equal("無法驗證的原始檔", File.ReadAllText(first.BackupPath));
            Assert.Equal("無法驗證的原始檔", File.ReadAllText(current));
            Assert.Contains(store.Backups(), file => file.Unverified && file.Url == first.BackupPath);
            File.WriteAllText(current, "原始內容已再次改變");
            var second = Assert.Throws<UnverifiedSafetyBackup>(() => store.Restore(valid, confirmedUnverifiedBackup: first.BackupPath));
            Assert.NotEqual(first.BackupPath, second.BackupPath);
            Assert.Equal("已驗證備份", store.Restore(valid, confirmedUnverifiedBackup: second.BackupPath).Settings.UserName);
        }
        finally { CoreTests.TryDelete(root); }
    }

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
