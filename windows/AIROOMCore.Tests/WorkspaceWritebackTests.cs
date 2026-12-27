using AIROOMCore;
using Xunit;

namespace AIROOMCore.Tests;

/// The inventory deliberately hides some files. Its absence alone is not permission to replace one.
public sealed class WorkspaceWritebackTests : IDisposable
{
    readonly string root = Directory.CreateTempSubdirectory("airoom-apply-").FullName;
    readonly string original;
    readonly Guid id = Guid.NewGuid();
    readonly DeskWorkspace desk;

    public WorkspaceWritebackTests()
    {
        original = Directory.CreateDirectory(Path.Combine(root, "source")).FullName;
        desk = new DeskWorkspace(Path.Combine(root, "desk"));
    }

    string Begin()
    {
        desk.BeginRound(id, MemberID.Codex, original);
        return desk.WorkingFolder(id, MemberID.Codex, original);
    }

    [Fact]
    public void DeskRefusesAnOmittedLargeFileBeforeAnyWriteOrUndo()
    {
        const string name = "data.json";
        var owner = Path.Combine(original, name);
        var bytes = new byte[2_000_000];
        bytes[0] = 65;
        bytes[^1] = 90;
        File.WriteAllBytes(owner, bytes);
        var work = Begin();
        var added = Path.Combine(work, name);
        Assert.False(File.Exists(added));
        File.WriteAllText(added, "{}");
        File.WriteAllText(Path.Combine(work, "a.txt"), "unrelated");

        var error = Record.Exception(() => desk.Apply(id, original));
        Assert.Equal(2_000_000, new FileInfo(owner).Length);
        Assert.Equal(bytes, File.ReadAllBytes(owner));
        Assert.Contains(name, Assert.IsType<WorkspaceError>(error).Message);
        Assert.False(File.Exists(Path.Combine(original, "a.txt")));
        Assert.Equal("{}", File.ReadAllText(added));
        desk.UndoRound(id, MemberID.Codex, original);
        Assert.Equal(bytes, File.ReadAllBytes(owner));
        Assert.False(File.Exists(Path.Combine(original, "a.txt")));
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void OmittedSensitiveFileIsNotReplacedByAnAddition(bool presentAtStart)
    {
        const string fixture = "PASSWORD = synthetic-test-marker";
        var owner = Path.Combine(original, "notes.txt");
        if (presentAtStart) File.WriteAllText(owner, fixture);
        var work = Begin();
        Assert.False(File.Exists(Path.Combine(work, "notes.txt")));
        if (!presentAtStart) File.WriteAllText(owner, fixture);
        Assert.True(PrivacyGuard.UnsafeContent(owner, new FileInfo(owner).Length));
        File.WriteAllText(Path.Combine(work, "notes.txt"), "local edit");
        var error = Record.Exception(() => desk.Apply(id, original));
        Assert.Equal(fixture, File.ReadAllText(owner));
        Assert.DoesNotContain(fixture, Assert.IsType<WorkspaceError>(error).Message);
        Assert.Equal("local edit", File.ReadAllText(Path.Combine(work, "notes.txt")));
    }

    [Fact]
    public void CaseOnlyRenameOnInsensitiveVolumeRefusesTheEntireBatch()
    {
        var owner = Path.Combine(original, "Note.txt");
        File.WriteAllText(owner, "first version");
        var work = Begin();
        var target = Path.Combine(work, "note.txt");
        File.Move(Path.Combine(work, "Note.txt"), Path.Combine(work, "intermediate"));
        File.Move(Path.Combine(work, "intermediate"), target);
        File.WriteAllText(target, "changed");
        File.WriteAllText(Path.Combine(work, "a.txt"), "other");
        if (!File.Exists(Path.Combine(original, "note.txt")))
        {
            // When these names actually designate different files the rename is unambiguous.
            Assert.Equal(3, desk.Apply(id, original).Count);
            Assert.Equal("changed", File.ReadAllText(Path.Combine(original, "note.txt")));
            return;
        }
        var error = Record.Exception(() => desk.Apply(id, original));
        Assert.Equal("Note.txt", Path.GetFileName(Assert.Single(Directory.GetFiles(original))));
        Assert.Equal("first version", File.ReadAllText(owner));
        Assert.IsType<WorkspaceError>(error);
        Assert.Equal("changed", File.ReadAllText(target));
        desk.UndoRound(id, MemberID.Codex, original);
        Assert.Equal("first version", File.ReadAllText(owner));
    }

    [Fact]
    public void AcceptingMergedTaskRefusesAnOmittedOriginalAndKeepsTheRound()
    {
        var source = Path.Combine(original, "report.txt");
        string text = new('x', 1_048_577);
        File.WriteAllText(source, text);
        var project = new ProjectWorkspace(Path.Combine(root, "projects"), Guid.NewGuid());
        var work = project.RoundFolder(id, original);
        var task = Guid.NewGuid();
        var taskCopy = project.TaskFolder(task, id);
        Assert.False(File.Exists(Path.Combine(work, "report.txt")));
        File.WriteAllText(Path.Combine(taskCopy, "report.txt"), "proposal");
        File.WriteAllText(Path.Combine(taskCopy, "a.txt"), "other");
        Assert.Equal(2, project.MergeTask(task, id).Count);
        var error = Record.Exception(() => project.AcceptRound(id, original));
        Assert.Equal(1_048_577, new FileInfo(source).Length);
        Assert.Equal(text, File.ReadAllText(source));
        Assert.IsType<WorkspaceError>(error);
        Assert.Equal("proposal", File.ReadAllText(Path.Combine(work, "report.txt")));
        Assert.False(File.Exists(Path.Combine(original, "a.txt")));
        File.Move(source, Path.Combine(root, "saved.txt"));
        Assert.Equal(2, project.AcceptRound(id, original).Count);
        Assert.Equal("proposal", File.ReadAllText(source));
        Assert.Equal(text, File.ReadAllText(Path.Combine(root, "saved.txt")));
    }

    [Fact]
    public void OrdinaryAdditionsAndEditsAtTheLimitCanStillBeAppliedAndUndone()
    {
        var path = Path.Combine(original, "note.txt");
        string atLimit = new('z', 1_048_576);
        File.WriteAllText(path, atLimit);
        var work = Begin();
        Assert.Equal(atLimit, File.ReadAllText(Path.Combine(work, "note.txt")));
        File.WriteAllText(Path.Combine(work, "note.txt"), "edit");
        File.WriteAllText(Path.Combine(work, "new.json"), "{}");
        Assert.Equal(2, desk.Apply(id, original).Count);
        Assert.Equal("edit", File.ReadAllText(path));
        Assert.Equal("{}", File.ReadAllText(Path.Combine(original, "new.json")));
        desk.UndoRound(id, MemberID.Codex, original);
        Assert.Equal(atLimit, File.ReadAllText(path));
        Assert.False(File.Exists(Path.Combine(original, "new.json")));
    }

    [Fact]
    public void RefusedAdditionPreservesUndoForAPreviouslyAppliedEdit()
    {
        var owner = Path.Combine(original, "note.txt");
        File.WriteAllText(owner, "original");
        var work = Begin();
        File.WriteAllText(Path.Combine(work, "note.txt"), "applied");
        Assert.Single(desk.Apply(id, original));
        Assert.Empty(desk.Apply(id, original));

        var hidden = Path.Combine(original, "data.json");
        File.WriteAllBytes(hidden, new byte[2_000_000]);
        File.WriteAllText(Path.Combine(work, "data.json"), "{}");
        Assert.Throws<WorkspaceError>(() => desk.Apply(id, original));
        Assert.Equal("applied", File.ReadAllText(owner));
        Assert.Equal(2_000_000, new FileInfo(hidden).Length);
        desk.UndoRound(id, MemberID.Codex, original);
        Assert.Equal("original", File.ReadAllText(owner));
        Assert.Equal(2_000_000, new FileInfo(hidden).Length);
    }

    [Fact]
    public void MergingATaskCannotReplaceAnOmittedFileInTheRound()
    {
        var project = new ProjectWorkspace(Path.Combine(root, "projects"), Guid.NewGuid());
        var work = project.RoundFolder(id, original);
        var target = Path.Combine(work, "data.txt");
        File.WriteAllBytes(target, new byte[2_000_000]);
        var task = Guid.NewGuid();
        var taskCopy = project.TaskFolder(task, id);
        var proposed = Path.Combine(taskCopy, "data.txt");
        Assert.False(File.Exists(proposed));
        File.WriteAllText(proposed, "proposal");
        Assert.Throws<WorkspaceError>(() => project.MergeTask(task, id));
        Assert.Equal(2_000_000, new FileInfo(target).Length);
        Assert.Equal("proposal", File.ReadAllText(proposed));
    }

    [Fact]
    public void BusyUndoManifestRollsBackTheBatchAndKeepsTheLastUndo()
    {
        if (!OperatingSystem.IsWindows()) return;
        var owner = Path.Combine(original, "note.txt");
        File.WriteAllText(owner, "before");
        var work = Begin();
        File.WriteAllText(Path.Combine(work, "note.txt"), "first");
        Assert.Single(desk.Apply(id, original));
        var extra = Path.Combine(work, "extra.txt");
        File.WriteAllText(extra, "second");
        var manifest = Path.Combine(desk.Root, "rounds", id.ToString("D"), "applied.json");
        using (File.Open(manifest, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            Assert.ThrowsAny<IOException>(() => desk.Apply(id, original));
        }
        Assert.False(File.Exists(Path.Combine(original, "extra.txt")));
        Assert.Equal("first", File.ReadAllText(owner));
        Assert.Equal(new FileChange("extra.txt", ChangeKind.Added), Assert.Single(desk.Changes(id)));
        Assert.Equal("second", File.ReadAllText(extra));
        Assert.False(Directory.Exists(Path.Combine(desk.Staging.StageDirectory(id), "rollback")));
        desk.UndoRound(id, MemberID.Codex, original);
        Assert.Equal("before", File.ReadAllText(owner));
        Assert.False(File.Exists(extra));
    }

    [Fact]
    public void LockedOriginalLeavesNoPartialAdditionAndCanBeRetried()
    {
        if (!OperatingSystem.IsWindows()) return;
        var owner = Path.Combine(original, "z.txt");
        File.WriteAllText(owner, "before");
        var work = Begin();
        File.WriteAllText(Path.Combine(work, "a.txt"), "added");
        File.WriteAllText(Path.Combine(work, "z.txt"), "edit");
        using (File.Open(owner, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            Assert.ThrowsAny<IOException>(() => desk.Apply(id, original));
        }
        Assert.Equal("before", File.ReadAllText(owner));
        Assert.False(File.Exists(Path.Combine(original, "a.txt")));
        Assert.Equal(2, desk.Apply(id, original).Count);
        Assert.Equal("edit", File.ReadAllText(owner));
        desk.UndoRound(id, MemberID.Codex, original);
        Assert.Equal("before", File.ReadAllText(owner));
        Assert.False(File.Exists(Path.Combine(original, "a.txt")));
    }

    public void Dispose() => Directory.Delete(root, recursive: true);
}
