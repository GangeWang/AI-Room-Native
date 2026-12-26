using System.Diagnostics;
using System.IO.Pipes;
using System.Text;
using System.Text.Json;
using Xunit;

namespace AIROOM.Client.Tests;

/// <summary>Exercise the actual body and its two channels, not a model or a
/// broadcast service. This fixture never grants the floor to a spoken line.</summary>
public sealed class RealBodyTests : IDisposable
{
    static readonly string[] ExpectedTools = ["say", "pose", "expression", "motion", "describe_body"];
    readonly DirectoryInfo root = Directory.CreateTempSubdirectory("airoom-body-test-");
    readonly CancellationTokenSource deadline = new(TimeSpan.FromSeconds(20));
    readonly string secret = Guid.NewGuid().ToString("N");
    readonly string pipeName = "body-" + Guid.NewGuid().ToString("N");
    Process? child;

    Process Start(params string[] arguments)
    {
        var folder = Path.GetDirectoryName(HostFactAttribute.Executable!)!;
        var executable = Path.Combine(folder, "airoom-body.exe");
        Assert.True(File.Exists(executable), "Place airoom-body.exe beside airoom-host.exe.");
        var info = new ProcessStartInfo(executable)
        {
            UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = root.FullName,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(false), StandardOutputEncoding = new UTF8Encoding(false, true),
            StandardErrorEncoding = Encoding.UTF8
        };
        info.Environment.Clear();
        foreach (var key in new[] { "USERPROFILE", "HOME", "APPDATA", "LOCALAPPDATA", "TEMP", "TMP" })
            info.Environment[key] = root.CreateSubdirectory(key).FullName;
        info.Environment["SystemRoot"] = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        var swift = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';')
            .FirstOrDefault(path => Path.IsPathFullyQualified(path) && File.Exists(Path.Combine(path, "swiftCore.dll")));
        info.Environment["PATH"] = Environment.SystemDirectory + (swift is null ? "" : ";" + swift);
        info.Environment["AIROOM_BODY_SECRET"] = secret;
        foreach (var argument in arguments) info.ArgumentList.Add(argument);
        child = Process.Start(info)!;
        return child;
    }

    [HostFact]
    public async Task MissingArgumentsHaveNoStdout()
    {
        var process = Start();
        await process.WaitForExitAsync(deadline.Token);
        Assert.Equal(64, process.ExitCode);
        Assert.Empty(await process.StandardOutput.ReadToEndAsync(deadline.Token));
        Assert.Contains("usage: airoom-body", await process.StandardError.ReadToEndAsync(deadline.Token));
    }

    [HostFact]
    public async Task OnlyMcpRepliesUseStdoutAndThePipeControlsTheFloor()
    {
        await using var pipe = new NamedPipeServerStream("airoom-" + pipeName, PipeDirection.InOut, 1,
            PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
        var process = Start("--member", "Claude Code", "--socket", pipeName, "--english");
        await pipe.WaitForConnectionAsync(deadline.Token);
        using var reader = new StreamReader(pipe, new UTF8Encoding(false, true), leaveOpen: true);
        await using var writer = new StreamWriter(pipe, new UTF8Encoding(false), leaveOpen: true) { AutoFlush = true, NewLine = "\n" };
        var hello = JsonSerializer.Deserialize<JsonElement>((await reader.ReadLineAsync(deadline.Token))!);
        Assert.Equal("hello", hello.GetProperty("kind").GetString());
        Assert.Equal("Claude Code", hello.GetProperty("member").GetString());
        Assert.True(hello.GetProperty("secret").GetString() == secret);
        // Zero means voice-only, so no connection to a configured avatar is possible.
        await writer.WriteLineAsync(JsonSerializer.Serialize(new
        {
            kind = "config",
            config = new
            {
                member = "Claude Code", displayName = "試用者", port = 0, token = "", plugin = "offline",
                mouthParameter = "MouthOpen", voiceIdentifier = "", speechRate = 0.5, pitch = 1.0, english = true,
                arms = Array.Empty<string>()
            }
        }));
        await writer.WriteLineAsync("""{"kind":"floor","granted":false}""");
        await process.StandardInput.WriteLineAsync("not-json");
        await process.StandardInput.WriteLineAsync("""{"jsonrpc":"2.0","method":"notifications/initialized"}""");
        var helloReply = await Ask("initialize", new { protocolVersion = "2025-06-18" });
        Assert.Equal("airoom-body", helloReply.GetProperty("serverInfo").GetProperty("name").GetString());
        var list = await Ask("tools/list", new { });
        Assert.Equal(ExpectedTools.Order(),
            list.GetProperty("tools").EnumerateArray().Select(tool => tool.GetProperty("name").GetString()).Order());
        var pose = await Ask("tools/call", new { name = "pose", arguments = new { head_turn = 0.1 } });
        Assert.False(pose.GetProperty("isError").GetBoolean());
        var say = await Ask("tools/call", new { name = "say", arguments = new { text = "不可播放 🍊" } });
        Assert.True(say.GetProperty("isError").GetBoolean());
        Assert.Contains("do not hold the floor", Text(say));
        await writer.WriteLineAsync("""{"kind":"floor","granted":true}""");
        await WaitForStatus("yours");
        await writer.WriteLineAsync("""{"kind":"floor","granted":false}""");
        await WaitForStatus("not yours");
        _ = await Ask("ping", new { });
        process.StandardInput.Close();
        await process.WaitForExitAsync(deadline.Token);
        Assert.Equal(0, process.ExitCode);
        Assert.Empty(await process.StandardOutput.ReadToEndAsync(deadline.Token));
        Assert.DoesNotContain(secret, await process.StandardError.ReadToEndAsync(deadline.Token));

        static string Text(JsonElement result) => result.GetProperty("content")[0].GetProperty("text").GetString()!;

        async Task WaitForStatus(string expected)
        {
            while (true)
            {
                var status = Text(await Ask("tools/call", new { name = "describe_body", arguments = new { } }));
                if (status.Contains("Floor: " + expected)) return;
                await Task.Delay(10, deadline.Token);
            }
        }

        async Task<JsonElement> Ask(string method, object parameters)
        {
            var id = Guid.NewGuid().ToString();
            var request = JsonSerializer.Serialize(new { jsonrpc = "2.0", method, id, @params = parameters });
            await process.StandardInput.WriteLineAsync(request);
            var raw = await process.StandardOutput.ReadLineAsync(deadline.Token);
            Assert.NotNull(raw);
            Assert.DoesNotContain(secret, raw);
            var reply = JsonSerializer.Deserialize<JsonElement>(raw);
            Assert.Equal(id, reply.GetProperty("id").GetString());
            Assert.Equal("2.0", reply.GetProperty("jsonrpc").GetString());
            return reply.GetProperty("result");
        }
    }

    public void Dispose()
    {
        if (child is { HasExited: false })
        {
            child.Kill(entireProcessTree: true);
            child.WaitForExit(5000);
        }
        child?.Dispose();
        deadline.Dispose();
        root.Delete(recursive: true);
    }
}
