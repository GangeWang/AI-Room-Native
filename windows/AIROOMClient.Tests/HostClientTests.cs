using System.Collections.Concurrent;
using System.IO.Pipelines;
using System.Text.Json;
using AIROOM.Client;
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
    private readonly BlockingCollection<Action> queue = [];
    private readonly ConcurrentQueue<FakeHost> hosts = new();
    private Func<FakeHost> make = () => new FakeHost();
    private readonly HostClient client;

    public HostClientTests()
    {
        client = new HostClient(() => { var host = make(); hosts.Enqueue(host); return host; }, @"C:\data", queue.Add);
    }

    private void Run(Func<bool> until)
    {
        var limit = DateTime.UtcNow.AddSeconds(5);
        while (!until())
        {
            Assert.True(DateTime.UtcNow < limit, $"stays {client.State} {client.Failure?.Message}");
            if (queue.TryTake(out var action, 20)) action();
        }
    }

    private async Task<FakeHost> Ready(int which = 1)
    {
        if (which == 1) client.Start();
        Run(() => hosts.Count == which);
        var host = hosts.Last();
        Assert.Equal("C:/data", (await host.Answer("start")).GetProperty("root").GetString());
        Run(() => client.State == HostState.Ready);
        return host;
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
        Run(() => changes.Count == 3);
        Assert.Equal(["at,busy,messages", "messages", "busy"], changes);
        Assert.True(desk.Value<bool>("busy"));
        Assert.Equal(1766620800123, desk.Value<DateTimeOffset>("at").ToUnixTimeMilliseconds());
        Assert.Equal(["b", "c"], desk.Entries("messages").Select(entry => entry.Key));
        Assert.Equal(["二", "三"], desk.Entries("messages").Select(entry => entry.Value.GetProperty("body").GetString()));
        host.Say("""{"view":"desk","key":"m","gone":true,"set":{},"lists":{}}""");
        Run(() => desk.IsGone);
        Assert.Empty(desk.Entries("messages"));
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
        Run(() => desk.IsCurrent);
        var call = client.Call("desk.submit");
        await host.Next();
        host.Crash();
        Run(() => client.State == HostState.Restarting);
        Assert.Equal(HostException.Gone, (await Assert.ThrowsAsync<HostException>(() => call)).Code);
        Assert.False(desk.IsCurrent);
        Assert.Equal(1, desk.Value<int>("n"));
        var next = await Ready(which: 2);
        Assert.Equal("m", (await next.Answer("open")).GetProperty("key").GetString());
        // Nothing the old host still had to say may reach the page now.
        next.Say("""{"view":"desk","key":"m","reset":true,"set":{"n":2},"lists":{}}""");
        Run(() => desk.IsCurrent);
        Assert.Equal(2, desk.Value<int>("n"));
    }

    [Fact]
    public async Task OneThatKeepsCrashingIsLeftAlone()
    {
        make = () => { var host = new FakeHost(); host.Crash(); return host; };
        client.Start();
        Run(() => client.State == HostState.Failed);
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
        Run(() => client.State == HostState.Failed);
        Assert.Equal("protocol", client.Failure!.Code);
        await hosts.Single().InputEnds();

        make = () => new FakeHost();
        client.Retry();
        Run(() => hosts.Count == 2);
        var (id, _, _) = await hosts.Last().Next();
        hosts.Last().Say($$$"""{"id":{{{id}}},"error":{"code":"folderInUse","message":""}}""");
        Run(() => client.State == HostState.Failed);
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
        Run(() => first.IsCurrent);
        host.Say(change);
        Assert.True(queue.TryTake(out var late, 5000));

        client.Close(first);
        var second = client.Open("desk", "m");
        late();
        Assert.False(second.IsCurrent);
        Assert.Empty(second.Entries("rows"));
        await host.Answer("close");
        await host.Answer("open");
        host.Say(reset);
        Run(() => second.IsCurrent);
        client.Close(first);
        host.Say(change);
        Run(() => second.Entries("rows").Count == 2);
        Assert.Equal([1, 2], second.Entries<int>("rows"));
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
        Run(() => client.State == HostState.Restarting);
        Assert.Equal(HostException.Gone, await client.Quit());
        Assert.Equal(HostState.Restarting, client.State);
        var next = await Ready(which: 2);
        Assert.Equal(HostState.Ready, client.State);
        next.Crash();
        Run(() => client.State == HostState.Restarting);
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
