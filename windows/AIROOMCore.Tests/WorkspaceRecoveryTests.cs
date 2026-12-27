using AIROOMCore;
using Xunit;

namespace AIROOMCore.Tests;

public sealed class WorkspaceRecoveryTests : IDisposable
{
    readonly string root = Directory.CreateTempSubdirectory("airoom-recovery-").FullName;
    readonly Guid topic = Guid.NewGuid();
    readonly DeskWorkspace desk;
    readonly string original;
    string Data => Path.Combine(original, "data");
    string Note => Path.Combine(original, "note.txt");
    string Rollback => Path.Combine(desk.Staging.StageDirectory(topic), "rollback");

    public WorkspaceRecoveryTests()
    {
        original = Directory.CreateDirectory(Path.Combine(root, "owner")).FullName;
        desk = new DeskWorkspace(Path.Combine(root, "desk"));
        File.WriteAllText(Data, "original data");
        File.WriteAllText(Note, "original note");
    }

    string ReplaceFileWithDirectory(string nested)
    {
        desk.BeginRound(topic, MemberID.Codex, original);
        var work = desk.Staging.WorkingDirectory(topic);
        File.Delete(Path.Combine(work, "data"));
        var folder = Directory.CreateDirectory(Path.Combine(work, "data", nested)).FullName;
        var proposal = Path.Combine(folder, "a.txt");
        File.WriteAllText(proposal, "proposal");
        File.WriteAllText(Path.Combine(work, "note.txt"), "edit");
        return proposal;
    }

    [Theory]
    [InlineData("")]
    [InlineData("nested/deep")]
    public void LaterLockRestoresAFileReplacedByAFolder(string nested)
    {
        if (!OperatingSystem.IsWindows()) return;
        var proposal = ReplaceFileWithDirectory(nested);
        using (File.Open(Note, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            var error = Record.Exception(() => desk.Apply(topic, original));
            Assert.True(File.Exists(Data), "The original data file was not restored.");
            Assert.Equal("original data", File.ReadAllText(Data));
            Assert.Equal("original note", File.ReadAllText(Note));
            Assert.IsAssignableFrom<IOException>(error);
            Assert.Equal("proposal", File.ReadAllText(proposal));
            Assert.False(Directory.Exists(Rollback));
        }
        desk.Discard(topic);
        Assert.Equal("original data", File.ReadAllText(Data));
        Assert.Equal("original note", File.ReadAllText(Note));
    }

    [Fact]
    public void IncompleteRestoreReportsTheBackupAndRefusesToDiscardIt()
    {
        var proposal = ReplaceFileWithDirectory("nested");
        var late = Path.Combine(Data, "owner.txt");
        // Deterministic failure after writing the batch, at the same boundary where the
        // desk publishes the baseline. A second writer now owns part of the directory.
        var error = Record.Exception(() => desk.Staging.Apply(topic, original, (_, _) =>
        {
            File.WriteAllText(late, "other writer");
            throw new IOException("publication interrupted");
        }));

        var failure = Assert.IsType<WorkspaceRecoveryException>(error);
        var errors = Assert.IsType<AggregateException>(failure.InnerException);
        Assert.True(errors.InnerExceptions.Count > 1);
        Assert.Equal("publication interrupted", errors.InnerExceptions[0].Message);
        Assert.Equal(Rollback, failure.BackupPath);
        Assert.Equal("other writer", File.ReadAllText(late));
        Assert.Equal("original note", File.ReadAllText(Note));
        Assert.Equal("original data", File.ReadAllText(Path.Combine(Rollback, "data")));
        Assert.Contains(Rollback, failure.Message);
        Assert.Equal("proposal", File.ReadAllText(proposal));
        var reopened = new DeskWorkspace(desk.Root);
        var comparison = DeskComparison.Read(reopened, topic);
        Assert.False(comparison.CanApply);
        Assert.True(comparison.BlocksFolderChange);
        Assert.Equal(Rollback, Assert.IsType<WorkspaceRecoveryException>(comparison.Failure).BackupPath);
        var retry = Assert.Throws<WorkspaceRecoveryException>(() => reopened.Apply(topic, original));
        Assert.Contains(Rollback, retry.Message);
        var discard = Assert.Throws<WorkspaceRecoveryException>(() => reopened.Discard(topic));
        Assert.Contains(Rollback, discard.Message);
        Assert.Equal("original data", File.ReadAllText(Path.Combine(Rollback, "data")));
        Assert.True(reopened.CanUndo(topic));
        Directory.Move(Rollback, Path.Combine(root, "rescued"));
        reopened.Discard(topic);
        Assert.False(reopened.HasCopy(topic));
        Assert.Equal("other writer", File.ReadAllText(late));
        Assert.Equal("original data", File.ReadAllText(Path.Combine(root, "rescued", "data")));
    }

    [Fact]
    public void FailedPublishLeavesPreexistingAndUnrelatedEmptyDirectoriesAlone()
    {
        var existing = Directory.CreateDirectory(Path.Combine(original, "existing")).FullName;
        var work = desk.Staging.Prepare(topic, original);
        var copy = Directory.CreateDirectory(Path.Combine(work, "existing", "new")).FullName;
        File.WriteAllText(Path.Combine(copy, "proposal.txt"), "added");
        var neighbor = Path.Combine(existing, "unrelated");
        Assert.Throws<IOException>(() => desk.Staging.Apply(topic, original, (_, _) =>
        {
            Directory.CreateDirectory(neighbor);
            throw new IOException("stop");
        }));
        Assert.True(Directory.Exists(existing));
        Assert.True(Directory.Exists(neighbor));
        Assert.False(Directory.Exists(Path.Combine(existing, "new")));
        Assert.False(Directory.Exists(Rollback));
    }

    [Fact]
    public void RebaselineRechecksForSensitiveFilesAndKeepsPreviousBaseline()
    {
        var work = desk.Staging.Prepare(topic, original);
        File.WriteAllText(Path.Combine(work, "note.txt"), "edited");
        File.WriteAllText(Path.Combine(work, ".env"), "synthetic");
        Assert.Throws<NativeCLIError>(() => desk.Staging.Rebaseline(topic));
        var baseline = desk.Staging.BaselineDirectory(topic);
        Assert.False(File.Exists(Path.Combine(baseline, ".env")));
        Assert.Equal("original note", File.ReadAllText(Path.Combine(baseline, "note.txt")));
        File.Delete(Path.Combine(work, ".env"));
        desk.Staging.Rebaseline(topic);
        Assert.Empty(desk.Changes(topic));
    }

    [Fact]
    public void ApplyingWithAnIncompleteSnapshotDoesNotWriteAnUndoManifest()
    {
        desk.BeginRound(topic, MemberID.Codex, original);
        var round = Path.Combine(desk.Root, "rounds", topic.ToString("D"));
        Directory.Move(Path.Combine(round, "baseline"), Path.Combine(root, "held"));
        File.WriteAllText(Path.Combine(desk.Staging.WorkingDirectory(topic), "note.txt"), "applied");
        Assert.False(desk.CanUndo(topic));
        Assert.Single(desk.Apply(topic, original));
        Assert.Equal("applied", File.ReadAllText(Note));
        Assert.False(File.Exists(Path.Combine(round, "applied.json")));
        Assert.False(Directory.Exists(Path.Combine(round, "applied-originals")));
        Assert.False(desk.CanUndo(topic));
    }

    [Fact]
    public void MissingDirectoryIsNotReportedAsInUse()
    {
        var absent = Path.Combine(root, "never-created");
        using var update = new DeskSnapshotUpdate();
        update.RetireFolder(absent);
        Assert.Throws<DirectoryNotFoundException>(update.Commit);
        Assert.False(Directory.Exists(absent));
    }

    [Theory]
    [InlineData("tasks")]
    [InlineData("rounds")]
    public void ProjectDeletionChecksForRecoveryBeforeRemovingAnyCopies(string kind)
    {
        var project = new ProjectWorkspace(root, topic);
        var round = Guid.NewGuid();
        var task = Guid.NewGuid();
        var work = project.RoundFolder(round, original);
        var taskCopy = project.TaskFolder(task, round);
        var stage = kind == "tasks" ? project.Tasks.StageDirectory(task) : project.Rounds.StageDirectory(round);
        var backup = Directory.CreateDirectory(Path.Combine(stage, "rollback")).FullName;
        File.WriteAllText(Path.Combine(backup, "only.txt"), "last copy");
        var error = Assert.Throws<WorkspaceRecoveryException>(() => WorkspaceRecovery.DiscardProjectCopies(root, topic));
        Assert.Equal(backup, error.BackupPath);
        Assert.Equal("last copy", File.ReadAllText(Path.Combine(backup, "only.txt")));
        Assert.Equal("original data", File.ReadAllText(Path.Combine(work, "data")));
        Assert.Equal("original data", File.ReadAllText(Path.Combine(taskCopy, "data")));
        Directory.Move(backup, Path.Combine(root, "safe"));
        WorkspaceRecovery.DiscardProjectCopies(root, topic);
        Assert.False(Directory.Exists(Path.Combine(root, "flows", topic.ToString("D"))));
        Assert.Equal("last copy", File.ReadAllText(Path.Combine(root, "safe", "only.txt")));
    }

    [Fact]
    public void LaterEditIsPreservedAndOriginalRemainsInRecovery()
    {
        var copy = desk.Staging.Prepare(topic, original);
        File.WriteAllText(Path.Combine(copy, "data"), "first change");
        File.WriteAllText(Path.Combine(copy, "note.txt"), "edit");
        var error = Assert.Throws<WorkspaceRecoveryException>(() =>
            desk.Staging.Apply(topic, original, (_, _) =>
            {
                File.WriteAllText(Data, "owner update");
                throw new IOException("stop");
            }));
        Assert.Equal("owner update", File.ReadAllText(Data));
        Assert.Equal("original data", File.ReadAllText(Path.Combine(error.BackupPath, "data")));
        Assert.Equal("original note", File.ReadAllText(Note));
        Assert.Throws<WorkspaceRecoveryException>(() => desk.Discard(topic));
    }

    [Fact]
    public void EmptyFolderAddedBySomeoneElseIsNotRemovedToForceARestore()
    {
        ReplaceFileWithDirectory("added");
        var late = Path.Combine(Data, "unrelated");
        Assert.Throws<WorkspaceRecoveryException>(() => desk.Staging.Apply(topic, original, (_, _) =>
        {
            Directory.CreateDirectory(late);
            throw new IOException("stop");
        }));
        Assert.True(Directory.Exists(late));
        Assert.False(Directory.Exists(Path.Combine(Data, "added")));
        Assert.Equal("original data", File.ReadAllText(Path.Combine(Rollback, "data")));
        Assert.Equal("original note", File.ReadAllText(Note));
    }

    public void Dispose() => Directory.Delete(root, recursive: true);
}
