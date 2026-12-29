using System.Collections.Concurrent;
using System.Diagnostics;
using AIROOM.Client;
using Xunit;
using Xunit.Abstractions;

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
    private readonly DirectoryInfo folder = Directory.CreateTempSubdirectory("airoom-real-");
    private readonly BlockingCollection<Action> queue = [];
    private readonly List<(HostProcess Host, Process? Observer)> hosts = [];
    private readonly ITestOutputHelper output;
    private readonly HostClient client;

    public RealHostTests(ITestOutputHelper output)
    {
        this.output = output;
        client = Client();
    }

    public void Dispose()
    {
        foreach (var (host, observer) in hosts)
        {
            // An assertion can end the test before Quit. Let that child release its lock too.
            try { host.Input.Dispose(); } catch (InvalidOperationException) { }
            if (observer is null) continue;
            using (observer)
            {
                // Record only the status, never the child's environment, output or file paths.
                output.WriteLine(observer.WaitForExit(5000)
                    ? $"airoom-host exit 0x{observer.ExitCode:X8}"
                    : "airoom-host still running after 5 s");
            }
        }
        folder.Delete(recursive: true);
    }

    private HostProcess StartHost()
    {
        var host = new HostProcess(HostFactAttribute.Executable!,
            OfflineProfile.ForChild(folder, Environment.GetEnvironmentVariable("PATH")), inheritEnvironment: false);
        // Hold the handle now. A failed hello may arrive after the process
        // and its PID have disappeared, even before the test gets to Dispose.
        Process? observer = null;
        try
        {
            observer = Process.GetProcessById(host.Id);
            _ = observer.SafeHandle;
        }
        catch (Exception error) when (error is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            observer?.Dispose();
            observer = null;
            output.WriteLine("airoom-host exit status unavailable");
        }
        hosts.Add((host, observer));
        return host;
    }

    private string Data => Path.Combine(folder.FullName, "data");
    private HostClient Client() => new(StartHost, Data, queue.Add);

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
    public async Task TheLoginFolderCannotMoveUntilTheHostExits()
    {
        OfflineProfile.Seed(Data);
        var tool = Path.Combine(folder.FullName, "claude.exe");
        File.Copy(Path.Combine(Environment.SystemDirectory, "where.exe"), tool);
        client.Start();
        var shell = client.Open("shell");
        Run(client, () => shell.Value<bool>("isLoaded"));
        await client.Call("settings.setProgramPath", new { program = Member, path = tool.Replace('\\', '/') });

        // Exercise the default folder in the real host. Never open the returned commands.
        async Task<FileInfo> Request() =>
            new(Assert.IsType<string>(await client.Call<string>("settings.loginScript", new { program = Member })));
        var first = await Request();
        var second = await Request();
        var root = first.Directory!.Parent!;
        Assert.Equal(Path.Combine(folder.FullName, "temp"), root.Parent!.FullName, ignoreCase: true);
        Assert.Equal(root.FullName, second.Directory!.Parent!.FullName);
        Assert.NotEqual(first.DirectoryName, second.DirectoryName);
        Assert.True(first.Exists);
        Assert.True(second.Exists);
        var released = Path.Combine(folder.FullName, "released");
        var blocked = Assert.Throws<IOException>(() => Directory.Move(root.FullName, released));
        Assert.Equal(32, blocked.HResult & 0xffff); // ERROR_SHARING_VIOLATION

        Assert.Null(await client.Quit());
        var observer = Assert.Single(hosts).Observer;
        Assert.NotNull(observer);
        await observer.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(0, observer.ExitCode);
        Directory.Move(root.FullName, released);
        foreach (var script in new[] { first, second })
            Assert.True(File.Exists(Path.Combine(released, script.Directory!.Name, script.Name)));
    }

    [HostFact]
    public async Task TypedTextSurvivesACrashOfTheHostAndASecondHostIsRefused()
    {
        OfflineProfile.Seed(Data);
        client.Start();
        var (shell, desk) = (client.Open("shell"), client.Open("desk", Member));
        Run(client, () => shell.Value<bool>("isLoaded") && desk.IsCurrent);
        Assert.Equal("dev", client.Version); // No AIROOM_VERSION from the test runner.
        Assert.Equal("saved", shell.Value<string>("storage"));
        Assert.Equal("QA", shell.Value<string>("ownerName"));
        Assert.Contains(Member, shell.Entries("members").Select(entry => entry.Key));
        await client.Call("desk.draft", new { agent = Member, text = "還沒送出 🍵", edit = 1 });
        Run(client, () => desk.Value<Draft>("draft") is { Edit: 1 });
        await Task.Delay(1500); // The core waits for a pause in the typing before it saves.

        var second = Client();
        second.Start();
        Run(second, () => second.State == HostState.Failed);
        Assert.Equal("folderInUse", second.Failure!.Code);

        var crashed = Stopwatch.StartNew();
        hosts[0].Host.Kill();
        Run(client, () => client.State == HostState.Restarting);
        Run(client, () => client.State == HostState.Ready && shell.IsCurrent && shell.Value<bool>("isLoaded") &&
            desk.IsCurrent && desk.Value<Draft>("draft") is { Text.Length: > 0 });
        Assert.InRange(crashed.ElapsedMilliseconds, 0, 5000);
        Assert.Equal("QA", shell.Value<string>("ownerName"));
        Assert.Equal(new Draft("還沒送出 🍵", 0), desk.Value<Draft>("draft"));

        Assert.Null(await client.Quit());
        Assert.Equal(HostState.Ended, client.State);
    }

    [HostFact]
    public async Task ALongTrialFolderStaysExclusiveUntilTheHostExits()
    {
        foreach (var length in new[] { 259, 260, 300 })
        {
            var home = Path.Combine(folder.FullName, $"長路徑 {length}");
            const string tail = @"\data\.airoom-host.lock";
            while (home.Length + tail.Length + 80 < length)
                home = Path.Combine(home, new string('x', 64));
            home = Path.Combine(home, new string('測', length - home.Length - tail.Length - 1));
            var data = new AIROOM.Desktop.Installation(["--data", home]).DataFolder;
            var marker = Path.Combine(data, ".airoom-host.lock");
            Assert.Equal(length, marker.Length);
            OfflineProfile.Seed(data);

            HostClient Open()
            {
                var host = new HostClient(StartHost, data, queue.Add);
                host.Start();
                return host;
            }

            var first = Open();
            var shell = first.Open("shell");
            Run(first, () => first.State == HostState.Failed || shell.Value<bool>("isLoaded"));
            Assert.True(first.State == HostState.Ready, $"Lock path {length}: {first.Failure?.Code}");
            Assert.Equal("saved", shell.Value<string>("storage"));
            Assert.True(File.Exists(marker));
            var observer = hosts[^1].Observer;
            Assert.NotNull(observer);
            var second = Open();
            Run(second, () => second.State is HostState.Failed or HostState.Ready);
            Assert.Equal("folderInUse", second.Failure?.Code);
            Assert.Null(await first.Quit());
            await observer.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(5));
            Assert.Equal(0, observer.ExitCode);

            var reopened = Open();
            var restored = reopened.Open("shell");
            Run(reopened, () => reopened.State == HostState.Failed || restored.Value<bool>("isLoaded"));
            Assert.Equal("QA", restored.Value<string>("ownerName"));
            Assert.Null(await reopened.Quit());
        }
    }

    [HostFact]
    public async Task PreparationCannotWriteInOldDataOrProvideALockForAnotherFolder()
    {
        using var host = StartHost();
        var connection = new HostConnection(host.Input, host.Output, _ => { });
        try
        {
            Assert.Equal("dev", await connection.Hello);
            var first = Path.Combine(folder.FullName, "first");
            var second = folder.CreateSubdirectory("second").FullName;
            using var locked = File.Open(Path.Combine(second, ".airoom-host.lock"), FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None);
            Assert.Equal("oldAppUnreadable", (await Assert.ThrowsAsync<HostException>(
                () => connection.Call("oldApp.bring", new { root = first }))).Code);
            Assert.Equal("folderInUse", (await Assert.ThrowsAsync<HostException>(
                () => connection.Call("start", new { protocol = HostWire.Version, root = second }))).Code);

            var old = folder.CreateSubdirectory(Path.Combine("APPDATA", "AIROOMNative")).FullName;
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
        using var host = StartHost();
        var connection = new HostConnection(host.Input, host.Output, _ => { });
        Assert.Equal("dev", await connection.Hello);
        var root = Data.Replace('\\', '/');
        Assert.False(Directory.Exists(root));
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
