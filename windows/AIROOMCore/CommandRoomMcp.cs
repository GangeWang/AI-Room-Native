using System.IO.Pipes;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace AIROOMCore;

/// <summary>Tool definitions and a per-session authenticated link to the room.</summary>
public static class CommandRoomMcp
{
    public const string SecretName = "AIROOM_COMMAND_SECRET";
    public const int MaxFrame = 2_000_000;
    public static readonly UTF8Encoding Utf8 = new(false, true);

    public static JsonArray Tools(string server)
    {
        var read = Tool("read_worktree_file", "Read a UTF-8 file from the room. Use nextOffset to continue.", true,
            ("path", "string", true), ("offset", "integer", false));
        var list = Tool("list_worktree_directory", "List up to 200 entries. Omit path for the room root. Use nextAfter to continue.", true,
            ("path", "string", false), ("after", "string", false));
        return server switch
        {
            "command" => new(
                Tool("list_members", "List available room members and their tasks.", true),
                Tool("dispatch", "Start a background task. Reuse request_id for a retry. Use a new key for a deliberate new task. Supply files for workers that cannot claim their own.", false,
                    ("member", "string", true), ("instruction", "string", true), ("files", "array", false),
                    ("request_id", "string", false)),
                Tool("wait", "Wait for a task to complete, up to 150 seconds.", true,
                    ("task_ids", "array", false), ("timeout_seconds", "integer", false)),
                Tool("task_status", "Read a task's status, file claims, and commits.", true, ("task_id", "string", true)),
                Tool("cancel", "Stop a task and keep its uncommitted files.", false, ("task_id", "string", true)),
                Tool("ask_owner", "Send a question to the room owner and end this turn.", false, ("question", "string", true)),
                Tool("report", "Report progress. Set done only when the room is ready to deliver.", false,
                    ("summary", "string", true), ("done", "boolean", false)),
                read, list),
            "worktree" => new(
                Tool("claim_files", "Claim every path at once. The call reports conflicts without taking any claims.", false,
                    ("paths", "array", true)),
                Tool("write_worktree_file", "Write UTF-8 text to a claimed path in the room. Send null to delete. Use commit after editing.", false,
                    ("path", "string", true), ("content", "textOrNull", true)),
                Tool("commit", "Submit only this claimed file and release the claim. Risky changes wait for the owner.", false,
                    ("path", "string", true), ("message", "string", true)),
                read, list),
            _ => throw new ArgumentOutOfRangeException(nameof(server)),
        };
    }

    static JsonObject Tool(string name, string description, bool readOnly, params (string Key, string Type, bool Required)[] fields)
    {
        var properties = new JsonObject();
        var required = new JsonArray();
        foreach (var (key, type, isRequired) in fields)
        {
            var schema = new JsonObject { ["type"] = type };
            if (type == "textOrNull") schema["type"] = new JsonArray("string", "null");
            if (type == "array") schema["items"] = new JsonObject { ["type"] = "string" };
            properties[key] = schema;
            if (isRequired) required.Add(key);
        }
        return new()
        {
            ["name"] = name,
            ["description"] = description,
            ["inputSchema"] = new JsonObject
            {
                ["type"] = "object", ["properties"] = properties, ["required"] = required, ["additionalProperties"] = false,
            },
            ["annotations"] = new JsonObject { ["readOnlyHint"] = readOnly, ["openWorldHint"] = false },
        };
    }

    public static async Task<JsonObject?> ReadAsync(StreamReader reader, CancellationToken token)
    {
        var line = await reader.ReadLineAsync(token).ConfigureAwait(false);
        if (line is null) return null;
        if (line.Length > MaxFrame) throw new IOException("指揮室工具訊息過大。");
        return JsonNode.Parse(line) as JsonObject ?? throw new IOException("指揮室工具訊息格式錯誤。");
    }

    public static Task WriteAsync(Stream stream, JsonObject value, CancellationToken token) =>
        stream.WriteAsync(Utf8.GetBytes(value.ToJsonString() + "\n").AsMemory(), token).AsTask();
}

public sealed class CommandRoomToolLink : IDisposable
{
    readonly CancellationTokenSource stop = new();
    readonly Task listening;
    int closed;
    readonly string secret = RandomNumberGenerator.GetHexString(64);
    readonly string pipe = "airoom-command-" + Guid.NewGuid().ToString("N");
    readonly Func<string, JsonObject, CancellationToken, Task<JsonObject>> handle;

    public CommandRoomToolLink(Func<string, JsonObject, CancellationToken, Task<JsonObject>> handle)
    {
        this.handle = handle;
        listening = AcceptAsync(stop.Token);
    }

    public LiveBodyLaunch Launch(string executable, string server) => new(executable,
        ["--command-room-tools", server, pipe], pipe)
    {
        Server = server,
        EnvironmentOverrides = new() { [CommandRoomMcp.SecretName] = secret },
    };

    async Task AcceptAsync(CancellationToken token)
    {
        while (!token.IsCancellationRequested)
        {
            var server = new NamedPipeServerStream(pipe, PipeDirection.InOut, 16, PipeTransmissionMode.Byte,
                PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
            try
            {
                await server.WaitForConnectionAsync(token).ConfigureAwait(false);
                _ = ServeAsync(server, token);
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested)
            {
                server.Dispose();
                return;
            }
            catch
            {
                server.Dispose();
                throw;
            }
        }
    }

    async Task ServeAsync(NamedPipeServerStream pipeStream, CancellationToken token)
    {
        await using var connection = pipeStream;
        try
        {
            using var reader = new StreamReader(connection, CommandRoomMcp.Utf8, leaveOpen: true);
            using var authentication = CancellationTokenSource.CreateLinkedTokenSource(token);
            authentication.CancelAfter(TimeSpan.FromSeconds(5));
            var request = await CommandRoomMcp.ReadAsync(reader, authentication.Token).ConfigureAwait(false);
            if (request?["secret"] is not JsonValue value || !value.TryGetValue<string>(out var received)
                || !CryptographicOperations.FixedTimeEquals(Encoding.ASCII.GetBytes(received), Encoding.ASCII.GetBytes(secret)))
                return;
            var name = request["tool"]?.GetValue<string>() ?? "";
            var result = await handle(name, request["arguments"] as JsonObject ?? new(), token).ConfigureAwait(false);
            await CommandRoomMcp.WriteAsync(connection, result, token).ConfigureAwait(false);
        }
        catch (Exception error) when (error is IOException or InvalidOperationException or System.Text.Json.JsonException
            or OperationCanceledException or ArgumentException) { }
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref closed, 1) != 0) return;
        stop.Cancel();
        _ = listening.ContinueWith(task =>
        {
            _ = task.Exception;
            stop.Dispose();
        }, CancellationToken.None, TaskContinuationOptions.ExecuteSynchronously, TaskScheduler.Default);
    }
}
