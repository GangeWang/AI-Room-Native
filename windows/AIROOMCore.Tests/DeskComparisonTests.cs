using AIROOMApp.ViewModels;
using AIROOMCore;
using Xunit;

namespace AIROOMCore.Tests;

public sealed class DeskComparisonTests : IDisposable
{
    readonly string root = Path.Combine(Path.GetTempPath(), $"compare-{Guid.NewGuid():N}");
    readonly Guid topic = Guid.NewGuid();
    readonly DeskWorkspace desk;
    readonly string source;
    readonly string copy;

    public DeskComparisonTests()
    {
        source = Path.Combine(root, "source");
        Directory.CreateDirectory(source);
        File.WriteAllText(Path.Combine(source, "note.txt"), "original");
        desk = new DeskWorkspace(Path.Combine(root, "desk"));
        copy = desk.Staging.Prepare(topic, source);
    }

    [Fact]
    public void WorkspaceReasonsFollowTheSelectedLanguageWithoutTranslatingPaths()
    {
        const string name = @"交接\Draft: 找不到工作區：v2.txt";
        const string prefix = "Could not compare the task copy. Changes are unknown. ";
        const string chinese = "無法比對工作副本，尚未確認變更。";
        void Check(WorkspaceError error, string english, string zh)
        {
            var comparison = new DeskComparison([new("old.txt", ChangeKind.Modified)], error);
            Assert.Equal(prefix + english, comparison.Describe(InterfaceLanguage.English));
            Assert.Equal(chinese + zh, comparison.Describe(InterfaceLanguage.ZhTW));
            Assert.Equal(prefix + english, comparison.Describe(InterfaceLanguage.English));
            Assert.Equal(zh, error.Message);
            Assert.Same(error, comparison.Failure);
            Assert.False(comparison.CanApply);
            Assert.True(comparison.BlocksFolderChange);
        }
        Check(WorkspaceError.UnsafeFile(name), $"Links, special files and unsafe paths are not allowed: {name}",
            $"不允許符號連結、特殊檔案或不安全路徑：{name}");
        Check(WorkspaceError.ExceedsLimit(name), $"Project exceeds the copy limit: {name}", $"專案超出安全複製限制：{name}");
        Check(WorkspaceError.Missing(name), $"Workspace not found: {name}", $"找不到工作區：{name}");
        Check(WorkspaceError.Conflict([name, "second.txt"]), $"The original folder has changed. No files were written: {name}, second.txt",
            $"原資料夾已有異動，未寫入：{name}, second.txt");
        Check(WorkspaceError.InvalidPhase, "This action is unavailable at the current stage.", "目前狀態不允許此操作");
    }

    [Fact]
    public void MissingCopyCanBeDescribedInEitherLanguageAndComparedAgain()
    {
        File.WriteAllText(Path.Combine(copy, "note.txt"), "draft");
        var earlier = DeskComparison.Read(desk, topic);
        var saved = Path.Combine(root, "temporarily-moved");
        Directory.Move(copy, saved);
        var missing = DeskComparison.Read(desk, topic, earlier);
        Assert.IsType<WorkspaceError>(missing.Failure);
        Assert.Equal($"Could not compare the task copy. Changes are unknown. Workspace not found: {copy}",
            missing.Describe(InterfaceLanguage.English));
        Assert.Equal($"無法比對工作副本，尚未確認變更。找不到工作區：{copy}", missing.Describe(InterfaceLanguage.ZhTW));
        Assert.False(missing.CanApply);
        Assert.True(missing.BlocksFolderChange);
        Assert.Equal("note.txt", Assert.Single(missing.Changes).Path);
        Assert.Equal("original", File.ReadAllText(Path.Combine(source, "note.txt")));

        Directory.Move(saved, copy);
        var restored = DeskComparison.Read(desk, topic, missing);
        Assert.Null(restored.Failure);
        Assert.True(restored.CanApply);
        Assert.Equal("Changed files in the task copy: 1", restored.Describe(InterfaceLanguage.English));
        Assert.Equal("工作副本有 1 個檔案變更", restored.Describe(InterfaceLanguage.ZhTW));
        Assert.Single(desk.Apply(topic, source));
        Assert.Equal("draft", File.ReadAllText(Path.Combine(source, "note.txt")));
    }

    [Fact]
    public void FolderGuardsDoNotTreatExplanationsAsFilenames()
    {
        var stage = desk.Staging;
        var project = Assert.Throws<WorkspaceError>(() => stage.Prepare(Guid.NewGuid(), stage.Storage));
        var existing = Assert.Throws<WorkspaceError>(() => stage.Prepare(topic, source));
        var nested = Assert.Throws<WorkspaceError>(() => stage.Apply(topic, copy));
        void Check(WorkspaceError error, string reason, string english)
        {
            Assert.Equal($"不允許符號連結、特殊檔案或不安全路徑：{reason}", error.Message);
            Assert.Equal(error.Message, error.Describe(InterfaceLanguage.ZhTW));
            Assert.Equal(english, error.Describe(InterfaceLanguage.English));
        }
        Check(project, "專案與工作副本存放位置不能互相包含", "The project folder and task copy storage cannot contain each other.");
        Check(existing, "已有同一工作區，拒絕覆寫", "A workspace already exists. It was not overwritten.");
        Check(nested, "來源與工作副本路徑互相包含", "The original folder and task copy storage cannot contain each other.");
        Assert.Equal("original", File.ReadAllText(Path.Combine(copy, "note.txt")));
        Assert.Equal("original", File.ReadAllText(Path.Combine(source, "note.txt")));
    }

    [Fact]
    public void SensitiveFileAddedAfterComparisonBlocksApplyInTheCurrentLanguage()
    {
        File.WriteAllText(Path.Combine(copy, "note.txt"), "draft");
        var previous = DeskComparison.Read(desk, topic);
        Assert.True(previous.CanApply);
        var relative = Path.Combine("專案", ".env");
        Directory.CreateDirectory(Path.Combine(copy, "專案"));
        var blocked = Path.Combine(copy, relative);
        File.WriteAllText(blocked, "fixture-only");

        var failure = Assert.Throws<NativeCLIError>(() => desk.Apply(topic, source));
        Assert.Equal(relative, failure.BlockedPath);
        var comparison = DeskComparison.Read(desk, topic, previous);
        Assert.False(comparison.CanApply);
        Assert.True(comparison.BlocksFolderChange);
        Assert.Same(previous.Changes, comparison.Changes);
        const InterfaceLanguage en = InterfaceLanguage.English, zh = InterfaceLanguage.ZhTW;
        var english = $"Sensitive path blocked: {relative}";
        var chinese = $"禁止存取機密檔案：{relative}";
        Assert.Equal($"Could not apply the changes. Check for conflicts. {english}", WorkspaceNotice.WriteFailure(failure, en));
        Assert.Equal($"拒絕寫入，請檢查差異及衝突：{chinese}", WorkspaceNotice.WriteFailure(failure, zh));
        Assert.Equal(english, WorkspaceNotice.Failure(failure, en));
        Assert.Equal(chinese, WorkspaceNotice.Failure(failure, zh));
        Assert.Equal($"Could not compare the task copy. Changes are unknown. {english}", WorkspaceNotice.Describe(comparison, en));
        Assert.Equal($"無法比對工作副本，尚未確認變更。{chinese}", WorkspaceNotice.Describe(comparison, zh));
        Assert.Equal("original", File.ReadAllText(Path.Combine(source, "note.txt")));
        Assert.False(File.Exists(Path.Combine(source, relative)));
        Assert.Equal("fixture-only", File.ReadAllText(blocked));

        File.Delete(blocked);
        Assert.True(DeskComparison.Read(desk, topic, comparison).CanApply);
        Assert.Single(desk.Apply(topic, source));
        Assert.Equal("draft", File.ReadAllText(Path.Combine(source, "note.txt")));
    }

    [Fact]
    public void ApplyNoticesKeepRecoveryInstructionsAndUnstructuredErrors()
    {
        const InterfaceLanguage en = InterfaceLanguage.English;
        var recovery = new WorkspaceRecoveryException(@"D:\備份\copy");
        var cleanup = new WorkspaceCleanupPendingException();
        Assert.Equal($"Recovery required. Move this backup folder to a safe location and check the original files before retrying. {recovery.BackupPath}",
            WorkspaceNotice.WriteFailure(recovery, en));
        Assert.Equal("Temporary files from the previous write are still in use. Close any apps using them and try again.",
            WorkspaceNotice.WriteFailure(cleanup, en));
        var plain = new NativeCLIError("Original text: Sensitive path blocked");
        Assert.Equal(plain.Message, WorkspaceNotice.Failure(plain, en));
        Assert.Equal(plain.Message, WorkspaceNotice.Failure(plain, InterfaceLanguage.ZhTW));
        Assert.Equal("Workspace not found: work", WorkspaceNotice.Failure(WorkspaceError.Missing("work"), en));
    }

    [Fact]
    public void BlockedFilesPreventApplyAndFolderChangeUntilRechecked()
    {
        File.WriteAllText(Path.Combine(copy, "note.txt"), "changed");
        File.WriteAllText(Path.Combine(copy, ".env"), "fixture-only");
        var blocked = DeskComparison.Read(desk, topic);
        Assert.NotNull(blocked.Failure);
        Assert.False(blocked.CanApply);
        Assert.True(blocked.BlocksFolderChange);
        Assert.Contains(".env", blocked.Describe(InterfaceLanguage.ZhTW));
        Assert.Contains(".env", blocked.Describe(InterfaceLanguage.English));
        Assert.DoesNotContain("禁止", blocked.Describe(InterfaceLanguage.English));
        Assert.Equal("original", File.ReadAllText(Path.Combine(source, "note.txt")));
        File.Delete(Path.Combine(copy, ".env"));
        var result = DeskComparison.Read(desk, topic, blocked);
        Assert.Null(result.Failure);
        Assert.True(result.CanApply);
        Assert.Equal("note.txt", Assert.Single(result.Changes).Path);
        Assert.Single(desk.Apply(topic, source));
        Assert.Equal("changed", File.ReadAllText(Path.Combine(source, "note.txt")));
    }

    [Fact]
    public void FailedComparisonStillAllowsUndoWithoutLosingTheFirstRound()
    {
        var note = Path.Combine(copy, "note.txt");
        var blocked = Path.Combine(copy, ".env");
        desk.BeginRound(topic, MemberID.Codex, source);
        File.WriteAllText(note, "first");
        desk.BeginRound(topic, MemberID.Codex, source);
        File.WriteAllText(note, "second");
        File.WriteAllText(blocked, "fixture-only");
        var failure = DeskComparison.Read(desk, topic);
        Assert.NotNull(failure.Failure);
        Assert.False(failure.CanApply);
        Assert.True(desk.CanUndo(topic));

        desk.UndoRound(topic, MemberID.Codex, source);

        Assert.Equal("first", File.ReadAllText(note));
        Assert.False(File.Exists(blocked));
        Assert.False(desk.CanUndo(topic));
        var recovered = DeskComparison.Read(desk, topic, failure);
        Assert.Null(recovered.Failure);
        Assert.True(recovered.CanApply);
        Assert.Equal("note.txt", Assert.Single(recovered.Changes).Path);
        Assert.Equal("original", File.ReadAllText(Path.Combine(source, "note.txt")));
        Assert.False(File.Exists(Path.Combine(source, ".env")));
    }

    [Fact]
    public void LosingTheCopyDoesNotShowAStaleListAsActionable()
    {
        File.WriteAllText(Path.Combine(copy, "note.txt"), "changed");
        var earlier = DeskComparison.Read(desk, topic);
        var saved = Path.Combine(root, "saved-copy");
        Directory.Move(copy, saved);
        var missing = DeskComparison.Read(desk, topic, earlier);
        Assert.NotNull(missing.Failure);
        Assert.True(missing.BlocksFolderChange);
        Assert.False(missing.CanApply);
        Assert.Equal(earlier.Changes, missing.Changes);
        Directory.Move(saved, copy);
        desk.Discard(topic);
        var empty = DeskComparison.Read(desk, topic, missing);
        Assert.Null(empty.Failure);
        Assert.False(empty.BlocksFolderChange);
        Assert.Empty(empty.Changes);
    }

    [Fact]
    public void InterruptedRoundPreparationCannotOfferAnIncompleteUndo()
    {
        var note = Path.Combine(copy, "note.txt");
        File.WriteAllText(note, "keep this draft");
        File.WriteAllText(Path.Combine(copy, ".env"), "fixture-only");
        using (File.Open(note, FileMode.Open, FileAccess.Read, FileShare.None))
        {
            Assert.ThrowsAny<IOException>(() => desk.BeginRound(topic, MemberID.Codex, source));
        }
        Assert.NotNull(DeskComparison.Read(desk, topic).Failure);
        var available = desk.CanUndo(topic);
        var error = Record.Exception(() => desk.UndoRound(topic, MemberID.Codex, source));
        Assert.True(File.Exists(note), "Undo removed the unsaved note after preparation failed.");
        Assert.Equal("keep this draft", File.ReadAllText(note));
        Assert.False(available);
        Assert.IsType<WorkspaceError>(error);
        Assert.Equal("original", File.ReadAllText(Path.Combine(source, "note.txt")));
    }

    [Fact]
    public void UnreadableSnapshotLeavesTheCopyAndTheBaselineIntactForRetry()
    {
        var note = Path.Combine(copy, "note.txt");
        File.WriteAllText(note, "first");
        desk.BeginRound(topic, MemberID.Codex, source);
        File.WriteAllText(note, "second");
        File.WriteAllText(Path.Combine(copy, ".env"), "fixture-only");
        var round = Path.Combine(desk.Root, "rounds", topic.ToString("D"));
        var baseline = Path.Combine(desk.Staging.BaselineDirectory(topic), "note.txt");
        using (File.Open(Path.Combine(round, "baseline", "note.txt"), FileMode.Open, FileAccess.Read, FileShare.None))
        {
            Assert.ThrowsAny<IOException>(() => desk.UndoRound(topic, MemberID.Codex, source));
        }
        Assert.Equal("second", File.ReadAllText(note));
        Assert.Equal("original", File.ReadAllText(baseline));
        Assert.True(File.Exists(Path.Combine(copy, ".env")));
        Assert.True(desk.CanUndo(topic));
        desk.UndoRound(topic, MemberID.Codex, source);
        Assert.Equal("first", File.ReadAllText(note));
        Assert.Equal("original", File.ReadAllText(Path.Combine(source, "note.txt")));
    }

    [Fact]
    public void MissingWorkSnapshotCannotBeUsedAsAnEmptyRound()
    {
        desk.BeginRound(topic, MemberID.Codex, source);
        File.WriteAllText(Path.Combine(copy, "note.txt"), "hold");
        File.WriteAllText(Path.Combine(copy, ".env"), "fixture-only");
        var snapshot = Path.Combine(desk.Root, "rounds", topic.ToString("D"), "work");
        Directory.Move(snapshot, snapshot + "-saved");
        var available = desk.CanUndo(topic);
        var error = Record.Exception(() => desk.UndoRound(topic, MemberID.Codex, source));
        Assert.True(File.Exists(Path.Combine(copy, "note.txt")), "Missing restore source cleared the working copy.");
        Assert.False(available);
        Assert.IsType<WorkspaceError>(error);
        Assert.Equal("hold", File.ReadAllText(Path.Combine(copy, "note.txt")));
    }

    [Fact]
    public void FailedNextSnapshotPreservesTheLastCompleteRound()
    {
        var note = Path.Combine(copy, "note.txt");
        desk.BeginRound(topic, MemberID.Codex, source);
        File.WriteAllText(note, "first");
        using (File.Open(note, FileMode.Open, FileAccess.Read, FileShare.None))
        {
            Assert.ThrowsAny<IOException>(() => desk.BeginRound(topic, MemberID.Codex, source));
        }
        Assert.Equal("first", File.ReadAllText(note));
        Assert.True(desk.CanUndo(topic));
        desk.UndoRound(topic, MemberID.Codex, source);
        Assert.Equal("original", File.ReadAllText(note));
        AssertNoPendingUpdates();
    }

    [Fact]
    public void LockedOriginalRollsBackPrivateCopiesAndEarlierFileChanges()
    {
        desk.BeginRound(topic, MemberID.Codex, source);
        var note = Path.Combine(source, "note.txt");
        var added = Path.Combine(source, "z-added.txt");
        var work = Path.Combine(copy, "note.txt");
        File.WriteAllText(work, "applied");
        File.WriteAllText(Path.Combine(copy, "z-added.txt"), "new");
        Assert.Equal(2, desk.Apply(topic, source).Count);
        File.WriteAllText(Path.Combine(copy, ".env"), "fixture-only");
        // Readable during conflict checking, but the last replacement cannot move it.
        using (File.Open(added, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            Assert.ThrowsAny<IOException>(() => desk.UndoRound(topic, MemberID.Codex, source));
        }
        Assert.Equal("applied", File.ReadAllText(note));
        Assert.Equal("new", File.ReadAllText(added));
        Assert.Equal("applied", File.ReadAllText(work));
        Assert.True(File.Exists(Path.Combine(copy, ".env")));
        Assert.Equal("applied", File.ReadAllText(Path.Combine(desk.Staging.BaselineDirectory(topic), "note.txt")));
        Assert.True(desk.CanUndo(topic));
        AssertNoPendingUpdates();
        desk.UndoRound(topic, MemberID.Codex, source);
        Assert.Equal("original", File.ReadAllText(note));
        Assert.False(File.Exists(added));
        Assert.False(File.Exists(Path.Combine(copy, ".env")));
        Assert.False(desk.CanUndo(topic));
        AssertNoPendingUpdates();
    }

    [Fact]
    public void MissingSavedOriginalNeverDeletesTheAppliedVersion()
    {
        desk.BeginRound(topic, MemberID.Codex, source);
        File.WriteAllText(Path.Combine(copy, "note.txt"), "applied");
        Assert.Single(desk.Apply(topic, source));
        var saved = Path.Combine(desk.Root, "rounds", topic.ToString("D"), "applied-originals", "note.txt");
        File.Move(saved, saved + "-held");
        Assert.ThrowsAny<IOException>(() => desk.UndoRound(topic, MemberID.Codex, source));
        Assert.Equal("applied", File.ReadAllText(Path.Combine(source, "note.txt")));
        Assert.Equal("applied", File.ReadAllText(Path.Combine(copy, "note.txt")));
        AssertNoPendingUpdates();
        File.Move(saved + "-held", saved);
        desk.UndoRound(topic, MemberID.Codex, source);
        Assert.Equal("original", File.ReadAllText(Path.Combine(source, "note.txt")));
    }

    [Fact]
    public void PersonalRoundStillUndoesWithoutAProjectBaseline()
    {
        var id = Guid.NewGuid();
        var note = Path.Combine(desk.PersonalFolder(MemberID.Codex), "personal.txt");
        File.WriteAllText(note, "old");
        desk.BeginRound(id, MemberID.Codex, "");
        File.WriteAllText(note, "new");
        Assert.True(desk.CanUndo(id));
        desk.UndoRound(id, MemberID.Codex, "");
        Assert.Equal("old", File.ReadAllText(note));
        Assert.False(desk.CanUndo(id));
        AssertNoPendingUpdates();
    }

    [Fact]
    public void MissingBaselineDoesNotTurnAProjectRoundIntoAPersonalUndo()
    {
        desk.BeginRound(topic, MemberID.Codex, source);
        File.WriteAllText(Path.Combine(copy, "note.txt"), "unsaved");
        var snapshot = Path.Combine(desk.Root, "rounds", topic.ToString("D"), "baseline");
        Directory.Move(snapshot, snapshot + "-held");
        Assert.False(desk.CanUndo(topic));
        Assert.Throws<WorkspaceError>(() => desk.UndoRound(topic, MemberID.Codex, source));
        Assert.Equal("unsaved", File.ReadAllText(Path.Combine(copy, "note.txt")));
        Assert.Equal("original", File.ReadAllText(Path.Combine(source, "note.txt")));
        AssertNoPendingUpdates();
    }

    [Fact]
    public void UndoRestoresADeletionButRefusesToOverwriteAnOwnersNewFile()
    {
        desk.BeginRound(topic, MemberID.Codex, source);
        var original = Path.Combine(source, "note.txt");
        var working = Path.Combine(copy, "note.txt");
        File.Delete(working);
        Assert.Equal(ChangeKind.Deleted, Assert.Single(desk.Apply(topic, source)).Kind);
        Assert.False(File.Exists(original));
        File.WriteAllText(original, "owner");
        Assert.Throws<WorkspaceError>(() => desk.UndoRound(topic, MemberID.Codex, source));
        Assert.Equal("owner", File.ReadAllText(original));
        Assert.False(File.Exists(working));
        Assert.True(desk.CanUndo(topic));
        File.Move(original, Path.Combine(root, "owner"));
        desk.UndoRound(topic, MemberID.Codex, source);
        Assert.Equal("original", File.ReadAllText(original));
        Assert.Equal("original", File.ReadAllText(working));
        Assert.Equal("owner", File.ReadAllText(Path.Combine(root, "owner")));
        AssertNoPendingUpdates();
    }

    [Fact]
    public void UndoAfterApplyingRestoresTheComparisonBaseline()
    {
        var note = Path.Combine(copy, "note.txt");
        var baseline = Path.Combine(desk.Staging.BaselineDirectory(topic), "note.txt");
        desk.BeginRound(topic, MemberID.Codex, source);
        File.WriteAllText(note, "applied");
        Assert.Single(desk.Apply(topic, source));
        Assert.Equal("applied", File.ReadAllText(baseline));
        File.WriteAllText(Path.Combine(copy, ".env"), "fixture-only");
        Assert.NotNull(DeskComparison.Read(desk, topic).Failure);

        desk.UndoRound(topic, MemberID.Codex, source);
        Assert.Equal("original", File.ReadAllText(note));
        Assert.Equal("original", File.ReadAllText(baseline));
        Assert.Equal("original", File.ReadAllText(Path.Combine(source, "note.txt")));
        Assert.Empty(desk.Changes(topic));
        AssertNoPendingUpdates();
    }


    void AssertNoPendingUpdates() =>
        Assert.Empty(Directory.EnumerateFileSystemEntries(root, ".airoom-*", SearchOption.AllDirectories));

    public void Dispose() => Directory.Delete(root, true);
}
