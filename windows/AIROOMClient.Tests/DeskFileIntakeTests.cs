using System.Runtime.InteropServices;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Pages;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class DeskFileIntakeTests
{
    static readonly Guid Topic = Guid.NewGuid();

    static Task<DeskFileIntake.Answer?> MustNotSend(IReadOnlyList<string> paths) =>
        throw new InvalidOperationException("Unexpected desk.attach");

    [Fact]
    public async Task MixedSelectionKeepsOrderAndReportsEachKindOfRefusal()
    {
        var intake = new DeskFileIntake();
        var calls = 0;
        var chosen = new AttachmentBatch([@"C:\資料\海 邊.png", null, @"C:\資料\備註.txt", "", " "]);
        var notice = await intake.Receive(Topic, () => Task.FromResult(chosen), () => true, paths =>
        {
            calls++;
            Assert.Equal([@"C:\資料\海 邊.png", @"C:\資料\備註.txt"], paths);
            return Task.FromResult<DeskFileIntake.Answer?>(new(1, "bad image"));
        }, () => { });
        Assert.Equal(1, calls);
        Assert.Contains("3", notice);
        Assert.Contains("bad image", notice);
        Assert.False(intake.IsPending(Topic));
    }

    [Fact]
    public async Task AnIncompleteHostReplyIsVisibleEvenWithoutAnExplanation()
    {
        var notice = await new DeskFileIntake().Receive(Topic, () => Task.FromResult(new AttachmentBatch(["one.txt", "two.txt"])),
            () => true, _ => Task.FromResult<DeskFileIntake.Answer?>(new(1, null)), () => { });
        Assert.False(string.IsNullOrWhiteSpace(notice));
    }

    [Fact]
    public async Task OnlyFoldersOrPathlessItemsReportASkipWithoutAskingTheHost()
    {
        var notice = await new DeskFileIntake().Receive(Topic, () => Task.FromResult(new AttachmentBatch([null, ""])),
            () => true, MustNotSend, () => { });
        Assert.Contains("2", notice);
    }

    [Fact]
    public async Task CancellingDoesNotSendOrShowAnError()
    {
        var intake = new DeskFileIntake();
        Assert.Null(await intake.Receive(Topic, () => Task.FromResult(new AttachmentBatch([])), () => true, MustNotSend, () => { }));
        Assert.Null(await intake.Receive(Topic, () => Task.FromCanceled<AttachmentBatch>(new CancellationToken(true)),
            () => true, MustNotSend, () => { }));
        Assert.Null(await intake.Receive(Topic, () => Task.FromException<AttachmentBatch>(
            new COMException("cancelled", unchecked((int)0x800704C7))), () => true, MustNotSend, () => { }));
        Assert.False(intake.IsPending(Topic));
    }

    [Fact]
    public async Task AReadFailureIsVisibleWithoutLeakingThePathAndAllowsRetry()
    {
        var intake = new DeskFileIntake();
        foreach (var error in new Exception[]
        {
            new IOException("private"), new UnauthorizedAccessException("private"), new COMException("private"),
            new NotImplementedException("private"), new InvalidCastException("private"), new TimeoutException("private"),
            new OutOfMemoryException("private")
        })
        {
            var notice = await intake.Receive(Topic, () => Task.FromException<AttachmentBatch>(error),
                () => true, MustNotSend, () => { });
            Assert.False(string.IsNullOrWhiteSpace(notice));
            Assert.DoesNotContain("private", notice);
            Assert.False(intake.IsPending(Topic));
        }
        Assert.Null(await intake.Receive(Topic, () => Task.FromResult(new AttachmentBatch(["retry.txt"])),
            () => true, _ => Task.FromResult<DeskFileIntake.Answer?>(new(1, null)), () => { }));
    }

    [Fact]
    public async Task AChangedTopicCannotReceiveFilesStillBeingRead()
    {
        var intake = new DeskFileIntake();
        var ready = new TaskCompletionSource<AttachmentBatch>(TaskCreationOptions.RunContinuationsAsynchronously);
        var current = true;
        var disposed = false;
        var states = new List<bool>();
        var operation = intake.Receive(Topic, () => ready.Task, () => current, MustNotSend, () => states.Add(intake.IsPending(Topic)));
        Assert.True(intake.IsPending(Topic));
        current = false;
        ready.SetResult(new AttachmentBatch(["private.txt"], () => disposed = true));
        Assert.False(string.IsNullOrWhiteSpace(await operation));
        Assert.True(disposed);
        Assert.Equal([true, false], states);
    }

    [Fact]
    public async Task AnotherTopicCanSendAndAttachWhileTheOriginalReadWaits()
    {
        var other = Guid.NewGuid();
        var intake = new DeskFileIntake();
        var ready = new TaskCompletionSource<AttachmentBatch>(TaskCreationOptions.RunContinuationsAsynchronously);
        var first = intake.Receive(Topic, () => ready.Task, () => false, MustNotSend, () => { });
        Assert.True(intake.IsPending(Topic));
        Assert.False(intake.IsPending(other));

        var attached = 0;
        var notice = await intake.Receive(other, () => Task.FromResult(new AttachmentBatch(["other.txt"])),
            () => true, paths =>
            {
                Assert.Equal("other.txt", Assert.Single(paths));
                attached++;
                return Task.FromResult<DeskFileIntake.Answer?>(new(1, null));
            }, () => { });
        Assert.Null(notice);
        Assert.Equal(1, attached);
        Assert.False(intake.IsPending(other));
        Assert.True(intake.IsPending(Topic));
        Assert.Null(await intake.Receive(Topic, () => throw new InvalidOperationException("duplicate after switching back"),
            () => true, MustNotSend, () => { }));

        ready.SetResult(new AttachmentBatch(["stale.txt"]));
        Assert.NotNull(await first);
        Assert.False(intake.IsPending(Topic));
    }

    [Fact]
    public async Task AStaleReadCannotUnlockAnImportOnAnotherTopic()
    {
        var other = Guid.NewGuid();
        var intake = new DeskFileIntake();
        var ready = new TaskCompletionSource<AttachmentBatch>(TaskCreationOptions.RunContinuationsAsynchronously);
        var reply = new TaskCompletionSource<DeskFileIntake.Answer?>(TaskCreationOptions.RunContinuationsAsynchronously);
        var first = intake.Receive(Topic, () => ready.Task, () => false, MustNotSend, () => { });
        var second = intake.Receive(other, () => Task.FromResult(new AttachmentBatch(["new.txt"])),
            () => true, _ => reply.Task, () => { });

        ready.SetResult(new AttachmentBatch(["stale.txt"]));
        Assert.NotNull(await first);
        Assert.False(intake.IsPending(Topic));
        Assert.True(intake.IsPending(other));
        reply.SetResult(new(1, null));
        Assert.Null(await second);
        Assert.False(intake.IsPending(other));
    }

    [Fact]
    public async Task TheImageIsKeptAndAnotherReadCannotStartUntilTheHostReplies()
    {
        var intake = new DeskFileIntake();
        var reply = new TaskCompletionSource<DeskFileIntake.Answer?>(TaskCreationOptions.RunContinuationsAsynchronously);
        var disposed = 0;
        var operation = intake.Receive(Topic, () => Task.FromResult(new AttachmentBatch(["clipboard.png"], () => disposed++)),
            () => true, _ => reply.Task, () => { });
        Assert.True(intake.IsPending(Topic));
        Assert.Equal(0, disposed);
        Assert.Null(await intake.Receive(Topic, () => throw new InvalidOperationException("second read"),
            () => true, MustNotSend, () => { }));
        Assert.True(intake.IsPending(Topic));
        reply.SetResult(null); // The workstation already displayed the host error.
        Assert.Null(await operation);
        Assert.Equal(1, disposed);
        Assert.False(intake.IsPending(Topic));
    }

    [Fact]
    public async Task AFailedHandoffReleasesItsTemporaryFileAndDoesNotMasqueradeAsAReadFailure()
    {
        var intake = new DeskFileIntake();
        var disposed = false;
        await Assert.ThrowsAsync<IOException>(() => intake.Receive(Topic,
            () => Task.FromResult(new AttachmentBatch(["clipboard.png"], () => disposed = true)),
            () => true, _ => throw new IOException("host"), () => { }));
        Assert.True(disposed);
        Assert.False(intake.IsPending(Topic));
    }
}
