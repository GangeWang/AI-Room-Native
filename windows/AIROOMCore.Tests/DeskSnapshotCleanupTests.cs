using AIROOMCore;
using Xunit;

namespace AIROOMCore.Tests;

public sealed class DeskSnapshotCleanupTests : IDisposable
{
    readonly string root = Directory.CreateTempSubdirectory("airoom-snap-").FullName;
    readonly Guid topic = Guid.NewGuid();
    readonly DeskWorkspace desk;
    readonly string original, note;

    public DeskSnapshotCleanupTests()
    {
        original = Directory.CreateDirectory(Path.Combine(root, "source")).FullName;
        note = Path.Combine(original, "note.txt");
        File.WriteAllText(note, "old");
        desk = new DeskWorkspace(Path.Combine(root, "desk"));
    }

    string Begin()
    {
        desk.BeginRound(topic, MemberID.Codex, original);
        return desk.Staging.WorkingDirectory(topic);
    }

    string AddReadOnlyFile()
    {
        var file = Path.Combine(Directory.CreateDirectory(Path.Combine(original, "nested")).FullName, "keep.txt");
        File.WriteAllText(file, "keep");
        File.SetAttributes(file, File.GetAttributes(file) | FileAttributes.ReadOnly);
        return file;
    }

    static void AssertReadOnly(string file)
    {
        Assert.Equal("keep", File.ReadAllText(file));
        Assert.True(File.GetAttributes(file).HasFlag(FileAttributes.ReadOnly));
    }

    void NoTemporaryEntries() =>
        Assert.Empty(Directory.EnumerateFileSystemEntries(root, ".airoom-*", SearchOption.AllDirectories));

    [Fact]
    public void FiveRoundsWithReadOnlyInputRetireSnapshotsWithoutTouchingLiveFiles()
    {
        var keep = AddReadOnlyFile();
        for (var i = 1; i <= 5; i++)
        {
            var work = Begin();
            File.WriteAllText(Path.Combine(work, "note.txt"), $"round {i}");
        }
        desk.UndoRound(topic, MemberID.Codex, original);
        var copy = desk.Staging.WorkingDirectory(topic);
        Assert.Equal("round 4", File.ReadAllText(Path.Combine(copy, "note.txt")));
        Assert.Equal("old", File.ReadAllText(note));
        AssertReadOnly(keep);
        AssertReadOnly(Path.Combine(copy, "nested", "keep.txt"));
        AssertReadOnly(Path.Combine(desk.Staging.BaselineDirectory(topic), "nested", "keep.txt"));
        NoTemporaryEntries();
        desk.Discard(topic);
        Assert.False(desk.HasCopy(topic));
        AssertReadOnly(keep);
    }

    [Fact]
    public void UndoOfReadOnlyAppliedFileDoesNotLeaveABackupBesideTheOriginal()
    {
        var work = Begin();
        File.WriteAllText(Path.Combine(work, "note.txt"), "written");
        Assert.Single(desk.Apply(topic, original));
        File.SetAttributes(note, File.GetAttributes(note) | FileAttributes.ReadOnly);
        desk.UndoRound(topic, MemberID.Codex, original);
        Assert.Equal("old", File.ReadAllText(note));
        Assert.Equal("old", File.ReadAllText(Path.Combine(work, "note.txt")));
        NoTemporaryEntries();
    }

    [Fact]
    public void RebaselineAndDiscardLeaveReadOnlySiblingIntact()
    {
        var keep = AddReadOnlyFile();
        var work = Begin();
        File.WriteAllText(Path.Combine(work, "note.txt"), "written");
        Assert.Single(desk.Apply(topic, original));
        Assert.Equal("written", File.ReadAllText(note));
        Assert.Empty(desk.Changes(topic));
        AssertReadOnly(keep);
        desk.Discard(topic);
        Assert.False(desk.CanUndo(topic));
        Assert.False(Directory.Exists(desk.Staging.StageDirectory(topic)));
        AssertReadOnly(keep);
        NoTemporaryEntries();
    }

    [Fact]
    public void WatchedSubfolderLeavesBothCopiesAndAllowsRetry()
    {
        if (!OperatingSystem.IsWindows()) return; // NTFS blocks moving the parent of a watched folder.
        var keep = AddReadOnlyFile();
        var work = Begin();
        var edited = Path.Combine(work, "note.txt");
        File.WriteAllText(edited, "changed");
        using (var watcher = new FileSystemWatcher(Path.Combine(work, "nested")) { EnableRaisingEvents = true })
        {
            var error = Assert.Throws<DeskFolderMoveException>(() => desk.UndoRound(topic, MemberID.Codex, original));
            Assert.NotNull(error.InnerException);
            Assert.True((error.InnerException.HResult & 0xffff) is 5 or 32 or 33);
            Assert.Equal("changed", File.ReadAllText(edited));
            Assert.Equal("old", File.ReadAllText(note));
            Assert.True(desk.CanUndo(topic));
            AssertReadOnly(keep);
            AssertReadOnly(Path.Combine(work, "nested", "keep.txt"));
            NoTemporaryEntries();
        }
        desk.UndoRound(topic, MemberID.Codex, original);
        Assert.Equal("old", File.ReadAllText(edited));
        AssertReadOnly(keep);
        Assert.False(desk.CanUndo(topic));
        NoTemporaryEntries();
    }

    [Fact]
    public void CleanupDoesNotChangeReadOnlyTargetsOfJunctionsOrHardLinks()
    {
        if (!OperatingSystem.IsWindows()) return;
        var keep = AddReadOnlyFile();
        var other = Path.Combine(original, "other.txt");
        File.WriteAllText(other, "keep");
        File.SetAttributes(other, FileAttributes.ReadOnly);
        var work = Begin();

        // NTFS junctions and hard links do not require Developer Mode or elevation.
        CreateLink(@"/J dir-link source");
        CreateLink(@"/H file-link source\nested\keep.txt");
        Directory.Move(Path.Combine(root, "dir-link"), Path.Combine(work, "dir-link"));
        File.Move(Path.Combine(root, "file-link"), Path.Combine(work, "file-link"));
        desk.UndoRound(topic, MemberID.Codex, original);
        AssertReadOnly(keep);
        AssertReadOnly(other);
        Assert.False(Directory.Exists(Path.Combine(work, "dir-link")));
        Assert.False(File.Exists(Path.Combine(work, "file-link")));
        NoTemporaryEntries();

        void CreateLink(string arguments)
        {
            var start = new System.Diagnostics.ProcessStartInfo("cmd.exe", "/d /c mklink " + arguments)
            {
                WorkingDirectory = root, UseShellExecute = false, CreateNoWindow = true,
            };
            using var process = System.Diagnostics.Process.Start(start)!;
            Assert.True(process.WaitForExit(10_000));
            Assert.Equal(0, process.ExitCode);
        }
    }

    public void Dispose()
    {
        var options = new EnumerationOptions { RecurseSubdirectories = true, AttributesToSkip = FileAttributes.ReparsePoint };
        foreach (var file in Directory.EnumerateFiles(root, "*", options))
            File.SetAttributes(file, FileAttributes.Normal);
        Directory.Delete(root, recursive: true);
    }
}
