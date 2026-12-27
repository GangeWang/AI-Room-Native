using AIROOMCore;
using Xunit;

namespace AIROOMCore.Tests;

public sealed class WorkspaceRetirementTests : IDisposable
{
    readonly string root = Directory.CreateTempSubdirectory("airoom-finish-").FullName;
    readonly Guid topic = Guid.NewGuid();
    readonly DeskWorkspace desk;
    readonly string original, note, work;
    string Stage => desk.Staging.StageDirectory(topic);
    string Backup => Path.Combine(Stage, "rollback");

    public WorkspaceRetirementTests()
    {
        original = Directory.CreateDirectory(Path.Combine(root, "owner")).FullName;
        note = Path.Combine(original, "note.txt");
        File.WriteAllText(note, "original");
        desk = new DeskWorkspace(Path.Combine(root, "desk"));
        work = desk.Staging.Prepare(topic, original);
        File.WriteAllText(Path.Combine(work, "note.txt"), "proposal");
    }

    // Hold a real Windows file handle across the application's cleanup boundary.
    FileStream FinishWithBusyBackup(bool fail)
    {
        FileStream? handle = null;
        try
        {
            var error = Record.Exception(() => desk.Staging.Apply(topic, original, (backup, _) =>
            {
                handle = File.Open(Path.Combine(backup, "note.txt"), FileMode.Open, FileAccess.Read, FileShare.Read);
                if (fail) throw new IOException("publish interrupted");
                desk.Staging.Rebaseline(topic);
            }));
            if (fail) Assert.Equal("publish interrupted", Assert.IsType<IOException>(error).Message);
            else Assert.Null(error);
            Assert.NotNull(handle);
            Assert.True(File.Exists(Path.Combine(Backup, "note.txt")));
            Assert.Equal(fail ? "original" : "proposal", File.ReadAllText(note));
            return handle;
        }
        catch
        {
            handle?.Dispose();
            throw;
        }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void CompletedOrFullyRevertedBackupDoesNotRequireRecovery(bool fail)
    {
        if (!OperatingSystem.IsWindows()) return;
        using (FinishWithBusyBackup(fail))
        {
            var pending = DeskComparison.Read(desk, topic);
            Assert.Null(pending.Failure);
            Assert.Equal(fail, pending.CanApply);
        }
        var reopened = new DeskWorkspace(desk.Root);
        var comparison = DeskComparison.Read(reopened, topic);
        Assert.Null(comparison.Failure);
        Assert.Equal(fail, comparison.CanApply);
        Assert.False(Directory.Exists(Backup));
        Assert.Equal(fail ? "original" : "proposal", File.ReadAllText(note));
        File.WriteAllText(Path.Combine(work, "note.txt"), "new batch");
        Assert.Single(reopened.Apply(topic, original));
        reopened.Discard(topic);
        Assert.Equal("new batch", File.ReadAllText(note));
        Assert.False(Directory.Exists(Stage));
    }

    [Fact]
    public void BusyProjectCopyDoesNotAbortDeletionOrLeaveReadOnlySiblings()
    {
        if (!OperatingSystem.IsWindows()) return;
        var project = new ProjectWorkspace(root, topic);
        var round = Guid.NewGuid();
        var copy = project.RoundFolder(round, original);
        var task = project.TaskFolder(Guid.NewGuid(), round);
        var file = Path.Combine(copy, "note.txt");
        var readOnly = Path.Combine(task, "retired.txt");
        File.WriteAllText(readOnly, "retired");
        File.SetAttributes(readOnly, FileAttributes.ReadOnly);
        using (File.Open(file, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            WorkspaceRecovery.DiscardProjectCopies(root, topic);
            Assert.True(File.Exists(file));
            Assert.False(File.Exists(readOnly));
            Assert.Equal("original", File.ReadAllText(note));
        }
        WorkspaceRecovery.DiscardProjectCopies(root, topic);
        Assert.False(Directory.Exists(Path.Combine(root, "flows", topic.ToString("D"))));
        Assert.Equal("original", File.ReadAllText(note));
    }

    [Fact]
    public void ReadOnlyProjectCopiesAreRemovedAfterRecoveryChecks()
    {
        var project = new ProjectWorkspace(root, topic);
        var copy = project.RoundFolder(Guid.NewGuid(), original);
        var dir = Directory.CreateDirectory(Path.Combine(copy, "nested")).FullName;
        var file = Path.Combine(dir, "readonly.md");
        File.WriteAllText(file, "retired");
        File.SetAttributes(file, FileAttributes.ReadOnly);
        File.SetAttributes(dir, FileAttributes.ReadOnly);
        WorkspaceRecovery.DiscardProjectCopies(root, topic);
        Assert.False(Directory.Exists(Path.Combine(root, "flows", topic.ToString("D"))));
        Assert.Equal("original", File.ReadAllText(note));
    }

    [Fact]
    public void RollbackNeverTraversesAReplacedParentEvenWhenContentsMatch()
    {
        if (!OperatingSystem.IsWindows()) return;
        var sub = Directory.CreateDirectory(Path.Combine(work, "part")).FullName;
        var neighbor = Directory.CreateDirectory(Path.Combine(root, "neighbor")).FullName;
        var external = Path.Combine(neighbor, "added.txt");
        File.WriteAllText(Path.Combine(sub, "added.txt"), "same bytes");
        File.WriteAllText(external, "same bytes");
        var parent = Path.Combine(original, "part");
        var held = Path.Combine(root, "held");
        var error = Record.Exception(() => desk.Staging.Apply(topic, original, (_, _) =>
        {
            Directory.Move(parent, held);
            var start = new System.Diagnostics.ProcessStartInfo("cmd.exe", @"/d /c mklink /J owner\part neighbor")
            {
                WorkingDirectory = root, UseShellExecute = false, CreateNoWindow = true,
            };
            using var process = System.Diagnostics.Process.Start(start)!;
            Assert.True(process.WaitForExit(10_000));
            Assert.Equal(0, process.ExitCode);
            Assert.True(File.GetAttributes(parent).HasFlag(FileAttributes.ReparsePoint));
            throw new IOException("publish interrupted");
        }));
        Assert.True(File.Exists(external), "An identical file outside the working tree was deleted.");
        Assert.Equal("same bytes", File.ReadAllText(external));
        Assert.True(File.GetAttributes(parent).HasFlag(FileAttributes.ReparsePoint));
        Assert.Equal("same bytes", File.ReadAllText(Path.Combine(held, "added.txt")));
        var recovery = Assert.IsType<WorkspaceRecoveryException>(error);
        var causes = Assert.IsType<AggregateException>(recovery.InnerException);
        Assert.Equal("publish interrupted", causes.InnerExceptions[0].Message);
        Assert.Contains(causes.InnerExceptions, failure => failure is WorkspaceError);
        Assert.Equal("original", File.ReadAllText(note));
        Assert.True(Directory.Exists(recovery.BackupPath));
    }

    string Ticket => Path.Combine(Stage, "rollback-batch");

    [Fact]
    public void WhileCompletedBackupIsBusyNoWriteOrDiscardCanReuseTheStage()
    {
        if (!OperatingSystem.IsWindows()) return;
        using (FinishWithBusyBackup(fail: false))
        {
            File.WriteAllText(Path.Combine(work, "note.txt"), "later");
            Assert.Throws<WorkspaceCleanupPendingException>(() => desk.Apply(topic, original));
            Assert.Throws<WorkspaceCleanupPendingException>(() => desk.Discard(topic));
            Assert.Equal("proposal", File.ReadAllText(note));
            Assert.Equal("original", File.ReadAllText(Path.Combine(Backup, "note.txt")));
            Assert.Equal("later", File.ReadAllText(Path.Combine(work, "note.txt")));
            Assert.Null(DeskComparison.Read(desk, topic).Failure);
        }
        desk.Discard(topic);
        Assert.False(Directory.Exists(Stage));
        Assert.Equal("proposal", File.ReadAllText(note));
    }

    [Fact]
    public void APreviousReceiptNeverReleasesANewerRecoveryCopy()
    {
        if (!OperatingSystem.IsWindows()) return;
        string oldReceipt;
        byte[] oldTicket;
        using (FinishWithBusyBackup(fail: false))
        {
            oldReceipt = Path.GetFileName(Assert.Single(Directory.EnumerateFiles(Backup, ".airoom-finished-*")));
            oldTicket = File.ReadAllBytes(Ticket);
        }
        Assert.Empty(desk.Changes(topic));
        Assert.False(Directory.Exists(Backup));
        File.WriteAllText(Path.Combine(work, "note.txt"), "next proposal");
        var error = Assert.Throws<WorkspaceRecoveryException>(() =>
            desk.Staging.Apply(topic, original, (rollback, _) =>
            {
                File.WriteAllText(Path.Combine(rollback, oldReceipt), "");
                File.WriteAllText(note, "owner edit");
                throw new IOException("publish interrupted");
            }));
        Assert.NotEqual(oldTicket, File.ReadAllBytes(Ticket));
        Assert.Equal(Backup, error.BackupPath);
        var reopened = new DeskWorkspace(desk.Root);
        Assert.Throws<WorkspaceRecoveryException>(() => reopened.Discard(topic));
        Assert.Equal("proposal", File.ReadAllText(Path.Combine(Backup, "note.txt")));
        Assert.Equal("owner edit", File.ReadAllText(note));
    }

    [Fact]
    public void CompletedBackupWithLockedTicketCannotAuthorizeTheFollowingBatch()
    {
        if (!OperatingSystem.IsWindows()) return;
        using (FinishWithBusyBackup(fail: false)) { }
        using (File.Open(Ticket, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
        {
            Assert.Empty(desk.Changes(topic));
            Assert.False(Directory.Exists(Backup));
            File.WriteAllText(Path.Combine(work, "note.txt"), "next proposal");
            Assert.Throws<WorkspaceCleanupPendingException>(() => desk.Apply(topic, original));
            Assert.Equal("proposal", File.ReadAllText(note));
            Assert.False(Directory.Exists(Backup));
            var discard = Record.Exception(() => desk.Discard(topic));
            Assert.True(desk.HasCopy(topic));
            Assert.Equal("next proposal", File.ReadAllText(Path.Combine(work, "note.txt")));
            Assert.IsType<WorkspaceCleanupPendingException>(discard);
        }
        Assert.Single(desk.Apply(topic, original));
        Assert.Equal("next proposal", File.ReadAllText(note));
        Assert.False(File.Exists(Ticket));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void UnreadableBackupMetadataIsNeverTreatedAsAbsent(bool accessDenied)
    {
        Directory.CreateDirectory(Backup);
        var only = Path.Combine(Backup, "only.txt");
        File.WriteAllText(only, "owner bytes");
        Exception denied = accessDenied ? new UnauthorizedAccessException("denied") : new IOException("I/O error");
        var failure = Record.Exception(() => WorkspaceRecovery.CheckStage(Stage, read: path =>
        {
            Assert.Equal(Backup, path);
            throw denied;
        }));
        Assert.Same(denied, failure);
        Assert.Equal("owner bytes", File.ReadAllText(only));
        Assert.Throws<WorkspaceRecoveryException>(() => desk.Discard(topic));
    }

    [Theory]
    [InlineData("no-ticket")]
    [InlineData("truncated-ticket")]
    [InlineData("no-receipt")]
    public void UnverifiedBackupAlwaysRequiresRecovery(string state)
    {
        Directory.CreateDirectory(Backup);
        var only = Path.Combine(Backup, "only.txt");
        File.WriteAllText(only, "only copy");
        if (state != "no-ticket")
            File.WriteAllBytes(Ticket, state == "truncated-ticket" ? [1, 2, 3] : Guid.NewGuid().ToByteArray());
        if (state != "no-receipt")
            File.WriteAllText(Path.Combine(Backup, $".airoom-finished-{Guid.NewGuid():N}"), "");
        Assert.Throws<WorkspaceRecoveryException>(() => desk.Discard(topic));
        Assert.Equal("only copy", File.ReadAllText(only));
    }

    [Fact]
    public void StaleCleanupCannotRemoveAnotherBatch()
    {
        if (!OperatingSystem.IsWindows()) return;
        WorkspaceBackup deferred;
        using (FinishWithBusyBackup(fail: false))
            deferred = Assert.IsType<WorkspaceBackup>(WorkspaceBackup.Completed(Backup));
        Assert.Empty(desk.Changes(topic));
        File.WriteAllText(Path.Combine(work, "note.txt"), "second");
        Assert.Throws<WorkspaceRecoveryException>(() =>
            desk.Staging.Apply(topic, original, (_, _) =>
            {
                File.WriteAllText(note, "other writer");
                throw new IOException("publish interrupted");
            }));
        Assert.False(deferred.TryClean());
        Assert.Equal("proposal", File.ReadAllText(Path.Combine(Backup, "note.txt")));
        Assert.Equal("other writer", File.ReadAllText(note));
        Assert.Throws<WorkspaceRecoveryException>(() => desk.Discard(topic));
    }

    [Fact]
    public void LockOnTheBackupDirectoryDoesNotLoseTheCompletionReceipt()
    {
        if (!OperatingSystem.IsWindows()) return;
        using (FinishWithBusyBackup(fail: false)) { }
        const uint listDirectory = 1, backupSemantics = 0x02000000;
        using (var guard = CreateFileW(Backup, listDirectory, FileShare.ReadWrite, IntPtr.Zero,
                   FileMode.Open, backupSemantics, IntPtr.Zero))
        {
            Assert.False(guard.IsInvalid);
            Assert.Empty(desk.Changes(topic));
            Assert.True(Directory.Exists(Backup));
            Assert.Empty(desk.Changes(topic));
        }
        Assert.Empty(desk.Changes(topic));
        Assert.False(Directory.Exists(Backup));
        Assert.Equal("proposal", File.ReadAllText(note));
    }

    [Fact]
    public void UnreadableTicketDoesNotPermitDiscardOfTheOnlyBackup()
    {
        if (!OperatingSystem.IsWindows()) return;
        using (FinishWithBusyBackup(fail: false)) { }
        using (File.Open(Ticket, FileMode.Open, FileAccess.Read, FileShare.None))
        {
            Assert.ThrowsAny<IOException>(() => desk.Discard(topic));
            Assert.True(File.Exists(Path.Combine(Backup, "note.txt")));
            Assert.True(desk.HasCopy(topic));
        }
        Assert.Empty(desk.Changes(topic));
        Assert.False(Directory.Exists(Backup));
    }

    [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode,
        ExactSpelling = true, SetLastError = true)]
    static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFileW(string path, uint access, FileShare sharing,
        IntPtr securityAttributes, FileMode mode, uint flags, IntPtr template);

    [Fact]
    public void ProjectChecksAllRecoveryCopiesBeforeCleaningAnyCompletedBatch()
    {
        var project = new ProjectWorkspace(root, topic);
        var round = Guid.NewGuid();
        var task = Guid.NewGuid();
        var roundCopy = project.RoundFolder(round, original);
        var taskCopy = project.TaskFolder(task, round);
        var roundStage = project.Rounds.StageDirectory(round);
        var finished = Directory.CreateDirectory(Path.Combine(roundStage, "rollback")).FullName;
        var id = Guid.NewGuid();
        File.WriteAllBytes(Path.Combine(roundStage, "rollback-batch"), id.ToByteArray());
        File.WriteAllText(Path.Combine(finished, $".airoom-finished-{id:N}"), "");
        var pending = Directory.CreateDirectory(Path.Combine(project.Tasks.StageDirectory(task), "rollback")).FullName;
        var only = Path.Combine(pending, "only.txt");
        File.WriteAllText(only, "not restored");
        var error = Assert.Throws<WorkspaceRecoveryException>(() => WorkspaceRecovery.DiscardProjectCopies(root, topic));
        Assert.Equal(pending, error.BackupPath);
        Assert.True(Directory.Exists(finished));
        Assert.True(Directory.Exists(roundCopy));
        Assert.True(Directory.Exists(taskCopy));
        Assert.Equal("not restored", File.ReadAllText(only));
    }

    public void Dispose()
    {
        var alias = Path.Combine(original, "part");
        if (Directory.Exists(alias) && File.GetAttributes(alias).HasFlag(FileAttributes.ReparsePoint))
            Directory.Delete(alias, recursive: false);
        var options = new EnumerationOptions { RecurseSubdirectories = true, AttributesToSkip = FileAttributes.ReparsePoint };
        foreach (var item in Directory.EnumerateFileSystemEntries(root, "*", options))
            File.SetAttributes(item, File.GetAttributes(item) & ~FileAttributes.ReadOnly);
        Directory.Delete(root, recursive: true);
    }
}
