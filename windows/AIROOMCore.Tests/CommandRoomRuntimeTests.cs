using AIROOMCore;
using Xunit;

namespace AIROOMCore.Tests;

public sealed class CommandRoomRuntimeTests
{
    const string Plan = """
        {"reply":"I'll assign it.","tasks":[{"member":"Codex","instruction":"Update the notes","files":["new.txt","notes.txt"]}]}
        """;
    const string Worker = """
        {"summary":"Reviewed","changes":[{"path":"new.txt","content":"new text","message":"Add the notes"},
          {"path":"notes.txt","content":null,"message":"Delete old notes"},
          {"path":"unassigned.txt","content":"forbidden","message":"Do not apply"}]}
        """;

    [Theory]
    [InlineData(Executor.Claude)]
    [InlineData(Executor.Codex)]
    public async Task CommandRoomLiveTurn(Executor executor)
    {
        if (Environment.GetEnvironmentVariable("AIROOM_LIVE_COMMAND_ROOM") != "1") return;
        using var scenario = new GitScenario();
        await File.WriteAllTextAsync(Path.Combine(scenario.Owner, "sample.txt"), "synthetic local fixture");
        var room = await scenario.MakeRoom();
        var agent = new LiveAgent(executor);
        using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(2));
        var runtime = new CommandRoomRuntime(agent, scenario.Files);
        await runtime.RunAsync(room, "確認流程。回傳 reply 為 READY、tasks 為空陣列、waitForOwner 為 true 的 JSON。",
            next => room = next, timeout.Token);
        Assert.Contains(room.Entries, entry => entry.Kind == "commander" && entry.Body.Contains("READY", StringComparison.OrdinalIgnoreCase));
        Assert.Empty(room.Tasks);
        Assert.Equal(1, room.Budget.Used);
    }

    [Fact]
    public async Task CommandRoomLiveWorkflow()
    {
        if (Environment.GetEnvironmentVariable("AIROOM_LIVE_COMMAND_ROOM") != "1") return;
        using var scenario = new GitScenario();
        await File.WriteAllTextAsync(Path.Combine(scenario.Owner, "sample.txt"), "synthetic local fixture");
        var room = await scenario.MakeRoom();
        var runtime = new CommandRoomRuntime(new LiveAgent(Executor.Codex), scenario.Files);
        using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(3));
        await runtime.RunAsync(room, "合成測試。若還沒有這次的任務結果，派一位 Codex 建立 result.txt，內容只能是 READY。"
            + "只有該任務 done 後，才輸出 done:true 且不派其他任務。不要停下詢問。",
            next => room = next, timeout.Token);
        Assert.True(room.Status == "finished", string.Join(Environment.NewLine, room.Entries.Select(entry => $"{entry.Kind}: {entry.Body}")));
        Assert.Equal("READY", (await File.ReadAllTextAsync(Path.Combine(scenario.Checkout.Locate(room).Folder,
            "result.txt"), timeout.Token)).Trim());
        Assert.False(File.Exists(Path.Combine(scenario.Owner, "result.txt")));
    }

    [Fact]
    public async Task RuntimeDispatchesAndRequiresApprovalBeforeDeletion()
    {
        var files = new FakeFiles();
        var agents = new FakeAgents(new(Plan), new(Worker));
        var runtime = new CommandRoomRuntime(agents, files);
        var room = Room();
        await runtime.RunAsync(room, "開始", next => room = next, CancellationToken.None);

        Assert.Equal(2, room.Budget.Used);
        Assert.Equal("new.txt", Assert.Single(files.Committed));
        var task = CommandRoomProtocol.RuntimeRecord<CommandRoomTask>(Assert.Single(room.Tasks));
        Assert.Equal("done", task.Status);
        Assert.Equal("unassigned.txt", Assert.Single(task.UnclaimedChanges));
        var card = CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>(Assert.Single(room.Approvals));
        Assert.Null(card.Decision);
        Assert.Equal("deletesFile", card.Reason);
        Assert.Null(card.WindowsReview!.Edit.Content);
        await runtime.DecideAsync(room, card.Id, true, null, next => room = next, CancellationToken.None);
        Assert.Collection(files.Committed, path => Assert.Equal("new.txt", path), path => Assert.Equal("notes.txt", path));
        Assert.Equal("approved", CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>(room.Approvals[0]).Decision);
    }

    [Fact]
    public async Task UsedBudgetCheckpointsAndNewLimitLetsTaskContinue()
    {
        var room = Room(limit: 1);
        var agents = new FakeAgents(new(Plan), new("""{"summary":"done","changes":[]}"""),
            new("""{"reply":"complete","done":true}"""));
        var runtime = new CommandRoomRuntime(agents, new FakeFiles());
        await runtime.RunAsync(room, "", next => room = next, CancellationToken.None);
        Assert.Equal(1, agents.Calls);
        Assert.Equal("queued", CommandRoomProtocol.RuntimeRecord<CommandRoomTask>(room.Tasks[0]).Status);
        var limit = CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>(Assert.Single(room.Approvals));
        Assert.Equal("budgetExhausted", limit.Reason);
        await runtime.DecideAsync(room, limit.Id, true, 0, next => room = next, CancellationToken.None);
        await runtime.RunAsync(room, "", next => room = next, CancellationToken.None);
        Assert.Equal("finished", room.Status);
        Assert.Equal(3, room.Budget.Used);
        Assert.Contains(room.Approvals.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>),
            item => item.Reason == "remote" && item.Decision is null);
    }

    [Fact]
    public async Task QuotaFailureBeforeExecutionRefundsBudgetAndRetainsTask()
    {
        var room = Room();
        var agents = new FakeAgents(new(Plan), new("", "quota exceeded", true, true));
        await new CommandRoomRuntime(agents, new FakeFiles()).RunAsync(room, "", next => room = next, CancellationToken.None);
        Assert.Equal(1, room.Budget.Used);
        Assert.Equal("waitingQuota", CommandRoomProtocol.RuntimeRecord<CommandRoomTask>(room.Tasks[0]).Status);
        Assert.Equal("paused", room.Status);
    }

    [Fact]
    public async Task FailureBeforeSendDoesNotConsumeBudget()
    {
        var room = Room();
        await new CommandRoomRuntime(new FakeAgents(new CommandRoomAgentReply("", "unavailable", Sent: false)), new FakeFiles())
            .RunAsync(room, "", next => room = next, CancellationToken.None);
        Assert.Equal(0, room.Budget.Used);
        Assert.Equal("paused", room.Status);
    }

    [Theory]
    [InlineData("../secret.txt")]
    [InlineData("C:\\foo.txt")]
    [InlineData("safe.txt:stream")]
    [InlineData(".git/config")]
    [InlineData("a/.. /b")]
    [InlineData("dir/COM1.txt")]
    public void WindowsUnsafePathsAreRejected(string path) =>
        Assert.Throws<IOException>(() => CommandRoomPath.Normalize(path));

    [Fact]
    public void CommandRoomCliUsesReadOnlyWorkspaceAndRestrictsTools()
    {
        var codex = CommandPlan.Arguments(Executor.Codex, ExecutionAccess.CommandRoomRead);
        Assert.Contains("read-only", codex);
        Assert.Contains("web_search=\"disabled\"", codex);
        var claude = CommandPlan.Arguments(Executor.Claude, ExecutionAccess.CommandRoomRead);
        Assert.Contains("Read,Glob,Grep", claude);
        Assert.Contains("--strict-mcp-config", claude);
        Assert.DoesNotContain("acceptEdits", claude);
    }

    [Fact]
    public async Task InterruptedTaskDoesNotRestartWhenRoomResumes()
    {
        var room = Room() with { Status = "running" };
        var task = new CommandRoomTask(Guid.NewGuid(), MemberID.Codex, "working", ["notes.txt"], "running", "", [], [],
            DateTimeOffset.UtcNow);
        room = room with { Tasks = [CommandRoomProtocol.ToRecord(task)] };
        var agents = new FakeAgents(new CommandRoomAgentReply("""{"reply":"ok","waitForOwner":true}"""));
        await new CommandRoomRuntime(agents, new FakeFiles()).RunAsync(room, "", next => room = next, CancellationToken.None);
        Assert.Equal(1, agents.Calls);
        Assert.Equal("interrupted", CommandRoomProtocol.RuntimeRecord<CommandRoomTask>(room.Tasks[0]).Status);
    }

    [Fact]
    public async Task LocalGitAppliesOneFilePerCommitAndHandsBackVerifiedHead()
    {
        using var scenario = new GitScenario();
        var original = scenario.Owner;
        await scenario.Git(original, "init", "--quiet", "--template=");
        await File.WriteAllTextAsync(Path.Combine(original, "notes.txt"), "existing notes");
        await scenario.Git(original, "add", "--", "notes.txt");
        await scenario.Git(original, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--quiet", "-m", "base");
        var room = await scenario.MakeRoom();
        var initial = room.Head;
        var runtime = new CommandRoomRuntime(new FakeAgents(new(Plan), new(Worker)), scenario.Files);
        await runtime.RunAsync(room, "", next => room = next, CancellationToken.None);
        Assert.NotEqual(initial, room.Head);
        var local = scenario.Checkout.Locate(room);
        Assert.True(File.Exists(Path.Combine(local.Folder, "notes.txt")));
        Assert.Equal("new text", await File.ReadAllTextAsync(Path.Combine(local.Folder, "new.txt")));
        Assert.False(File.Exists(Path.Combine(local.Folder, "unassigned.txt")));
        var card = CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>(Assert.Single(room.Approvals));
        await runtime.DecideAsync(room, card.Id, true, null, next => room = next, CancellationToken.None);
        Assert.False(File.Exists(Path.Combine(local.Folder, "notes.txt")));
        var delivery = scenario.Delivery;
        var review = await delivery.PreviewAsync(room, CancellationToken.None);
        Assert.Contains("new.txt", review.Changes);
        var result = await delivery.DeliverAsync(room, review, false, false, "", "", CancellationToken.None);
        Assert.Equal(room.Head, result.Head);
        Assert.Equal(room.Head, (await scenario.Git(original, "rev-parse", "refs/heads/" + room.Branch)).Trim());
        Assert.Equal(initial, (await scenario.Git(original, "rev-parse", "HEAD")).Trim());
        Assert.Equal("existing notes", await File.ReadAllTextAsync(Path.Combine(original, "notes.txt")));
        Assert.False(File.Exists(Path.Combine(original, "new.txt")));
        Assert.Equal("2", (await scenario.Git(original, "rev-list", "--count", $"{initial}..{room.Head}")).Trim());
    }

    [Fact]
    public async Task AtomicDeliveryRefusesToOverwriteExistingBranch()
    {
        using var scenario = new GitScenario();
        await File.WriteAllTextAsync(Path.Combine(scenario.Owner, "notes.txt"), "initial");
        var room = await scenario.MakeRoom();
        var baseHash = room.Head!;
        var runtime = new CommandRoomRuntime(new FakeAgents(new(Plan), new(Worker)), scenario.Files);
        await runtime.RunAsync(room, "", next => room = next, CancellationToken.None);
        var preview = await scenario.Delivery.PreviewAsync(room, CancellationToken.None);
        await scenario.Git(scenario.Owner, "update-ref", "refs/heads/" + room.Branch, baseHash);
        await Assert.ThrowsAsync<IOException>(() => scenario.Delivery.DeliverAsync(room, preview, false, false, "", "",
            CancellationToken.None));
        Assert.Equal(baseHash, (await scenario.Git(scenario.Owner, "rev-parse", room.Branch)).Trim());
    }

    [Fact]
    public async Task InitializationExcludesSecretsAndStartsAReadyRoom()
    {
        using var scenario = new GitScenario();
        await File.WriteAllTextAsync(Path.Combine(scenario.Owner, ".env"), "local fixture");
        await File.WriteAllTextAsync(Path.Combine(scenario.Owner, "notes.txt"), "safe fixture");
        var room = await scenario.MakeRoom();
        var tracked = await scenario.Git(scenario.Owner, "ls-files");
        Assert.Equal("notes.txt", tracked.Trim());
        Assert.False(File.Exists(Path.Combine(scenario.Checkout.Locate(room).Folder, ".env")));
    }

    [Fact]
    public async Task LinkedWorktreeCanUseItsOwnConfirmedCommit()
    {
        using var scenario = new GitScenario();
        await File.WriteAllTextAsync(Path.Combine(scenario.Owner, "notes.txt"), "initial");
        _ = await scenario.MakeRoom();
        var linked = Path.Combine(Path.GetDirectoryName(scenario.Owner)!, "linked");
        await scenario.Git(scenario.Owner, "worktree", "add", "-b", "linked-branch", linked);
        await File.WriteAllTextAsync(Path.Combine(linked, "notes.txt"), "linked version");
        await scenario.Git(linked, "add", "--", "notes.txt");
        await scenario.Git(linked, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-m", "linked");
        var room = await scenario.MakeRoom(linked);
        Assert.Equal("linked version", await File.ReadAllTextAsync(Path.Combine(scenario.Checkout.Locate(room).Folder, "notes.txt")));
        Assert.Equal("initial", await File.ReadAllTextAsync(Path.Combine(scenario.Owner, "notes.txt")));
        Assert.Contains("/.airoom-wip/", await File.ReadAllTextAsync(Path.Combine(scenario.Owner, ".git", "info", "exclude")));
    }

    [Fact]
    public async Task InitializationSeamRunsOnlyAfterTheFirstCheckpoint()
    {
        var workspace = new InitializingWorkspace();
        var room = Room();
        var setup = new CommandRoomSetup(workspace, @"C:\room-store");
        var entered = false;
        workspace.BeforeInitialize = () => Assert.True(entered);
        await setup.CreateAsync(new("Test", "Test", MemberID.Claude, [MemberID.Claude], 0),
            new(room.Folder, ""), (_, replace) => { if (!replace) entered = true; });
        Assert.True(workspace.Prepared);
    }

    [Fact]
    public async Task ReviewRejectsAnEditedFileWithoutLosingTheManualChange()
    {
        using var scenario = new GitScenario();
        await File.WriteAllTextAsync(Path.Combine(scenario.Owner, "notes.txt"), "first\nsecond\nthird");
        var room = await scenario.MakeRoom();
        var edit = new CommandRoomEdit("notes.txt", "replacement", "Replace notes");
        var review = await scenario.Files.ReviewAsync(room, edit, CancellationToken.None);
        Assert.Equal("largeRemoval", review!.Risk);
        var working = Path.Combine(scenario.Checkout.Locate(room).Folder, "notes.txt");
        await File.WriteAllTextAsync(working, "manual changes after review");
        var task = new CommandRoomTask(Guid.NewGuid(), MemberID.Codex, "update", ["notes.txt"], "done", "", [], [],
            DateTimeOffset.Now);
        await Assert.ThrowsAsync<IOException>(() => scenario.Files.CommitAsync(room, task, review, CancellationToken.None));
        Assert.Equal("manual changes after review", await File.ReadAllTextAsync(working));
    }

    [Fact]
    public async Task RemoteAndPrAreOptInAndAnExistingIdenticalRemoteCanRetry()
    {
        using var scenario = new GitScenario();
        await File.WriteAllTextAsync(Path.Combine(scenario.Owner, "notes.txt"), "initial");
        var room = await scenario.MakeRoom();
        await scenario.Git(scenario.Owner, "remote", "add", "origin", "https://github.com/example/review.git");
        var git = new FakeRemoteGit(scenario.Runner);
        var pull = new RecordingPullRequests();
        var delivery = new CommandRoomDelivery(scenario.Checkout, scenario.Files, git, pull);
        var localReview = await delivery.PreviewAsync(room, CancellationToken.None);
        await delivery.DeliverAsync(room, localReview, false, false, "", "", CancellationToken.None);
        Assert.Equal(0, git.RemoteOperations);
        Assert.Equal(0, pull.Calls);

        var remoteReview = await delivery.PreviewAsync(room, CancellationToken.None);
        git.RemoteHead = $"{room.Head}\trefs/heads/{room.Branch}\n";
        var result = await delivery.DeliverAsync(room, remoteReview, true, true, "Ready", "Review", CancellationToken.None);
        Assert.True(result.Pushed);
        Assert.Equal(1, git.RemoteOperations);
        Assert.Equal(1, pull.Calls);
        Assert.Equal("https://github.com/example/review/pull/1", result.PullRequestUrl);
    }

    [Fact]
    public async Task DeliveredWorkspaceCanBeRetainedWithoutDeletingFiles()
    {
        using var scenario = new GitScenario();
        await File.WriteAllTextAsync(Path.Combine(scenario.Owner, "notes.txt"), "initial");
        var room = await scenario.MakeRoom();
        var checkout = scenario.Checkout.Locate(room);
        var preview = await scenario.Delivery.PreviewAsync(room, CancellationToken.None);
        var result = await scenario.Delivery.DeliverAsync(room, preview, false, false, "", "", CancellationToken.None);
        var retained = CommandRoomRetention.Retain(checkout, result);
        Assert.True(retained.Retired);
        Assert.Equal("initial", await File.ReadAllTextAsync(Path.Combine(retained.RetainedFolder!, "workspace", "notes.txt")));
        Assert.True(Directory.Exists(Path.Combine(retained.RetainedFolder!, "git")));
        Assert.False(Directory.Exists(checkout.Folder));
        Assert.False(Directory.Exists(checkout.GitDirectory));
    }

    [Fact]
    public void UpgradeMakesLinkedProjectAndMeetingFromTheSameDraft()
    {
        using var scenario = new GitScenario();
        var room = Room();
        var pair = CommandRoomUpgrade.Prepare(room, scenario.Owner, [MemberID.Claude, MemberID.Codex]);
        Assert.Equal(pair.Project.Id, pair.Meeting.ProjectID);
        Assert.Equal(pair.Meeting.Id, pair.Project.RoomID);
        Assert.Equal(pair.Meeting.ReadFolder, pair.Project.Folder);
        Assert.Equal(FlowStep.Discussion, pair.Project.Step);
        Assert.Throws<IOException>(() => CommandRoomUpgrade.Prepare(room, scenario.Owner, [MemberID.Claude]));
        Assert.Throws<IOException>(() => CommandRoomUpgrade.Prepare(room with { Project = pair.Project.Id },
            scenario.Owner, [MemberID.Claude, MemberID.Codex]));
    }

    [Fact]
    public void QuotaWaitKeepsItsOriginalExecutorAndUnknownRecordsSurvive()
    {
        var now = new DateTimeOffset(2026, 12, 7, 6, 0, 0, TimeSpan.Zero);
        var wait = new CommandRoomQuotaWait(Guid.NewGuid(), MemberID.Codex, Executor.Claude, "work", now,
            now.AddHours(1), false, "wait");
        var old = CommandRoomProtocol.ToRecord(new[] { new { unrecognized = true } });
        var json = CommandRoomQuota.Update(old, Executor.Claude, wait);
        Assert.Equal(wait, CommandRoomQuota.Get(json, Executor.Claude));
        Assert.Null(CommandRoomQuota.Get(json, Executor.Codex));
        Assert.True(json[0].GetProperty("unrecognized").GetBoolean());
        Assert.Single(CommandRoomQuota.Update(json, Executor.Claude, null).EnumerateArray());
    }

    static CommandRoomSetupRecord Room(int limit = 8)
    {
        var now = DateTimeOffset.UtcNow;
        return new(Guid.NewGuid(), "Test", "Test", @"C:\fixture", "command-room/test", MemberID.Claude,
            [MemberID.Claude, MemberID.Codex], new(limit, 0), "paused", [], [], [], now, now, new string('a', 40));
    }

    sealed class FakeAgents(params CommandRoomAgentReply[] replies) : ICommandRoomAgents
    {
        public int Calls { get; private set; }
        public bool Available(MemberID member) => true;
        public Task<CommandRoomAgentReply> AskAsync(MemberID member, string workspace, string prompt, CancellationToken cancellation) =>
            Task.FromResult(replies[Calls++]);
    }

    sealed class FakeFiles : ICommandRoomFiles
    {
        public List<string> Committed { get; } = [];
        public Task<string> VerifyAsync(CommandRoomSetupRecord room, CancellationToken cancellation) => Task.FromResult("fixture");
        public Task<CommandRoomFileReview?> ReviewAsync(CommandRoomSetupRecord room, CommandRoomEdit edit, CancellationToken cancellation) =>
            Task.FromResult<CommandRoomFileReview?>(new(edit, "fixture", "old", edit.Content is null ? "deletesFile" : null));
        public Task<string> CommitAsync(CommandRoomSetupRecord room, CommandRoomTask task, CommandRoomFileReview review,
            CancellationToken cancellation)
        {
            Committed.Add(review.Edit.Path);
            return Task.FromResult(new string((char)('a' + Committed.Count), 40));
        }
    }

    sealed class InitializingWorkspace : ICommandRoomWorkspace, ICommandRoomInitializer
    {
        public Action? BeforeInitialize { get; set; }
        public bool Prepared { get; private set; }
        public Task<CommandRoomRepository> InspectAsync(string folder, CancellationToken cancellation = default) =>
            Task.FromResult(new CommandRoomRepository(folder, ""));
        public Task<CommandRoomRepository> InitializeAsync(string folder, CancellationToken cancellation)
        {
            BeforeInitialize?.Invoke();
            return Task.FromResult(new CommandRoomRepository(folder, new string('a', 40)));
        }
        public Task PrepareAsync(CommandRoomRepository repository, CommandRoomCheckout checkout, CancellationToken cancellation)
        {
            Assert.Equal(40, repository.Commit.Length);
            Prepared = true;
            return Task.CompletedTask;
        }
    }

    sealed class LiveAgent(Executor executor) : ICommandRoomAgents
    {
        public bool Available(MemberID member) => true;
        public async Task<CommandRoomAgentReply> AskAsync(MemberID member, string workspace, string prompt, CancellationToken cancellation)
        {
            var runner = new CliProcessRunner();
            runner.SetDefaults(member, executor, "", "");
            return new(await runner.RunAsync(agent: member, prompt: prompt, fallbackWorkspace: workspace,
                access: ExecutionAccess.CommandRoomRead, cancellationToken: cancellation));
        }
    }

    sealed class FakePullRequests : ICommandRoomPullRequests
    {
        public Task<string> OpenAsync(string repository, string branch, string title, string body, CancellationToken cancellation) =>
            throw new InvalidOperationException("This fixture has no remote.");
    }

    sealed class FakeRemoteGit(ICommandRoomGit local) : ICommandRoomGit
    {
        public string RemoteHead { get; set; } = "";
        public int RemoteOperations { get; private set; }
        public Task<CommandRoomGitResult> RunAsync(string folder, IReadOnlyList<string> arguments, CancellationToken cancellation)
        {
            if (arguments.Contains("ls-remote") || arguments.Contains("push"))
            {
                RemoteOperations++;
                Assert.Contains("https://github.com/example/review.git", arguments);
                return Task.FromResult(new CommandRoomGitResult(0, arguments.Contains("ls-remote") ? RemoteHead : "", ""));
            }
            return local.RunAsync(folder, arguments, cancellation);
        }
    }

    sealed class RecordingPullRequests : ICommandRoomPullRequests
    {
        public int Calls { get; private set; }
        public Task<string> OpenAsync(string repository, string branch, string title, string body, CancellationToken cancellation)
        {
            Calls++;
            return Task.FromResult("https://github.com/example/review/pull/1");
        }
    }

    sealed class GitScenario : IDisposable
    {
        readonly string root = Directory.CreateTempSubdirectory("airoom-runtime-").FullName;
        readonly CommandRoomGitProcess git = new();
        public ICommandRoomGit Runner => git;
        public string Owner => Directory.CreateDirectory(Path.Combine(root, "owner")).FullName;
        string Storage => Path.Combine(root, "room git");
        public CommandRoomLocalCheckout Checkout => new(Storage);
        public CommandRoomFiles Files => new(Checkout, git);
        public CommandRoomDelivery Delivery => new(Checkout, Files, git, new FakePullRequests());

        public async Task<CommandRoomSetupRecord> MakeRoom(string? source = null)
        {
            var workspace = new CommandRoomWorkspace(git);
            var repository = await workspace.InspectAsync(source ?? Owner);
            var setup = new CommandRoomSetup(workspace, Storage);
            CommandRoomSetupRecord? room = null;
            var result = await setup.CreateAsync(new("Test", "Test", MemberID.Claude, [MemberID.Claude, MemberID.Codex], 10),
                repository, (record, _) => room = record);
            Assert.Null(result.Error);
            return room!;
        }

        public async Task<string> Git(string folder, params string[] arguments)
        {
            var reply = await git.RunAsync(folder, arguments, CancellationToken.None);
            Assert.True(reply.ExitCode == 0, reply.Error);
            return reply.Output;
        }

        public void Dispose()
        {
            foreach (var file in Directory.EnumerateFiles(root, "*", SearchOption.AllDirectories))
                File.SetAttributes(file, File.GetAttributes(file) & ~FileAttributes.ReadOnly);
            Directory.Delete(root, recursive: true);
        }
    }
}
