using System.Diagnostics;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace AIROOMCore;

/// <summary>How a member's body is started as an MCP server by that member's own CLI.</summary>
public sealed record LiveBodyLaunch(string Command, string[] Arguments, string PipeName)
{
    public Dictionary<string, string>? EnvironmentOverrides { get; init; }
}

/// <summary>Command lines and configuration for a show-long agent session whose
/// only tools are its body. Pure, so the isolation rules are unit-tested.
/// Ported from macOS LiveAgentSession.swift: the Windows transport to AI Room
/// is a named pipe, passed through the body's own arguments.</summary>
public static class LiveAgentPlan
{
    /// <summary>MCP tools can take as long as a spoken line.</summary>
    public const int ToolTimeoutSeconds = 180;

    public static string[] ClaudeArguments(LiveBodyLaunch body, string model, string effort)
    {
        var server = new JsonObject { ["command"] = body.Command, ["args"] = new JsonArray(body.Arguments.Select(argument => JsonValue.Create(argument)).ToArray()) };
        if (body.EnvironmentOverrides is { } env && env.Count > 0)
        {
            var entries = new JsonObject();
            foreach (var pair in env) entries[pair.Key] = pair.Value;
            server["env"] = entries;
        }
        var config = new JsonObject { ["mcpServers"] = new JsonObject { [LiveBodyTools.Server] = server } };
        var json = config.ToJsonString();
        // No built-in tools at all; only this MCP server, and only its tools are allowed.
        var args = new List<string>
        {
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--tools", "", "--strict-mcp-config", "--mcp-config", json,
            "--allowedTools", $"mcp__{LiveBodyTools.Server}",
        };
        if (model.Length > 0) args.AddRange(["--model", model]);
        if (effort.Length > 0) args.AddRange(["--effort", effort]);
        return [.. args];
    }

    /// <summary>Codex features that bring their own tools; all off for a live session.</summary>
    public static readonly string[] CodexFeaturesOff =
    [
        "plugins", "apps", "computer_use", "browser_use", "browser_use_external", "in_app_browser",
        "multi_agent", "shell_tool", "unified_exec", "image_generation", "code_mode_host", "hooks",
        "skill_mcp_dependency_install", "tool_suggest", "goals", "sleep_tool", "web_search_request",
    ];

    /// <summary>`thread/start` config. `userServers` are the MCP servers in the
    /// user's own Codex config (from `codex mcp list --json`); each is turned
    /// off so the body is the only tool.</summary>
    public static JsonObject CodexThreadConfig(LiveBodyLaunch body, IReadOnlyList<string> userServers)
    {
        var config = new JsonObject { ["web_search"] = "disabled" };
        foreach (var feature in CodexFeaturesOff) config[$"features.{feature}"] = false;
        foreach (var name in userServers.Where(name => name != LiveBodyTools.Server))
        {
            config[$"mcp_servers.{name}.enabled"] = false;
        }
        var key = $"mcp_servers.{LiveBodyTools.Server}";
        config[$"{key}.command"] = body.Command;
        config[$"{key}.args"] = new JsonArray(body.Arguments.Select(argument => JsonValue.Create(argument)).ToArray());
        if (body.EnvironmentOverrides is { } env && env.Count > 0)
        {
            var entries = new JsonObject();
            foreach (var pair in env) entries[pair.Key] = pair.Value;
            config[$"{key}.env"] = entries;
        }
        config[$"{key}.tool_timeout_sec"] = ToolTimeoutSeconds;
        return config;
    }

    /// <summary>Enabled servers from `codex mcp list --json`.</summary>
    public static List<string> EnabledCodexServers(string listJson)
    {
        var result = new List<string>();
        try
        {
            var element = JsonSerializer.Deserialize<JsonElement>(listJson);
            if (element.ValueKind == JsonValueKind.Array)
            {
                foreach (var entry in element.EnumerateArray())
                {
                    if (entry.ValueKind != JsonValueKind.Object
                        || !entry.TryGetProperty("name", out var name) || name.ValueKind != JsonValueKind.String) continue;
                    var enabled = !entry.TryGetProperty("enabled", out var flag) || flag.ValueKind == JsonValueKind.True;
                    if (enabled) result.Add(name.GetString()!);
                }
            }
        }
        catch (JsonException) { }
        return result;
    }

    public static string ClaudeUserMessage(string text) =>
        new JsonObject
        {
            ["type"] = "user",
            ["message"] = new JsonObject { ["role"] = "user", ["content"] = text },
        }.ToJsonString() + "\n";
}

/// <summary>One member's agent, alive for the whole show. AI Room feeds it what
/// happens in the room; one message is in flight at a time and whatever
/// arrives meanwhile is delivered together when that turn ends.
/// Ported from macOS LiveAgentSession: claude speaks stream-json over stdio,
/// codex speaks the app-server JSON-RPC over stdio.</summary>
public sealed class LiveAgentSession : IDisposable
{
    public enum Kind { Claude, Codex }

    readonly Kind kind;
    readonly string binary;
    readonly string cwd;
    readonly LiveBodyLaunch body;
    readonly string model;
    readonly string effort;
    readonly object gate = new();
    Process? process;
    System.IO.StreamWriter? input;
    volatile bool ready;
    bool busy;
    bool stopped;
    readonly List<(Guid Id, string Text)> pending = [];
    readonly List<Guid> inFlight = [];
    readonly Dictionary<Guid, TaskCompletionSource<bool>> waiters = [];
    // Codex
    int nextID = 10;
    string? threadID;
    readonly List<string> userServers = [];

    /// <summary>Called on the session's reader thread.</summary>
    public Action<string>? OnExit;
    public Action<string>? OnNote;

    public LiveAgentSession(Kind kind, string binary, string cwd, LiveBodyLaunch body, string model = "", string effort = "")
    {
        this.kind = kind;
        this.binary = binary;
        this.cwd = cwd;
        this.body = body;
        this.model = model;
        this.effort = effort;
    }

    public bool IsBusy
    {
        get
        {
            lock (gate) return busy || pending.Count > 0;
        }
    }

    public void Start()
    {
        if (kind == Kind.Codex) userServers.AddRange(CodexUserServers());
        var startInfo = new ProcessStartInfo(binary)
        {
            WorkingDirectory = cwd,
            UseShellExecute = false,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = false,
            CreateNoWindow = true,
            StandardOutputEncoding = System.Text.Encoding.UTF8,
        };
        foreach (var pair in PrivacyGuard.CliEnvironment(
                     Environment.GetEnvironmentVariables().Cast<System.Collections.DictionaryEntry>()
                         .ToDictionary(entry => (string)entry.Key, entry => entry.Value as string ?? ""), binary))
        {
            startInfo.Environment[pair.Key] = pair.Value;
        }
        startInfo.Environment["MCP_TOOL_TIMEOUT"] = (LiveAgentPlan.ToolTimeoutSeconds * 1000).ToString();
        switch (kind)
        {
            case Kind.Claude:
                foreach (var argument in LiveAgentPlan.ClaudeArguments(body, model, effort)) startInfo.ArgumentList.Add(argument);
                break;
            case Kind.Codex:
                startInfo.ArgumentList.Add("app-server");
                startInfo.ArgumentList.Add("--listen");
                startInfo.ArgumentList.Add("stdio://");
                break;
        }
        var spawned = new Process { StartInfo = startInfo };
        spawned.EnableRaisingEvents = true;
        spawned.Exited += (_, _) => Finished($"exited ({(spawned.HasExited ? spawned.ExitCode : 0)})");
        if (!spawned.Start()) throw NativeCLIError.ProcessFailed("agent 無法啟動");
        process = spawned;
        input = spawned.StandardInput;
        input.AutoFlush = true;
        _ = Task.Run(ReadLoop);
        if (kind == Kind.Claude)
        {
            lock (gate) ready = true;
            Pump();
        }
        else
        {
            Write(Line(new JsonObject
            {
                ["id"] = 1,
                ["method"] = "initialize",
                ["params"] = new JsonObject
                {
                    ["clientInfo"] = new JsonObject { ["name"] = "airoom_native", ["title"] = "AI Room Native", ["version"] = "0.2.0" },
                },
            }));
        }
    }

    /// <summary>Queues `text`; it is sent as soon as the agent is free.</summary>
    public void Send(string text) => Enqueue(text);

    /// <summary>Sends `text` and waits for the end of the turn that carries it.
    /// Returns false on timeout or when the session ends first.</summary>
    public async Task<bool> SendAndWaitAsync(string text, double timeout, CancellationToken token = default)
    {
        var id = Enqueue(text);
        var waiter = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (gate)
        {
            if (stopped)
            {
                return false;
            }
            waiters[id] = waiter;
        }
        var timeoutTask = Task.Delay(TimeSpan.FromSeconds(Math.Max(1, timeout)), token)
            .ContinueWith(_ => Resume(id, false), TaskScheduler.Default);
        try
        {
            var finished = await Task.WhenAny(waiter.Task, timeoutTask);
            return finished == waiter.Task && waiter.Task.Result;
        }
        finally
        {
            lock (gate) waiters.Remove(id);
        }
    }

    public void Stop()
    {
        TaskCompletionSource<bool>[] all;
        Process? alive;
        lock (gate)
        {
            stopped = true;
            alive = process;
            all = [.. waiters.Values];
            waiters.Clear();
        }
        foreach (var waiter in all) waiter.TrySetResult(false);
        try { input?.Close(); } catch { }
        try
        {
            if (alive is { HasExited: false })
            {
                alive.Kill(entireProcessTree: true);
            }
        }
        catch { }
    }

    public void Dispose() => Stop();

    // MARK: Delivery

    Guid Enqueue(string text)
    {
        var id = Guid.NewGuid();
        lock (gate) pending.Add((id, text));
        Pump();
        return id;
    }

    void Pump()
    {
        string text;
        lock (gate)
        {
            if (!ready || busy || stopped || pending.Count == 0) return;
            text = LiveBodyPrompt.Batch([.. pending.Select(item => item.Text)]);
            busy = true;
            inFlight.AddRange(pending.Select(item => item.Id));
            pending.Clear();
        }
        switch (kind)
        {
            case Kind.Claude:
                Write(LiveAgentPlan.ClaudeUserMessage(text));
                break;
            case Kind.Codex:
                int id;
                string? thread;
                lock (gate)
                {
                    id = nextID;
                    nextID += 1;
                    thread = threadID;
                }
                if (thread is null) return;
                var turnParams = new JsonObject
                {
                    ["threadId"] = thread,
                    ["input"] = new JsonArray(new JsonObject { ["type"] = "text", ["text"] = text }),
                };
                if (model.Length > 0) turnParams["model"] = model;
                if (effort.Length > 0) turnParams["effort"] = effort;
                Write(Line(new JsonObject { ["id"] = id, ["method"] = "turn/start", ["params"] = turnParams }));
                break;
        }
    }

    void TurnEnded()
    {
        Guid[] done;
        lock (gate)
        {
            busy = false;
            done = [.. inFlight];
            inFlight.Clear();
        }
        foreach (var id in done) Resume(id, true);
        Pump();
    }

    void Resume(Guid id, bool value)
    {
        TaskCompletionSource<bool>? waiter;
        lock (gate) waiters.Remove(id, out waiter);
        waiter?.TrySetResult(value);
    }

    void Finished(string reason)
    {
        TaskCompletionSource<bool>[] all;
        bool wasStopped;
        lock (gate)
        {
            wasStopped = stopped;
            stopped = true;
            all = [.. waiters.Values];
            waiters.Clear();
        }
        foreach (var waiter in all) waiter.TrySetResult(false);
        if (!wasStopped) OnExit?.Invoke(reason);
    }

    void Write(string line)
    {
        try { input?.Write(line); }
        catch (Exception error) { OnNote?.Invoke("write failed: " + error.Message); }
    }

    static string Line(JsonObject frame) => frame.ToJsonString() + "\n";

    // MARK: Reading

    void ReadLoop()
    {
        var buffer = new System.Text.StringBuilder();
        var output = process!.StandardOutput;
        try
        {
            while (true)
            {
                var line = output.ReadLine();
                if (line is null) break;
                JsonObject? frame;
                try
                {
                    frame = JsonSerializer.Deserialize<JsonObject>(line);
                }
                catch (JsonException)
                {
                    continue;
                }
                if (frame is not null) Handle(frame);
            }
        }
        catch (Exception)
        {
            // The stream died with the process; the Exited event reports it.
        }
    }

    void Handle(JsonObject frame)
    {
        switch (kind)
        {
            case Kind.Claude:
            {
                var type = frame["type"]?.GetValue<string>();
                if (type == "result") TurnEnded();
                if (type == "system" && frame["subtype"]?.GetValue<string>() == "init"
                    && frame["mcp_servers"] is JsonArray servers)
                {
                    foreach (var item in servers.OfType<JsonObject>())
                    {
                        if (item["name"]?.GetValue<string>() == LiveBodyTools.Server
                            && item["status"]?.GetValue<string>() != "connected")
                        {
                            OnNote?.Invoke("body tool not connected: " + (item["status"]?.GetValue<string>() ?? "missing"));
                        }
                    }
                }
                break;
            }
            case Kind.Codex:
                HandleCodex(frame);
                break;
        }
    }

    void HandleCodex(JsonObject frame)
    {
        if (frame["method"] is { } method && frame["id"] is not null)
        {
            // A server request (approval, elicitation): never granted here.
            Write(Line(new JsonObject
            {
                ["id"] = frame["id"]!.DeepClone(),
                ["result"] = new JsonObject { ["decision"] = "deny" },
            }));
            return;
        }
        if (frame["id"] is { } idValue)
        {
            var id = idValue is JsonValue value && value.TryGetValue<int>(out var number) ? number : -1;
            if (frame["error"] is JsonObject error)
            {
                OnNote?.Invoke("codex error: " + (error["message"]?.GetValue<string>() ?? error.ToJsonString()));
                if (id == 2) Finished("thread/start failed");
                else TurnEnded();
                return;
            }
            if (id == 1)
            {
                Write(Line(new JsonObject { ["method"] = "initialized" }));
                Write(Line(new JsonObject
                {
                    ["id"] = 2,
                    ["method"] = "thread/start",
                    ["params"] = new JsonObject
                    {
                        ["cwd"] = cwd,
                        ["approvalPolicy"] = "never",
                        ["sandbox"] = "read-only",
                        ["ephemeral"] = true,
                        ["config"] = LiveAgentPlan.CodexThreadConfig(body, userServers),
                    },
                }));
            }
            else if (id == 2 && frame["result"] is JsonObject result
                     && result["thread"] is JsonObject thread
                     && thread["id"] is { } threadIDValue)
            {
                lock (gate)
                {
                    threadID = threadIDValue.GetValue<string>();
                    ready = true;
                }
                Pump();
            }
            return;
        }
        switch (frame["method"]?.GetValue<string>())
        {
            case "turn/completed":
                TurnEnded();
                break;
            case "mcpServer/startupStatus/updated":
                if (frame["params"] is JsonObject parameters
                    && parameters["name"]?.GetValue<string>() == LiveBodyTools.Server
                    && parameters["status"]?.GetValue<string>() == "failed")
                {
                    OnNote?.Invoke("body tool failed to start");
                }
                break;
        }
    }

    /// <summary>MCP servers in the user's own Codex config, so each can be switched off.</summary>
    List<string> CodexUserServers()
    {
        try
        {
            var startInfo = new ProcessStartInfo(binary)
            {
                WorkingDirectory = cwd,
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = false,
                RedirectStandardInput = false,
                CreateNoWindow = true,
            };
            startInfo.ArgumentList.Add("-c");
            startInfo.ArgumentList.Add("features.plugins=false");
            startInfo.ArgumentList.Add("mcp");
            startInfo.ArgumentList.Add("list");
            startInfo.ArgumentList.Add("--json");
            foreach (var pair in PrivacyGuard.CliEnvironment(
                         Environment.GetEnvironmentVariables().Cast<System.Collections.DictionaryEntry>()
                             .ToDictionary(entry => (string)entry.Key, entry => entry.Value as string ?? ""), binary))
            {
                startInfo.Environment[pair.Key] = pair.Value;
            }
            using var process = Process.Start(startInfo);
            if (process is null) return [];
            var json = process.StandardOutput.ReadToEnd();
            process.WaitForExit(15_000);
            return LiveAgentPlan.EnabledCodexServers(json);
        }
        catch
        {
            return [];
        }
    }
}
