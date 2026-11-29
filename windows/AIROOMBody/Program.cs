using System.IO.Pipes;
using System.Text.Json;
using System.Text.Json.Nodes;
using AIROOMCore;

namespace AIROOMBody;

// A member's body during a live show. The member's own agent CLI starts this
// as its MCP server (stdio). It speaks and moves only when the agent calls a
// tool, and holds the last pose (VTube Studio drops an injected value after
// ~1 s without a resend). It has no behavior of its own: no idle motion —
// only blinking. Ported from macOS Sources/AIROOMBody/main.swift; the link to
// AI Room is a named pipe (Windows) instead of an AF_UNIX socket.
//
// stdout is the MCP channel. Nothing else may ever be written to it.

public static class Program
{
    static readonly object NoteLock = new();
    static void Note(string text)
    {
        try
        {
            lock (NoteLock) File.AppendAllText(
                Path.Combine(Path.GetTempPath(), "airoom-body-debug.log"),
                DateTime.Now.ToString("HH:mm:ss.fff ") + text + Environment.NewLine);
        }
        catch { }
    }

    public static async Task<int> Main(string[] arguments)
    {
        Note("process started: " + string.Join(" ", arguments));
        string? memberArg = null, pipeName = null;
        for (var index = 0; index + 1 < arguments.Length; index++)
        {
            if (arguments[index] == "--member") memberArg = arguments[index + 1];
            if (arguments[index] == "--pipe") pipeName = arguments[index + 1];
        }
        var englishArg = arguments.Contains("--english");
        if (memberArg is null || pipeName is null)
        {
            Console.Error.WriteLine("[airoom-body] usage: airoom-body --member <id> --pipe <name> [--english]");
            return 64;
        }
        var secret = Environment.GetEnvironmentVariable("AIROOM_BODY_SECRET") ?? "";

        RoomLink? room = null;
        if (secret.Length > 0)
        {
            room = await RoomLink.Connect(pipeName, secret, memberArg);
            Note("room link: " + (room is null ? "failed" : "connected"));
        }
        var body = new Body(new MemberID(memberArg), englishArg, room);
        body.Announce();
        Note("mcp stdin loop starting");

        _ = Task.Run(async () =>
        {
            try { await body.ReadRoomLoop(); }
            catch { body.RoomClosed(); }
        });

        // MCP on stdin; each request is handled concurrently, so pose works mid-say.
        var stdin = Console.OpenStandardInput();
        var pending = new List<byte>();
        var chunk = new byte[65_536];
        var calls = new List<Task>();
        while (true)
        {
            var count = 0;
            try { count = await stdin.ReadAsync(chunk); }
            catch (Exception error) { Note("stdin read failed: " + error.Message); break; }
            Note("stdin: " + count + " bytes");
            if (count <= 0) break;
            pending.AddRange(chunk[..count]);
            while (true)
            {
                var newline = pending.IndexOf((byte)0x0A);
                if (newline < 0) break;
                var line = System.Text.Encoding.UTF8.GetString(pending.Take(newline).ToArray());
                pending.RemoveRange(0, newline + 1);
                // Some clients prepend a BOM to their first line; strip it.
                line = line.TrimStart((char)0xFEFF, '\r');
                JsonObject? frame;
                try { frame = JsonSerializer.Deserialize<JsonObject>(line); }
                catch (JsonException) { Note("unparsable line: " + line[..Math.Min(line.Length, 120)]); continue; }
                if (frame is not null)
                {
                    var captured = frame;
                    calls.Add(Task.Run(() => body.Rpc(captured)));
                }
            }
            if (pending.Count > 1_000_000) return 65; // not an MCP client; give up
        }
        // The agent's CLI closed us: finish the replies, then end the show.
        await Task.WhenAll(calls);
        Note("stdin closed; exiting");
        body.RoomClosed();
        body.DisconnectVts();
        return 0;
    }
}

/// <summary>The local link to AI Room (the floor manager): a named pipe client.</summary>
public sealed class RoomLink
{
    static readonly object NoteLock = new();
    static void Note(string text)
    {
        try
        {
            lock (NoteLock) File.AppendAllText(
                Path.Combine(Path.GetTempPath(), "airoom-body-debug.log"),
                DateTime.Now.ToString("HH:mm:ss.fff ") + text + Environment.NewLine);
        }
        catch { }
    }

    readonly NamedPipeClientStream pipe;
    readonly StreamReader reader;

    RoomLink(NamedPipeClientStream pipe)
    {
        this.pipe = pipe;
        reader = new StreamReader(pipe);
    }

    public static async Task<RoomLink?> Connect(string pipeName, string secret, string member)
    {
        try
        {
            Note("connecting to " + pipeName);
            var pipe = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut,
                System.IO.Pipes.PipeOptions.Asynchronous);
            await pipe.ConnectAsync(5_000);
            Note("pipe connected");
            var link = new RoomLink(pipe);
            await link.Send(new LiveBodyMessage { Kind = LiveBodyMessage.KindHello, Member = member, Secret = secret });
            Note("hello sent");
            return link;
        }
        catch (Exception error)
        {
            Note("connect failed: " + error.Message);
            return null;
        }
    }

    public async Task Send(LiveBodyMessage message)
    {
        // Write bytes directly: StreamWriter.AutoFlush calls FlushFileBuffers,
        // which blocks until the other side reads - a deadlock when the room
        // is busy and nobody is draining the pipe.
        try
        {
            var bytes = System.Text.Encoding.UTF8.GetBytes(message.Line());
            pipe.Write(bytes, 0, bytes.Length);
        }
        catch { /* the room is gone; speaking is disabled until it is back */ }
    }

    /// <summary>Blocks; calls `handle` for each message until the pipe closes.</summary>
    public async Task ReadLoop(Action<LiveBodyMessage> handle)
    {
        while (true)
        {
            var line = await reader.ReadLineAsync();
            if (line is null) return;
            if (LiveBodyMessage.Parse(line) is { } message) handle(message);
        }
    }
}

/// <summary>One member's body: VTS client, blink-only animator, voice, tools.</summary>
public sealed class Body
{
    readonly MemberID member;
    readonly RoomLink? room;
    readonly VTubeStudioClient vts = new();
    readonly LivePoseAnimator animator = new(idle: false, blinks: true);
    readonly BodySpeech speech = new();
    readonly System.Diagnostics.Stopwatch clock = System.Diagnostics.Stopwatch.StartNew();
    readonly SemaphoreSlim gate = new(1, 1);

    bool english;
    LiveBodyConfig? config;
    bool connected;
    string modelName = "";
    List<VTSHotkey> hotkeys = [];
    List<VTSExpression> expressions = [];
    double motionUntil;
    string motionName = "";
    bool floor;
    bool speaking;
    string vtsNote = "";
    volatile bool roomOpen = true;

    public Body(MemberID member, bool english, RoomLink? room)
    {
        this.member = member;
        this.english = english;
        this.room = room;
    }

    double Now => clock.Elapsed.TotalSeconds;
    string BrowInput => LivePoseAnimator.BrowAngleInput(member);
    string T(string zh, string en) => english ? en : zh;

    public void Announce() { _ = room?.Send(new LiveBodyMessage { Kind = LiveBodyMessage.KindHello, Member = member.RawValue }); }

    public async Task ReadRoomLoop()
    {
        if (room is null) return;
        await room.ReadLoop(Received);
        RoomClosed();
    }

    void Received(LiveBodyMessage message)
    {
        Note("room msg: " + message.Kind);
        switch (message.Kind)
        {
            case LiveBodyMessage.KindConfig:
                if (config is not null || message.Config is null) return;
                config = message.Config;
                english = config.English;
                if (config.Port > 0) _ = Task.Run(ConnectVtsLoop);
                break;
            case LiveBodyMessage.KindFloor:
                floor = message.Granted ?? false;
                if (!floor && speaking) speech.Stop();
                break;
        }
    }

    public void RoomClosed()
    {
        roomOpen = false;
        floor = false;
        speech.Stop();
    }

    // MARK: VTube Studio

    async void ConnectVtsLoop()
    {
        var token = config?.Token ?? "";
        var attempt = 0;
        while (!connected && roomOpen)
        {
            var configuration = config;
            if (configuration is null) return;
            try
            {
                var result = await vts.ConnectAsync(configuration.Port, token, configuration.Plugin,
                    mayAsk: attempt == 0 && token.Length == 0, approvalTimeoutSeconds: 90);
                if (result.Token != token)
                {
                    token = result.Token;
                    _ = room?.Send(new LiveBodyMessage { Kind = LiveBodyMessage.KindToken, Member = member.RawValue, Token = result.Token });
                }
                modelName = result.Model.Name;
                connected = true;
                vtsNote = "";
            }
            catch (Exception error)
            {
                vtsNote = error.Message;
                attempt += 1;
                _ = room?.Send(new LiveBodyMessage
                {
                    Kind = LiveBodyMessage.KindStatus,
                    Member = member.RawValue,
                    Text = T("身體連不上 VTube Studio：", "Body cannot reach VTube Studio: ") + vtsNote,
                });
                try { await Task.Delay(Math.Min(10, 1 + attempt) * 1000); } catch { return; }
            }
        }
        if (!roomOpen) return;
        vts.ConnectionLost += () =>
        {
            connected = false;
            _ = room?.Send(new LiveBodyMessage
            {
                Kind = LiveBodyMessage.KindStatus,
                Member = member.RawValue,
                Text = T("身體和 VTube Studio 斷線，重連中", "Body lost VTube Studio; reconnecting"),
            });
            _ = Task.Run(ConnectVtsLoop);
        };
        var configured = config!;
        var explanations = new[] { "AI Room: left arm", "AI Room: right arm", "AI Room: left elbow", "AI Room: right elbow" };
        if (configured.Arms.Length == 4)
        {
            for (var index = 0; index < 4; index++)
            {
                try { await vts.CreateParameterAsync(configured.Arms[index], explanations[index], -1, 1, 0); }
                catch { /* the model may already carry it */ }
            }
        }
        try { await vts.CreateParameterAsync(BrowInput, "AI Room: brow angle (-1 angry, 1 worried)", -1, 1, 0); }
        catch { }
        hotkeys = await SafeHotkeys();
        expressions = await SafeExpressions();
        _ = room?.Send(new LiveBodyMessage
        {
            Kind = LiveBodyMessage.KindStatus,
            Member = member.RawValue,
            Text = T("身體已連上 VTube Studio（" + modelName + "）", "Body connected to VTube Studio (" + modelName + ")"),
        });
    }

    async Task<List<VTSHotkey>> SafeHotkeys()
    {
        try { return await vts.HotkeysAsync(); }
        catch { return []; }
    }

    async Task<List<VTSExpression>> SafeExpressions()
    {
        try { return await vts.ExpressionsAsync(); }
        catch { return []; }
    }

    public void DisconnectVts() => vts.Disconnect();

    /// <summary>Holds the pose: VTube Studio needs every value at least once a second.</summary>
    public async Task HoldLoop()
    {
        while (roomOpen)
        {
            await Task.Delay(33);
            var configuration = config;
            if (!connected || configuration is null) continue;
            var arms = configuration.Arms.Length == 4 ? new LivePoseAnimator.ArmInputs(configuration.Arms) : null;
            var frame = animator.Frame(Now, configuration.MouthParameter, arms, BrowInput);
            if (Now < motionUntil) frame = LivePoseAnimator.YieldingToMotion(frame, arms);
            vts.Inject(frame);
        }
    }

    // MARK: Tools

    public async Task<(string Text, bool Error)> Call(string name, JsonObject arguments)
    {
        var (command, error) = LiveBodyTools.Command(name, arguments);
        if (error is { } why) return (T("參數不對：", "Bad arguments: ") + why, true);
        if (command is null) return (T("沒有這個工具：", "No such tool: ") + name, true);
        switch (command.Kind)
        {
            case LiveBodyCommandKind.Say:
                return await Say(command.Text);
            case LiveBodyCommandKind.Pose:
                animator.Apply(command.Pose!, Now);
                return (connected ? T("好，正在擺這個姿勢。", "OK, moving into the pose.")
                    : T("已記下姿勢，但身體還沒連上 VTube Studio，看不到。", "Pose kept, but VTube Studio is not connected, so it is not visible."), false);
            case LiveBodyCommandKind.Expression:
                if (!connected) return (T("身體還沒連上 VTube Studio。", "VTube Studio is not connected."), true);
                return await SetExpression(command.Name, command.On);
            case LiveBodyCommandKind.Motion:
                if (!connected) return (T("身體還沒連上 VTube Studio。", "VTube Studio is not connected."), true);
                return await PlayMotion(command.Name, command.Seconds);
            default:
                if (connected)
                {
                    try { expressions = await vts.ExpressionsAsync(); } catch { }
                }
                return (Describe(), false);
        }
    }

    async Task<(string Text, bool Error)> Say(string text)
    {
        if (!floor)
        {
            return (T("現在不是你的發言時間，這句沒有說出來。等主持人說輪到你。",
                "You do not hold the floor; nothing was said. Wait until it is your turn."), true);
        }
        lock (gate)
        {
            if (speaking) return (T("你正在說上一句，等它念完再說。", "You are still speaking; wait for that line to finish."), true);
            speaking = true;
        }
        try
        {
            _ = room?.Send(new LiveBodyMessage { Kind = LiveBodyMessage.KindSpeech, Member = member.RawValue, Text = text });
            if (config is { } configuration)
            {
                await speech.SpeakAsync(text, configuration, value => animator.Mouth = value);
            }
            animator.Mouth = 0;
            var completed = floor;
            _ = room?.Send(new LiveBodyMessage { Kind = LiveBodyMessage.KindSpeech, Member = member.RawValue, Text = text, Done = true });
            return completed
                ? (T("說完了。", "Spoken."), false)
                : (T("說到一半被主持人收回了發言權。", "The host took the floor back mid-line."), true);
        }
        finally
        {
            lock (gate) speaking = false;
        }
    }

    async Task<(string Text, bool Error)> SetExpression(string wanted, bool on)
    {
        try { expressions = await vts.ExpressionsAsync(); } catch { }
        if (hotkeys.Count == 0) hotkeys = await SafeHotkeys();
        var target = LiveBodyTools.Expression(wanted, expressions, hotkeys);
        if (target is null)
        {
            var names = expressions.Select(expression => expression.Name).ToList();
            return (T("找不到這個表情。可用的：", "No such expression. Available: ")
                + (names.Count == 0 ? T("（無）", "(none)") : string.Join(", ", names)), true);
        }
        try
        {
            if (on)
            {
                foreach (var other in expressions.Where(other => other.Active && other.File != target.File))
                {
                    try { await vts.SetExpressionAsync(other.File, active: false); }
                    catch { }
                }
            }
            await vts.SetExpressionAsync(target.File, active: on);
        }
        catch (Exception error)
        {
            return (error.Message, true);
        }
        try { expressions = await vts.ExpressionsAsync(); } catch { }
        return on
            ? (T("已打開「" + target.Name + "」，其他表情已關掉。", "\"" + target.Name + "\" is on; the others are off."), false)
            : (T("已關掉「" + target.Name + "」。", "\"" + target.Name + "\" is off."), false);
    }

    async Task<(string Text, bool Error)> PlayMotion(string wanted, double seconds)
    {
        if (hotkeys.Count == 0) hotkeys = await SafeHotkeys();
        var hotkey = LiveBodyTools.Motion(wanted, hotkeys);
        if (hotkey is null)
        {
            var names = hotkeys.Where(item => item.PlaysAnimation).Select(item => item.Name).ToList();
            return (T("找不到這個動作。可用的：", "No such motion. Available: ")
                + (names.Count == 0 ? T("（無）", "(none)") : string.Join(", ", names)), true);
        }
        try { await vts.TriggerAsync(hotkey.Id); }
        catch (Exception error) { return (error.Message, true); }
        motionUntil = Now + seconds;
        motionName = hotkey.Name;
        return (T("正在播「" + hotkey.Name + "」；接下來 " + (int)seconds + " 秒頭和手交給動作，之後回到你最後擺的姿勢。",
            "Playing \"" + hotkey.Name + "\"; for " + (int)seconds + " s the motion moves your head and arms, then your last pose returns."), false);
    }

    string Describe()
    {
        var frame = animator.Frame(Now, config?.MouthParameter ?? "MouthOpen");
        var pose = string.Join(" ", frame.Take(11).Select(item => $"{item.Item1}={item.Item2:F2}"));
        var lines = new List<string>();
        if (config?.Port == 0)
        {
            lines.Add(T("你這次沒有 Live2D 模型，只有聲音；pose 和 expression 不會有畫面。",
                "You have no Live2D model this time, only a voice; pose and expression have no visible effect."));
        }
        else if (connected)
        {
            lines.Add(T("VTube Studio：已連上，模型「" + modelName + "」。", "VTube Studio: connected, model \"" + modelName + "\"."));
        }
        else
        {
            lines.Add(T("VTube Studio：尚未連上", "VTube Studio: not connected") + (vtsNote.Length == 0 ? "" : "（" + vtsNote + "）"));
        }
        lines.Add(T("發言權：", "Floor: ") + (floor
            ? T("在你手上，可以 say。", "yours; you may say.")
            : T("不在你手上，say 會被拒絕；動作照樣可以做。", "not yours; say is refused, moving is fine.")));
        var none = T("（無）", "(none)");
        lines.Add(T("表情（expression）：", "Expressions (expression): ")
            + (expressions.Count == 0 ? none : string.Join(", ", expressions.Select(expression => expression.Name))));
        var on = expressions.Where(expression => expression.Active).Select(expression => expression.Name).ToList();
        lines.Add(T("目前開著的表情：", "Expressions on now: ") + (on.Count == 0 ? none : string.Join(", ", on)));
        var motions = hotkeys.Where(hotkey => hotkey.PlaysAnimation).Select(hotkey => hotkey.Name).ToList();
        lines.Add(T("動作（motion）：", "Motions (motion): ") + (motions.Count == 0 ? none : string.Join(", ", motions)));
        if (Now < motionUntil)
        {
            lines.Add(T("正在播動作「" + motionName + "」，頭和手暫時交給它。", "Motion \"" + motionName + "\" is playing; it has your head and arms for now."));
        }
        lines.Add(T("眨眼會自己來；眉毛角度（brow_angle）要在模型參數設定把 " + BrowInput + " 接到眉毛角度才會動。",
            "You blink by yourself. brow_angle moves only if the model maps " + BrowInput + " to its brow-angle parameters."));
        lines.Add(T("目前姿勢：", "Current pose: ") + pose);
        lines.Add(T("手臂：", "Arms: ") + ((config?.Arms.Length ?? 0) == 4
            ? T("可以用 arm_left/arm_right/elbow_left/elbow_right。", "use arm_left/arm_right/elbow_left/elbow_right.")
            : T("這個模型沒有設定手臂。", "not set up on this model.")));
        lines.Add(T("不是每個模型都做了所有部位的形變；擺了沒動，就是這個模型沒做那個部位。",
            "Not every model is rigged for every part; if a pose shows nothing, that part is not rigged."));
        return string.Join("\n", lines);
    }

    // MARK: MCP

    static readonly object NoteLock = new();
    static void Note(string text)
    {
        try
        {
            lock (NoteLock) File.AppendAllText(
                Path.Combine(Path.GetTempPath(), "airoom-body-debug.log"),
                DateTime.Now.ToString("HH:mm:ss.fff ") + text + Environment.NewLine);
        }
        catch { }
    }

    public async Task Rpc(JsonObject message)
    {
        var method = message["method"]?.GetValue<string>();
        Note("rpc: " + method);
        var id = message["id"];
        if (id is null) return; // notifications need no reply
        try
        {
            switch (method)
            {
                case "initialize":
                {
                    var requested = message["params"] is JsonObject parameters && parameters["protocolVersion"] is { }
                        ? parameters["protocolVersion"].GetValue<string>() : null;
                    Out(MCPWire.Result(id, MCPWire.InitializeResult(requested, "airoom-body")));
                    break;
                }
                case "tools/list":
                    Out(MCPWire.Result(id, new JsonObject { ["tools"] = LiveBodyTools.Definitions(english).DeepClone() }));
                    break;
                case "tools/call":
                {
                    var parameters = message["params"] as JsonObject ?? [];
                    var (text, isError) = await Call(parameters["name"]?.GetValue<string>() ?? "",
                        parameters["arguments"] as JsonObject ?? []);
                    Out(MCPWire.Result(id, MCPWire.ToolResult(text, isError)));
                    break;
                }
                case "ping":
                    Out(MCPWire.Result(id, new JsonObject()));
                    break;
                default:
                    Out(MCPWire.Error(id, -32601, "Method not found"));
                    break;
            }
        }
        catch (Exception error)
        {
            Note("rpc failed: " + error);
        }
    }

    static void Out(string line) => Console.Write(line);
}
