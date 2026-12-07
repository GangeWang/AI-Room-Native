using System.IO.Pipes;
using System.Text.Json;
using System.Text.Json.Nodes;
using AIROOMCore;

namespace AIROOMBody;

/// <summary>Stdio MCP companion for one commander or worker. The app owns the workspace and all mutations.</summary>
internal static class CommandRoomMcpBridge
{
    public static async Task<int> RunAsync(string server, string pipeName)
    {
        var secret = Environment.GetEnvironmentVariable(CommandRoomMcp.SecretName);
        if (secret is null || server is not ("command" or "worktree")) return 64;
        using var input = new StreamReader(Console.OpenStandardInput(), CommandRoomMcp.Utf8);
        await using var output = Console.OpenStandardOutput();
        using var writes = new SemaphoreSlim(1);
        using var stop = new CancellationTokenSource();
        var calls = new List<Task>();
        try
        {
            while (await CommandRoomMcp.ReadAsync(input, stop.Token).ConfigureAwait(false) is { } request)
            {
                calls.RemoveAll(task => task.IsCompletedSuccessfully);
                if (calls.Count >= 12) await Task.WhenAny(calls).ConfigureAwait(false);
                calls.Add(ReplyAsync(request));
            }
        }
        catch (Exception error) when (error is IOException or JsonException) { return 65; }
        finally
        {
            stop.Cancel();
            await Task.WhenAll(calls).ConfigureAwait(false);
        }
        return 0;

        async Task ReplyAsync(JsonObject request)
        {
            if (request["id"] is not { } id) return;
            try
            {
                var arguments = request["params"] as JsonObject ?? new();
                var result = request["method"]?.GetValue<string>() switch
                {
                    "initialize" => MCPWire.Result(id, MCPWire.InitializeResult(arguments["protocolVersion"]?.GetValue<string>(), server)),
                    "ping" => MCPWire.Result(id, new()),
                    "tools/list" => MCPWire.Result(id, new() { ["tools"] = CommandRoomMcp.Tools(server) }),
                    "tools/call" => MCPWire.Result(id, await CallAsync(arguments, pipeName, secret, stop.Token).ConfigureAwait(false)),
                    _ => MCPWire.Error(id, -32601, "Method not found"),
                };
                await writes.WaitAsync(stop.Token).ConfigureAwait(false);
                try { await output.WriteAsync(CommandRoomMcp.Utf8.GetBytes(result), stop.Token).ConfigureAwait(false); }
                finally { writes.Release(); }
            }
            catch (Exception error) when (error is IOException or InvalidOperationException or OperationCanceledException) { }
        }
    }

    static async Task<JsonObject> CallAsync(JsonObject arguments, string pipeName, string secret, CancellationToken token)
    {
        try
        {
            await using var pipe = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut, PipeOptions.Asynchronous);
            await pipe.ConnectAsync(5_000, token).ConfigureAwait(false);
            await CommandRoomMcp.WriteAsync(pipe, new()
            {
                ["secret"] = secret,
                ["tool"] = arguments["name"]?.DeepClone(),
                ["arguments"] = arguments["arguments"]?.DeepClone(),
            }, token).ConfigureAwait(false);
            using var reader = new StreamReader(pipe, CommandRoomMcp.Utf8, leaveOpen: true);
            return await CommandRoomMcp.ReadAsync(reader, token).ConfigureAwait(false)
                ?? MCPWire.ToolResult("指揮室工具連線已關閉。", true);
        }
        catch (Exception error) when (error is IOException or TimeoutException or JsonException)
        {
            return MCPWire.ToolResult("無法連上指揮室。", true);
        }
    }
}
