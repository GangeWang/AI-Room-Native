using System.Text.Json;
using AIROOMCore;
using Xunit;

namespace AIROOMCore.Tests;

public sealed class CommandRoomSetupTests
{
    static readonly CommandRoomDraft Draft = new("Review / 草稿", "Review the committed sample",
        MemberID.Claude, [MemberID.Claude, MemberID.Codex], 10);
    static readonly CommandRoomRepository Repository = new(@"C:\example\owner", new string('a', 40));
    const string Storage = @"C:\example\rooms";

    [Fact]
    public async Task CheckpointsBeforeGitAndPreservesForeignRooms()
    {
        var workspace = new FakeWorkspace();
        var checkpoints = new List<string>();
        var setup = new CommandRoomSetup(workspace, Storage);
        var state = CoreJson.Deserialize<SavedState>("""{"commandRooms":[{"foreign":{"keep":37}}]}""");
        workspace.OnPrepare = (_, _, _) =>
        {
            Assert.Equal("preparing", Assert.Single(checkpoints));
            return Task.CompletedTask;
        };
        var result = await setup.CreateAsync(Draft, Repository, (record, replace) =>
        {
            checkpoints.Add(record.Status);
            state.CommandRooms = CommandRoomArchive.Checkpoint(state.CommandRooms, record, replace);
        });
        Assert.Null(result.Error);
        Assert.Collection(checkpoints, status => Assert.Equal("preparing", status), status => Assert.Equal("paused", status));
        var rooms = state.CommandRooms!.Value;
        Assert.Equal(37, rooms[0].GetProperty("foreign").GetProperty("keep").GetInt32());
        var saved = rooms[1];
        Assert.Equal(Repository.Commit, saved.GetProperty("head").GetString());
        Assert.Equal(JsonValueKind.Number, saved.GetProperty("createdAt").ValueKind);
        Assert.Equal(JsonValueKind.Number, saved.GetProperty("entries")[0].GetProperty("at").ValueKind);
        Assert.Equal(0, saved.GetProperty("budget").GetProperty("used").GetInt32());
        Assert.Equal(10, saved.GetProperty("budget").GetProperty("limit").GetInt32());
        Assert.Equal(2, saved.GetProperty("members").GetArrayLength());
        Assert.StartsWith("command-room/", saved.GetProperty("branch").GetString());
        Assert.DoesNotContain("/", Path.GetFileName(result.Workspace));
        var password = "command-room-test-only";
        var exported = PortableExportCodec.Open(PortableExportCodec.Seal(new(state, []), password, 10_000), password);
        var (visible, unreadable) = CommandRoomHistory.Read(exported.State.CommandRooms);
        Assert.Equal(1, unreadable);
        Assert.Equal(result.Id, Assert.Single(visible).Id);
    }

    [Fact]
    public async Task RejectedFirstCheckpointNeverTouchesGit()
    {
        var workspace = new FakeWorkspace();
        var setup = new CommandRoomSetup(workspace, Storage);
        await Assert.ThrowsAsync<IOException>(() => setup.CreateAsync(Draft, Repository, (_, _) =>
            throw new IOException("simulated storage failure")));
        Assert.Equal(0, workspace.Preparations);
    }

    [Fact]
    public async Task CancellationAfterFirstCheckpointRecordsStopped()
    {
        using var cancellation = new CancellationTokenSource();
        var workspace = new FakeWorkspace
        {
            OnPrepare = (_, _, _) =>
            {
                cancellation.Cancel();
                return Task.FromCanceled(cancellation.Token);
            },
        };
        var setup = new CommandRoomSetup(workspace, Storage);
        var records = new List<CommandRoomSetupRecord>();
        var result = await setup.CreateAsync(Draft, Repository, (record, _) => records.Add(record), cancellation.Token);
        Assert.NotNull(result.Error);
        Assert.Equal("stopped", records[^1].Status);
        Assert.Null(records[^1].Head);
        Assert.Equal(records[0].Id, records[^1].Id);
    }

    [Fact]
    public async Task GitFailureLeavesTheRoomAndExistingArchivesIntact()
    {
        var workspace = new FakeWorkspace { OnPrepare = (_, _, _) => throw new IOException("simulated clone failure") };
        var setup = new CommandRoomSetup(workspace, Storage);
        JsonElement? rooms = null;
        var result = await setup.CreateAsync(Draft, Repository,
            (record, replace) => rooms = CommandRoomArchive.Checkpoint(rooms, record, replace));
        Assert.Contains("simulated clone failure", result.Error);
        var (_, count) = CommandRoomHistory.Read(rooms);
        Assert.Equal(0, count);
        Assert.Equal("stopped", rooms!.Value[0].GetProperty("status").GetString());
    }

    [Fact]
    public async Task UnknownRoomContainerCannotBeReplacedDuringSetup()
    {
        var workspace = new FakeWorkspace();
        var setup = new CommandRoomSetup(workspace, Storage);
        var state = CoreJson.Deserialize<SavedState>("""{"commandRooms":{"schema":2}}""");
        await Assert.ThrowsAsync<IOException>(() => setup.CreateAsync(Draft, Repository,
            (record, replace) => state.CommandRooms = CommandRoomArchive.Checkpoint(state.CommandRooms, record, replace)));
        Assert.Equal(0, workspace.Preparations);
        Assert.Equal(2, state.CommandRooms!.Value.GetProperty("schema").GetInt32());
    }

    [Fact]
    public async Task PreparationUsesOnlyTheConfirmedCommitAndPreservesTheOwnersIndex()
    {
        using var files = new Scratch();
        var repo = Directory.CreateDirectory(Path.Combine(files.Root, "專案 空格")).FullName;
        var git = new CommandRoomGitProcess();
        await RunGit(git, repo, "init", "--quiet", "--template=", "--initial-branch=main");
        var tracked = Path.Combine(repo, "review.txt");
        await File.WriteAllTextAsync(tracked, "committed text");
        await RunGit(git, repo, "add", "--", "review.txt");
        await RunGit(git, repo, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
            "commit", "--quiet", "-m", "Initial fixture");
        await File.WriteAllTextAsync(tracked, "staged edit");
        await RunGit(git, repo, "add", "--", "review.txt");
        await File.WriteAllTextAsync(tracked, "uncommitted work");
        await File.WriteAllTextAsync(Path.Combine(repo, "local-only.txt"), "untracked file");
        var before = await RunGit(git, repo, "status", "--porcelain=v1");
        var workspace = new CommandRoomWorkspace(git);
        var nested = Directory.CreateDirectory(Path.Combine(repo, "nested")).FullName;
        var selected = await workspace.InspectAsync(nested);
        Assert.Equal(repo, selected.Root, ignoreCase: true);
        var setup = new CommandRoomSetup(workspace, Path.Combine(files.Root, "room git"));
        JsonElement? rooms = null;
        var result = await setup.CreateAsync(Draft, selected,
            (record, replace) => rooms = CommandRoomArchive.Checkpoint(rooms, record, replace));

        Assert.Null(result.Error);
        Assert.Equal("committed text", await File.ReadAllTextAsync(Path.Combine(result.Workspace, "review.txt")));
        Assert.False(File.Exists(Path.Combine(result.Workspace, "local-only.txt")));
        Assert.StartsWith("gitdir:", await File.ReadAllTextAsync(Path.Combine(result.Workspace, ".git")));
        Assert.StartsWith("command-room/", await RunGit(git, result.Workspace, "branch", "--show-current"));
        Assert.Equal(selected.Commit, (await RunGit(git, result.Workspace, "rev-parse", "HEAD")).Trim());
        Assert.Equal("main", (await RunGit(git, repo, "branch", "--show-current")).Trim());
        Assert.Equal("uncommitted work", await File.ReadAllTextAsync(tracked));
        Assert.Equal("staged edit", await RunGit(git, repo, "show", ":review.txt"));
        Assert.Equal(before, await RunGit(git, repo, "status", "--porcelain=v1"));
    }

    [Fact]
    public async Task ChangedHeadAfterConfirmationDoesNotCreateTheWorkArea()
    {
        using var files = new Scratch();
        var repo = Directory.CreateDirectory(Path.Combine(files.Root, "owner")).FullName;
        var git = new CommandRoomGitProcess();
        await RunGit(git, repo, "init", "--quiet", "--template=", "--initial-branch=main");
        await RunGit(git, repo, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
            "commit", "--allow-empty", "--quiet", "-m", "First");
        var workspace = new CommandRoomWorkspace(git);
        var selected = await workspace.InspectAsync(repo);
        await RunGit(git, repo, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
            "commit", "--allow-empty", "--quiet", "-m", "Second");
        var setup = new CommandRoomSetup(workspace, Path.Combine(files.Root, "room-git"));
        var records = new List<CommandRoomSetupRecord>();
        var result = await setup.CreateAsync(Draft, selected, (record, _) => records.Add(record));

        Assert.Contains("提交已變更", result.Error);
        Assert.Equal("stopped", records[^1].Status);
        Assert.False(Directory.Exists(Path.Combine(repo, CommandRoomCheckout.WorkArea)));
    }

    [Fact]
    public async Task ExplicitProjectRuleThatIncludesTheWorkAreaPreventsCheckout()
    {
        using var files = new Scratch();
        var repo = Directory.CreateDirectory(Path.Combine(files.Root, "owner")).FullName;
        var git = new CommandRoomGitProcess();
        await RunGit(git, repo, "init", "--quiet", "--template=", "--initial-branch=main");
        await File.WriteAllTextAsync(Path.Combine(repo, ".gitignore"), "!/.airoom-wip/\n");
        await RunGit(git, repo, "add", "--", ".gitignore");
        await RunGit(git, repo, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
            "commit", "--quiet", "-m", "Fixture");
        var workspace = new CommandRoomWorkspace(git);
        var selected = await workspace.InspectAsync(repo);
        var setup = new CommandRoomSetup(workspace, Path.Combine(files.Root, "room-git"));
        var result = await setup.CreateAsync(Draft, selected, (_, _) => { });

        Assert.Contains("無法確認 Git 已排除", result.Error);
        Assert.False(Directory.Exists(Path.Combine(repo, CommandRoomCheckout.WorkArea)));
    }

    [Fact]
    public async Task GitAdapterCanReportAnUnbornBranchWithoutWorkspaceSideEffects()
    {
        using var files = new Scratch();
        Directory.CreateDirectory(Path.Combine(files.Root, ".git"));
        var git = new RecordingGit(new(0, files.Root + "\n", ""), new(1, "", ""));
        var workspace = new CommandRoomWorkspace(git);

        var failure = await Assert.ThrowsAsync<IOException>(() => workspace.InspectAsync(files.Root));
        Assert.Contains("提交紀錄", failure.Message);
        Assert.Collection(git.Calls,
            arguments => Assert.Equal("rev-parse --show-toplevel", string.Join(' ', arguments)),
            arguments => Assert.Equal("rev-parse --verify HEAD^{commit}", string.Join(' ', arguments)));
        Assert.False(Directory.Exists(Path.Combine(files.Root, CommandRoomCheckout.WorkArea)));
    }

    static async Task<string> RunGit(CommandRoomGitProcess git, string folder, params string[] args)
    {
        var result = await git.RunAsync(folder, args, CancellationToken.None);
        Assert.True(result.ExitCode == 0, result.Error);
        return result.Output;
    }

    sealed class RecordingGit(params CommandRoomGitResult[] replies) : ICommandRoomGit
    {
        public List<IReadOnlyList<string>> Calls { get; } = [];
        public Task<CommandRoomGitResult> RunAsync(string folder, IReadOnlyList<string> arguments,
            CancellationToken cancellation)
        {
            cancellation.ThrowIfCancellationRequested();
            Calls.Add(arguments);
            return Task.FromResult(replies[Calls.Count - 1]);
        }
    }

    sealed class FakeWorkspace : ICommandRoomWorkspace
    {
        public Func<CommandRoomRepository, CommandRoomCheckout, CancellationToken, Task>? OnPrepare { get; set; }
        public int Preparations { get; private set; }
        public Task<CommandRoomRepository> InspectAsync(string folder, CancellationToken cancellation = default) =>
            Task.FromResult(Repository);
        public Task PrepareAsync(CommandRoomRepository repository, CommandRoomCheckout checkout, CancellationToken cancellation)
        {
            Preparations++;
            return OnPrepare?.Invoke(repository, checkout, cancellation) ?? Task.CompletedTask;
        }
    }

    sealed class Scratch : IDisposable
    {
        public string Root { get; } = Directory.CreateTempSubdirectory("airoom-command-room-").FullName;
        public void Dispose()
        {
            foreach (var file in Directory.EnumerateFiles(Root, "*", SearchOption.AllDirectories))
                File.SetAttributes(file, File.GetAttributes(file) & ~FileAttributes.ReadOnly);
            Directory.Delete(Root, recursive: true);
        }
    }
}
