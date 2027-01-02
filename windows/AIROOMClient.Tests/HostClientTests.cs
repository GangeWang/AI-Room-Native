using System.Collections.Concurrent;
using System.IO.Pipelines;
using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Threading.Channels;
using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Shell;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class HostClientTests
{
    /// <summary>A host played by the test: it reads the calls and says what it is told to say.</summary>
    private sealed class FakeHost : IHostProcess
    {
        private readonly Pipe toHost = new(), toClient = new();
        private readonly StreamReader calls;
        private readonly StreamWriter lines;
        public bool Killed;

        public FakeHost(int protocol = HostWire.Version)
        {
            Input = toHost.Writer.AsStream();
            Output = toClient.Reader.AsStream();
            calls = new StreamReader(toHost.Reader.AsStream());
            lines = new StreamWriter(toClient.Writer.AsStream()) { AutoFlush = true, NewLine = "\n" };
            Say($$$"""{"hello":{"protocol":{{{protocol}}},"version":"9"}}""");
        }

        public Stream Input { get; }
        public Stream Output { get; }
        public void Say(string line) => lines.WriteLine(line);
        public void Crash() => toClient.Writer.Complete();
        public void Kill() => Killed = true;
        public void Dispose() { }

        public async Task<(int Id, string Call, JsonElement With)> Next()
        {
            var line = JsonDocument.Parse((await calls.ReadLineAsync().WaitAsync(TimeSpan.FromSeconds(5)))!).RootElement;
            return (line.GetProperty("id").GetInt32(), line.GetProperty("call").GetString()!, line.GetProperty("with"));
        }

        public async Task<JsonElement> Answer(string call, string ok = "{}")
        {
            var next = await Next();
            Assert.Equal(call, next.Call);
            Say($$$"""{"id":{{{next.Id}}},"ok":{{{ok}}}}""");
            return next.With;
        }

        /// <summary>The input ends, as it does when the client lets go.</summary>
        public async Task InputEnds() => Assert.Null(await calls.ReadLineAsync().WaitAsync(TimeSpan.FromSeconds(5)));
    }

    /// <summary>Stands in for the interface thread: one thing after another.</summary>
    private readonly Channel<Action> queue = Channel.CreateUnbounded<Action>();
    private int taken;
    private readonly ConcurrentQueue<FakeHost> hosts = new();
    private Func<FakeHost> make = () => new FakeHost();
    private readonly HostClient client;

    public HostClientTests()
    {
        client = new HostClient(() => { var host = make(); hosts.Enqueue(host); return host; }, @"C:\data",
            action => queue.Writer.TryWrite(action));
    }

    // The fake host reads and replies on the pool. Blocking the worker that
    // plays the UI can prevent the very callback being awaited from running.
    private async Task RunUntil(Func<bool> until, [CallerArgumentExpression(nameof(until))] string? condition = null)
    {
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        while (!until())
        {
            var action = await Dequeue(condition, deadline.Token);
            action();
        }
    }

    private async Task<Action> HoldNextFrame()
    {
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        return await Dequeue("a queued frame", deadline.Token);
    }

    private async Task<Action> Dequeue(string? condition, CancellationToken deadline)
    {
        try
        {
            var action = await queue.Reader.ReadAsync(deadline);
            taken++;
            return action;
        }
        catch (OperationCanceledException error) when (deadline.IsCancellationRequested)
        {
            throw new TimeoutException(
                $"Waiting for {condition}, state {client.State}, hosts {hosts.Count}, " +
                $"callbacks taken {taken}, queued {queue.Reader.Count}. {client.Failure?.Message}", error);
        }
    }

    private async Task<FakeHost> Ready(int which = 1)
    {
        if (which == 1) client.Start();
        await RunUntil(() => hosts.Count == which);
        var host = hosts.Last();
        Assert.Equal("C:/data", (await host.Answer("start")).GetProperty("root").GetString());
        await RunUntil(() => client.State == HostState.Ready);
        return host;
    }

    [Fact]
    public async Task WaitingForReadyLeavesTheStartReplyRunnable()
    {
        client.Start();
        var host = Assert.Single(hosts);
        var start = await host.Next();
        Assert.Equal("start", start.Call);

        // The reply cannot be sent until the wait returns control to us.
        var ready = RunUntil(() => client.State == HostState.Ready);
        Assert.False(ready.IsCompleted);
        host.Say($$$"""{"id":{{{start.Id}}},"ok":{}}""");
        await ready;
        Assert.Equal(HostState.Ready, client.State);
    }

    [Fact]
    public async Task ShowsWhatTheHostSaysAndKeepsWhatDidNotChange()
    {
        var host = await Ready();
        Assert.Equal("9", client.Version);
        var desk = client.Open("desk", "m");
        await host.Answer("open");
        var changes = new List<string>();
        desk.Changed += parts => changes.Add(string.Join(",", parts.Order()));
        host.Say("""{"view":"desk","key":"m","reset":true,"set":{"busy":false,"at":1766620800123.4},"lists":{"messages":{"order":["a","b"],"put":{"a":{"body":"一"},"b":{"body":"二"}}}}}""");
        host.Say("""{"view":"desk","key":"other","reset":true,"set":{"busy":true},"lists":{}}""");
        host.Say("""{"view":"desk","key":"m","set":{},"lists":{"messages":{"order":["b","c"],"put":{"c":{"body":"三"}}}}}""");
        host.Say("""{"view":"desk","key":"m","set":{"busy":true},"lists":{}}""");
        await RunUntil(() => changes.Count == 3);
        Assert.Equal(["at,busy,messages", "messages", "busy"], changes);
        Assert.True(desk.Value<bool>("busy"));
        Assert.Equal(1766620800123, desk.Value<DateTimeOffset>("at").ToUnixTimeMilliseconds());
        Assert.Equal(["b", "c"], desk.Entries("messages").Select(entry => entry.Key));
        Assert.Equal(["二", "三"], desk.Entries("messages").Select(entry => entry.Value.GetProperty("body").GetString()));
        host.Say("""{"view":"desk","key":"m","gone":true,"set":{},"lists":{}}""");
        await RunUntil(() => desk.IsGone);
        Assert.Empty(desk.Entries("messages"));
    }

    [Fact]
    public async Task ShellKeepsAttachmentRepairNoticeUntilTheHostClearsIt()
    {
        var host = await Ready();
        var shell = client.Open("shell");
        await host.Answer("open");
        var notices = new List<string?>();
        shell.Changed += _ => notices.Add(shell.Value<string>("attachmentRepairNotice"));
        host.Say("""{"view":"shell","key":"","reset":true,"set":{"storage":"saved","attachmentRepairNotice":"Repair pending"},"lists":{}}""");
        host.Say("""{"view":"shell","key":"","set":{"storage":"memoryOnly"},"lists":{}}""");
        host.Say("""{"view":"shell","key":"","set":{"storage":"saved","attachmentRepairNotice":null},"lists":{}}""");
        await RunUntil(() => notices.Count == 3);
        Assert.Equal(new string?[] { "Repair pending", "Repair pending", null }, notices);
        Assert.True(shell.IsCurrent);
        Assert.Equal("saved", shell.Value<string>("storage"));
    }

    [Fact]
    public async Task ClearingOnlyTheRepairNoticeRefreshesUploadedSidebarPicturesOnce()
    {
        var host = await Ready();
        var shell = client.Open("shell");
        await host.Answer("open");
        var avatars = new SidebarAvatars(new ArtStore(client));
        var look = new MemberLook("m", "Tea", "#123456", "test", null, null, null, null, null);
        var plain = new ShellMember(look, false, "", null, null);
        var avatar = plain with { Look = look with { Avatar = Guid.NewGuid() } };
        var portrait = plain with { Look = look with { Portrait = Guid.NewGuid() } };
        var updates = new List<(bool Avatar, bool Portrait, bool BuiltIn)>();
        shell.Changed += _ =>
        {
            avatars.BeginUpdate(shell.Value<bool>("isLoaded"), shell.Value<string>("attachmentRepairNotice"));
            updates.Add((avatars.NeedsUpdate(avatar, avatar), avatars.NeedsUpdate(portrait, portrait),
                         avatars.NeedsUpdate(plain, plain)));
        };
        host.Say("""{"view":"shell","key":"","reset":true,"set":{"isLoaded":true,"attachmentRepairNotice":"Pending"},"lists":{}}""");
        host.Say("""{"view":"shell","key":"","set":{"attachmentRepairNotice":"尚待修復"},"lists":{}}""");
        host.Say("""{"view":"shell","key":"","set":{"attachmentRepairNotice":null},"lists":{}}""");
        host.Say("""{"view":"shell","key":"","set":{"attention":1},"lists":{}}""");
        await RunUntil(() => updates.Count == 4);
        Assert.Equal((false, false, false), updates[0]);
        Assert.Equal((false, false, false), updates[1]);
        Assert.Equal((true, true, false), updates[2]);
        Assert.Equal((false, false, false), updates[3]);
        Assert.True(avatars.NeedsUpdate(plain, null));
        Assert.True(avatars.NeedsUpdate(avatar, plain));
        Assert.True(avatars.NeedsUpdate(plain with { IsBusy = true }, plain));
        Assert.False(avatars.NeedsUpdate(avatar with { Status = "Ready" }, avatar));
    }

    [Fact]
    public async Task RepairedAvatarDoesNotWaitForAnOlderRefusal()
    {
        var host = await Ready();
        var art = new ArtStore(client);
        var avatars = new SidebarAvatars(art);
        var id = Guid.NewGuid();
        avatars.BeginUpdate(true, "Repair pending");
        var oldRead = art.Attachment(id);
        var first = await host.Next();
        Assert.Equal("attachment.read", first.Call);
        Assert.Equal(id, first.With.GetProperty("id").GetGuid());
        // A reconnect may temporarily have no loaded state. Wait for the
        // first loaded snapshot before treating the notice as cleared.
        avatars.BeginUpdate(false, null);
        Assert.Same(oldRead, art.Attachment(id));
        avatars.BeginUpdate(true, null);
        var fresh = art.Attachment(id);
        Assert.NotSame(oldRead, fresh);
        var next = await host.Next();
        Assert.Equal("attachment.read", next.Call);
        Assert.Equal(id, next.With.GetProperty("id").GetGuid());
        host.Say($$$"""{"id":{{{next.Id}}},"ok":"AQI="}""");
        Assert.Equal(new byte[] { 1, 2 }, await fresh);
        host.Say($$$"""{"id":{{{first.Id}}},"error":{"code":"noSuchAttachment","message":"pending"}}""");
        Assert.Null(await oldRead);
        avatars.BeginUpdate(true, null);
        Assert.Same(fresh, art.Attachment(id));
    }

    [Fact]
    public async Task AnswersReachTheirCallsAndRefusalsKeepTheirCode()
    {
        var host = await Ready();
        var first = client.Call<int>("one");
        var second = client.Call<int>("two", new { text = "字\n行" });
        var (one, two) = (await host.Next(), await host.Next());
        Assert.Equal("字\n行", two.With.GetProperty("text").GetString());
        host.Say($$$"""{"id":{{{two.Id}}},"error":{"code":"noSuchMember","message":"x"}}""");
        host.Say($$$"""{"id":{{{one.Id}}},"ok":7}""");
        Assert.Equal(7, await first);
        Assert.Equal("noSuchMember", (await Assert.ThrowsAsync<HostException>(() => second)).Code);
    }

    [Fact]
    public async Task AHostThatCrashesComesBackWithTheOpenPages()
    {
        var host = await Ready();
        var desk = client.Open("desk", "m");
        await host.Answer("open");
        host.Say("""{"view":"desk","key":"m","reset":true,"set":{"n":1},"lists":{}}""");
        await RunUntil(() => desk.IsCurrent);
        var call = client.Call("desk.submit");
        await host.Next();
        host.Crash();
        await RunUntil(() => client.State == HostState.Restarting);
        Assert.Equal(HostException.Gone, (await Assert.ThrowsAsync<HostException>(() => call)).Code);
        Assert.False(desk.IsCurrent);
        Assert.Equal(1, desk.Value<int>("n"));
        var next = await Ready(which: 2);
        Assert.Equal("m", (await next.Answer("open")).GetProperty("key").GetString());
        // Nothing the old host still had to say may reach the page now.
        next.Say("""{"view":"desk","key":"m","reset":true,"set":{"n":2},"lists":{}}""");
        await RunUntil(() => desk.IsCurrent);
        Assert.Equal(2, desk.Value<int>("n"));
    }

    [Fact]
    public async Task OneThatKeepsCrashingIsLeftAlone()
    {
        make = () => { var host = new FakeHost(); host.Crash(); return host; };
        client.Start();
        await RunUntil(() => client.State == HostState.Failed);
        Assert.Equal("crashing", client.Failure!.Code);
        Assert.Equal(4, hosts.Count);
        make = () => new FakeHost();
        client.Retry();
        await Ready(which: 5);
    }

    [Fact]
    public async Task AnotherProtocolOrARefusalStopsBeforeAnythingIsOpened()
    {
        make = () => new FakeHost(protocol: 99);
        client.Start();
        await RunUntil(() => client.State == HostState.Failed);
        Assert.Equal("protocol", client.Failure!.Code);
        await hosts.Single().InputEnds();

        make = () => new FakeHost();
        client.Retry();
        await RunUntil(() => hosts.Count == 2);
        var (id, _, _) = await hosts.Last().Next();
        hosts.Last().Say($$$"""{"id":{{{id}}},"error":{"code":"folderInUse","message":""}}""");
        await RunUntil(() => client.State == HostState.Failed);
        Assert.Equal("folderInUse", client.Failure!.Code);
    }

    [Fact]
    public async Task ReopeningTheSamePageIgnoresAnOldDeltaWaitingOnTheInterfaceThread()
    {
        var host = await Ready();
        var first = client.Open("desk", "m");
        await host.Answer("open");
        const string reset = """{"view":"desk","key":"m","reset":true,"set":{},"lists":{"rows":{"order":["a"],"put":{"a":1}}}}""";
        const string change = """{"view":"desk","key":"m","set":{},"lists":{"rows":{"order":["a","b"],"put":{"b":2}}}}""";
        host.Say(reset);
        await RunUntil(() => first.IsCurrent);
        host.Say(change);
        var late = await HoldNextFrame();

        client.Close(first);
        var second = client.Open("desk", "m");
        late();
        Assert.False(second.IsCurrent);
        Assert.Empty(second.Entries("rows"));
        await host.Answer("close");
        await host.Answer("open");
        host.Say(reset);
        await RunUntil(() => second.IsCurrent);
        client.Close(first);
        host.Say(change);
        await RunUntil(() => second.Entries("rows").Count == 2);
        Assert.Equal([1, 2], second.Entries<int>("rows"));
    }

    [Theory]
    [InlineData("reset", false)]
    [InlineData("gone", false)]
    [InlineData("reset", true)]
    [InlineData("delta", true)]
    [InlineData("gone", true)]
    public async Task AFrameQueuedForThePreviousOpeningCannotChangeTheNextOne(string kind, bool afterNewReset)
    {
        var host = await Ready();
        var previous = client.Open("live");
        await host.Answer("open");
        if (kind == "delta")
        {
            host.Say(LiveReset);
            await RunUntil(() => previous.IsCurrent);
        }
        host.Say(kind switch
        {
            "reset" => """{"view":"live","key":"","reset":true,"set":{"canStart":true},"lists":{}}""",
            "delta" => """{"view":"live","key":"","set":{"canStart":true},"lists":{}}""",
            _ => """{"view":"live","key":"","gone":true,"set":{},"lists":{}}"""
        });
        var late = await HoldNextFrame();
        client.Close(previous);
        var current = client.Open("live");
        var notifications = 0;
        previous.Changed += _ => Assert.Fail("An already closed view was changed.");
        current.Changed += _ => notifications++;
        await host.Answer("close");
        await host.Answer("open");
        if (afterNewReset)
        {
            host.Say(LiveReset);
            await RunUntil(() => current.IsCurrent);
        }

        late();
        Assert.Equal(afterNewReset ? 1 : 0, notifications);
        Assert.Equal(afterNewReset, current.IsCurrent);
        Assert.False(current.IsGone);
        Assert.False(current.Value<bool>("canStart"));
        if (!afterNewReset)
        {
            host.Say(LiveReset);
            await RunUntil(() => current.IsCurrent);
        }
        Assert.Equal([1], current.Entries<int>("members"));
        host.Say("""{"view":"live","key":"","set":{"canStart":true},"lists":{}}""");
        await RunUntil(() => current.Value<bool>("canStart"));
        host.Say("""{"view":"live","key":"","gone":true,"set":{},"lists":{}}""");
        await RunUntil(() => current.IsGone);
        Assert.Equal(3, notifications);
    }

    private const string LiveReset = """{"view":"live","key":"","reset":true,"set":{"canStart":false},"lists":{"members":{"order":["a"],"put":{"a":1}}}}""";

    [Fact]
    public async Task ReopenCanPrecedeTheFirstHostsOpenReply()
    {
        var host = await Ready();
        var first = client.Open("live");
        client.Close(first);
        var second = client.Open("live");
        var observations = new List<bool>();
        second.Changed += _ => observations.Add(second.Value<bool>("canStart"));

        // Both UI requests are already in the pipe. The first reset arrives
        // only now, followed by a change while the page is closed.
        await host.Answer("open");
        host.Say("""{"view":"live","key":"","reset":true,"set":{"canStart":true},"lists":{}}""");
        await host.Answer("close");
        host.Say("""{"view":"live","key":"","gone":true,"set":{},"lists":{}}""");
        await host.Answer("open");
        host.Say(LiveReset);
        await RunUntil(() => second.Entries("members").Count == 1);
        Assert.Equal([false], observations);
        Assert.False(first.IsCurrent);
    }

    [Fact]
    public async Task ARefusedOpenCannotEnableThePageOrBlockAnotherKey()
    {
        var host = await Ready();
        var blocked = client.Open("desk", "one");
        var other = client.Open("desk", "two");
        var call = await host.Next();
        Assert.Equal("open", call.Call);
        host.Say($$$"""{"id":{{{call.Id}}},"error":{"code":"unknownView","message":"no"}}""");
        host.Say("""{"view":"desk","key":"one","reset":true,"set":{"busy":true},"lists":{}}""");
        await host.Answer("open");
        host.Say("""{"view":"desk","key":"two","reset":true,"set":{"busy":false},"lists":{}}""");
        await RunUntil(() => other.IsCurrent);
        Assert.False(blocked.IsCurrent);
        Assert.False(other.Value<bool>("busy"));
    }

    [Fact]
    public async Task AnOlderCloseReplyCannotDeactivateTheNewOpening()
    {
        var host = await Ready();
        var first = client.Open("live");
        await host.Answer("open");
        client.Close(first);
        var closing = await host.Next();
        Assert.Equal("close", closing.Call);
        var second = client.Open("live");
        await host.Answer("open");
        host.Say($$$"""{"id":{{{closing.Id}}},"ok":{}}""");
        host.Say(LiveReset);
        var finished = false;
        client.Said += (name, _) => finished = name == "caughtUp";
        host.Say("""{"event":"caughtUp","with":{}}""");
        await RunUntil(() => finished);
        Assert.True(second.IsCurrent);
        Assert.Equal([1], second.Entries<int>("members"));
    }

    [Fact]
    public async Task QueuedFrameFromOldHostCannotReachTheSameObjectAfterReconnect()
    {
        var host = await Ready();
        var view = client.Open("live");
        await host.Answer("open");
        host.Say("""{"view":"live","key":"","gone":true,"set":{},"lists":{}}""");
        var late = await HoldNextFrame();
        host.Crash();
        var next = await Ready(which: 2);
        await next.Answer("open");
        next.Say(LiveReset);
        await RunUntil(() => view.IsCurrent);
        late();
        Assert.Same(view, client.Open("live"));
        Assert.False(view.IsGone);
        Assert.Equal([1], view.Entries<int>("members"));
    }

    [Fact]
    public async Task AClosedReferenceCannotCloseTheNextPageWithTheSameKey()
    {
        var host = await Ready();
        var first = client.Open("desk", "m");
        await host.Answer("open");
        client.Close(first);
        await host.Answer("close");
        var second = client.Open("desk", "m");
        await host.Answer("open");
        client.Close(first);
        Assert.Same(second, client.Open("desk", "m"));
    }

    [Theory]
    [InlineData("{}")]
    [InlineData("""{"error":{}}""")]
    [InlineData("""{"error":{"code":"test","message":4}}""")]
    public async Task IncompleteAnswersSettleEveryOutstandingRequest(string suffix)
    {
        var host = new FakeHost();
        var connection = new HostConnection(host.Input, host.Output, _ => { });
        await connection.Hello;
        var first = connection.Call("first");
        var second = connection.Call("second");
        var call = await host.Next();
        var fields = suffix == "{}" ? "" : "," + suffix[1..^1];
        host.Say("{\"id\":" + call.Id + fields + "}");
        host.Crash();
        await connection.Ended.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.True(first.IsCompleted);
        Assert.True(second.IsCompleted);
        Assert.Equal(HostException.Gone, (await Assert.ThrowsAsync<HostException>(() => first)).Code);
        Assert.Equal(HostException.Gone, (await Assert.ThrowsAsync<HostException>(() => second)).Code);
    }

    [Fact]
    public async Task QuittingDuringRecoveryKeepsTheRestartAliveUntilConfirmed()
    {
        var host = await Ready();
        host.Crash();
        await RunUntil(() => client.State == HostState.Restarting);
        Assert.Equal(HostException.Gone, await client.Quit());
        Assert.Equal(HostState.Restarting, client.State);
        var next = await Ready(which: 2);
        Assert.Equal(HostState.Ready, client.State);
        next.Crash();
        await RunUntil(() => client.State == HostState.Restarting);
        Assert.Null(await client.Quit(force: true));
        Assert.Equal(HostState.Ended, client.State);
    }

    [Fact]
    public async Task InitialStartupHasNoEditsToLose()
    {
        client.Start();
        Assert.Null(await client.Quit());
        Assert.Equal(HostState.Ended, client.State);
    }

    [Fact]
    public async Task QuittingAsksFirstWhenSomethingWouldBeLost()
    {
        var host = await Ready();
        var quit = client.Quit();
        Assert.False((await host.Answer("quit", """{"reason":"saveFailed"}""")).GetProperty("force").GetBoolean());
        Assert.Equal("saveFailed", await quit);
        Assert.Equal(HostState.Ready, client.State);
        quit = client.Quit(force: true);
        Assert.True((await host.Answer("quit")).GetProperty("force").GetBoolean());
        await host.InputEnds();
        host.Crash();
        Assert.Null(await quit);
        Assert.Equal(HostState.Ended, client.State);
        Assert.False(host.Killed);
        Assert.Single(hosts);
    }
}
