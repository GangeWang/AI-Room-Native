using System.Collections.Concurrent;
using System.Diagnostics;
using AIROOM.Client;
using Xunit;

namespace AIROOM.Client.Tests;

/// <summary>Needs `airoom-host.exe` from `swift build` (AIROOM_HOST_EXE) and the Swift runtime on PATH.</summary>
public sealed class HostFactAttribute : FactAttribute
{
    public static readonly string? Executable = Environment.GetEnvironmentVariable("AIROOM_HOST_EXE");
    public HostFactAttribute() { if (Executable is null) Skip = "AIROOM_HOST_EXE is not set."; }
}

/// <summary>Both ends together, on made-up data. The host sees empty folders where the CLIs and their logins would be.</summary>
public sealed class RealHostTests : IDisposable
{
    private const string Member = "Claude Code";
    private readonly string folder = Directory.CreateTempSubdirectory("airoom-real-").FullName;
    private readonly BlockingCollection<Action> queue = [];
    private readonly List<HostProcess> hosts = [];
    private readonly HostClient client;

    public RealHostTests() => client = Client();

    public void Dispose()
    {
        foreach (var host in hosts) try { Process.GetProcessById(host.Id).WaitForExit(5000); } catch (Exception error) when (error is ArgumentException or InvalidOperationException) { }
        Directory.Delete(folder, recursive: true);
    }

    private HostClient Client() => new(() =>
    {
        var empty = Directory.CreateDirectory(Path.Combine(folder, "home")).FullName;
        var host = new HostProcess(HostFactAttribute.Executable!, new Dictionary<string, string?>
        {
            ["USERPROFILE"] = empty, ["LOCALAPPDATA"] = empty, ["APPDATA"] = empty, ["HOME"] = empty
        });
        hosts.Add(host);
        return host;
    }, Path.Combine(folder, "data"), queue.Add);

    private void Run(HostClient on, Func<bool> until)
    {
        var limit = DateTime.UtcNow.AddSeconds(20);
        while (!until())
        {
            Assert.True(DateTime.UtcNow < limit, $"stays {on.State} {on.Failure?.Message}");
            if (queue.TryTake(out var action, 20)) action();
        }
    }

    private sealed record Draft(string Text, int Edit);

    [HostFact]
    public async Task TypedTextSurvivesACrashOfTheHostAndASecondHostIsRefused()
    {
        client.Start();
        var (shell, desk) = (client.Open("shell"), client.Open("desk", Member));
        Run(client, () => shell.Value<bool>("isLoaded") && desk.IsCurrent);
        Assert.Equal("saved", shell.Value<string>("storage"));
        Assert.Contains(Member, shell.Entries("members").Select(entry => entry.Key));
        await client.Call("desk.draft", new { agent = Member, text = "還沒送出 🍵", edit = 1 });
        Run(client, () => desk.Value<Draft>("draft") is { Edit: 1 });
        await Task.Delay(1500); // The core waits for a pause in the typing before it saves.

        var second = Client();
        second.Start();
        Run(second, () => second.State == HostState.Failed);
        Assert.Equal("folderInUse", second.Failure!.Code);

        var crashed = Stopwatch.StartNew();
        Process.GetProcessById(hosts[0].Id).Kill();
        Run(client, () => client.State == HostState.Restarting);
        Run(client, () => client.State == HostState.Ready && desk.IsCurrent && desk.Value<Draft>("draft") is { Text.Length: > 0 });
        Assert.InRange(crashed.ElapsedMilliseconds, 0, 5000);
        Assert.Equal(new Draft("還沒送出 🍵", 0), desk.Value<Draft>("draft"));

        Assert.Null(await client.Quit());
        Assert.Equal(HostState.Ended, client.State);
    }

    [HostFact]
    public async Task PreparationCannotWriteInOldDataOrProvideALockForAnotherFolder()
    {
        using var host = new HostProcess(HostFactAttribute.Executable!, new Dictionary<string, string?>
        {
            ["APPDATA"] = folder, ["LOCALAPPDATA"] = folder, ["USERPROFILE"] = folder, ["HOME"] = folder
        });
        hosts.Add(host);
        var connection = new HostConnection(host.Input, host.Output, _ => { });
        try
        {
            await connection.Hello;
            var first = Path.Combine(folder, "first");
            var second = Directory.CreateDirectory(Path.Combine(folder, "second")).FullName;
            using var locked = File.Open(Path.Combine(second, ".airoom-host.lock"), FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None);
            Assert.Equal("oldAppUnreadable", (await Assert.ThrowsAsync<HostException>(
                () => connection.Call("oldApp.bring", new { root = first }))).Code);
            Assert.Equal("folderInUse", (await Assert.ThrowsAsync<HostException>(
                () => connection.Call("start", new { protocol = HostWire.Version, root = second }))).Code);

            var old = Directory.CreateDirectory(Path.Combine(folder, "AIROOMNative")).FullName;
            var original = Path.Combine(old, "state.json");
            await File.WriteAllTextAsync(original, "{}");
            foreach (var call in new[] { "oldApp.look", "oldApp.bring", "oldApp.abandon", "start" })
            {
                var error = await Assert.ThrowsAsync<HostException>(
                    () => connection.Call(call, new { protocol = HostWire.Version, root = old }));
                Assert.Equal("folderHasData", error.Code);
                Assert.Equal(original, Assert.Single(Directory.GetFileSystemEntries(old)));
                Assert.Equal("{}", await File.ReadAllTextAsync(original));
            }
        }
        finally
        {
            host.Input.Dispose();
            await connection.Ended.WaitAsync(TimeSpan.FromSeconds(5));
        }
    }

    [HostFact]
    public async Task OldDataIsLookedForBeforeAnythingIsOpened()
    {
        using var host = new HostProcess(HostFactAttribute.Executable!, new Dictionary<string, string?>
        {
            ["APPDATA"] = folder, ["LOCALAPPDATA"] = folder, ["USERPROFILE"] = folder
        });
        hosts.Add(host);
        var connection = new HostConnection(host.Input, host.Output, _ => { });
        await connection.Hello;
        var root = Path.Combine(folder, "data").Replace('\\', '/');
        var look = await connection.Call("oldApp.look", new { root });
        Assert.False(look.GetProperty("found").GetBoolean());
        Assert.True(look.GetProperty("isNew").GetBoolean());
        Assert.False(Directory.Exists(root));
        Assert.Equal("oldAppUnreadable", (await Assert.ThrowsAsync<HostException>(() => connection.Call("oldApp.bring", new { root }))).Code);
        Assert.Equal("moveUnfinished", (await Assert.ThrowsAsync<HostException>(async () =>
        {
            Directory.CreateDirectory(Path.Combine(root, ".from-old-app"));
            await connection.Call("start", new { protocol = HostWire.Version, root });
        })).Code);
        host.Input.Dispose();
        await connection.Ended.WaitAsync(TimeSpan.FromSeconds(5));
    }
}
