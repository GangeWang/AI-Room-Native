using System.Text.Json.Nodes;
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


    [Fact]
    public async Task PersistentCommanderRunsTwoWorkersAndProtectsClaims()
    {
        using var scenario = new GitScenario();
        var room = await scenario.MakeRoom();
        var firstHasClaim = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var secondWrote = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var commanderTurns = 0;
        var execution = new ToolExecution(async (member, server, call, token) =>
        {
            if (server == "command")
            {
                if (++commanderTurns == 1)
                {
                    var a = await call("dispatch", new() { ["member"] = MemberID.Claude.RawValue, ["instruction"] = "first" }, token);
                    var b = await call("dispatch", new() { ["member"] = MemberID.Codex.RawValue, ["instruction"] = "second" }, token);
                    Assert.False(IsToolError(a));
                    Assert.False(IsToolError(b));
                    return new("派出兩個工作者。");
                }
                if (commanderTurns == 2)
                {
                    var ready = await call("wait", new() { ["timeout_seconds"] = 1 }, token);
                    Assert.False(IsToolError(ready));
                    Assert.False(IsToolError(await call("ask_owner", new() { ["question"] = "請確認。" }, token)));
                    return new("");
                }
                Assert.False(IsToolError(await call("report", new() { ["summary"] = "完成", ["done"] = true }, token)));
                return new("");
            }
            if (member == MemberID.Claude)
            {
                Assert.False(IsToolError(await call("claim_files", new() { ["paths"] = new JsonArray("shared.txt") }, token)));
                firstHasClaim.SetResult();
                await secondWrote.Task.WaitAsync(token);
                Assert.False(IsToolError(await call("write_worktree_file", new() { ["path"] = "shared.txt", ["content"] = "A" }, token)));
                Assert.False(IsToolError(await call("commit", new() { ["path"] = "shared.txt", ["message"] = "Add first file" }, token)));
            }
            else
            {
                await firstHasClaim.Task.WaitAsync(token);
                Assert.True(IsToolError(await call("claim_files", new() { ["paths"] = new JsonArray("shared.txt", "second.txt") }, token)));
                Assert.True(IsToolError(await call("write_worktree_file", new() { ["path"] = "second.txt", ["content"] = "wrong" }, token)));
                Assert.False(IsToolError(await call("claim_files", new() { ["paths"] = new JsonArray("SECOND.txt") }, token)));
                Assert.False(IsToolError(await call("write_worktree_file", new() { ["path"] = "second.txt", ["content"] = "B" }, token)));
                secondWrote.SetResult();
                Assert.False(IsToolError(await call("commit", new() { ["path"] = "second.txt", ["message"] = "Add second file" }, token)));
            }
            return new("完成工作");
        });
        using var runtime = new CommandRoomLiveRuntime(execution, scenario.Files, scenario.Files);
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        await runtime.RunAsync(room, "開始", next => room = next, timeout.Token);
        var work = scenario.Checkout.Locate(room).Folder;
        Assert.Equal("paused", room.Status);
        Assert.Equal("A", File.ReadAllText(Path.Combine(work, "shared.txt")));
        Assert.Equal("B", File.ReadAllText(Path.Combine(work, "second.txt")));
        Assert.False(File.Exists(Path.Combine(scenario.Owner, "shared.txt")));
        Assert.All(room.Tasks.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomTask>), task =>
        {
            Assert.Equal("done", task.Status);
            Assert.Single(task.Commits);
        });
        await runtime.RunAsync(room, "確認", next => room = next, timeout.Token);
        Assert.Equal("finished", room.Status);
        Assert.Equal(1, execution.CommanderStarts);
    }

    [Fact]
    public async Task InPlaceApprovalChecksTheExactWorkingBytes()
    {
        using var scenario = new GitScenario();
        File.WriteAllText(Path.Combine(scenario.Owner, "AGENTS.md"), "original");
        var room = await scenario.MakeRoom();
        var original = room.Head;
        var task = new CommandRoomTask(Guid.NewGuid(), MemberID.Codex, "test", ["AGENTS.md"], "done", "", [], [], DateTimeOffset.Now);
        var before = await scenario.Files.WriteInPlaceAsync(room, new("AGENTS.md", "reviewed", "Update"), null, default);
        Assert.NotNull(before);
        Assert.Equal("sensitivePath", before.Risk);
        var workspace = scenario.Checkout.Locate(room).Folder;
        var file = Path.Combine(workspace, "AGENTS.md");
        Assert.Equal("reviewed", File.ReadAllText(file));
        Assert.Equal("original", File.ReadAllText(Path.Combine(scenario.Owner, "AGENTS.md")));
        File.WriteAllText(file, "changed after review");
        await Assert.ThrowsAsync<IOException>(() => scenario.Files.CommitAsync(room, task, before, default));
        File.WriteAllText(file, "reviewed");
        var commit = await scenario.Files.CommitAsync(room, task, before, default);
        Assert.NotEqual(original, commit);
    }

    [Theory]
    [InlineData(Executor.Codex)]
    [InlineData(Executor.Claude)]
    public async Task CommandRoomLiveMcpWorkflow(Executor provider)
    {
        if (Environment.GetEnvironmentVariable("AIROOM_LIVE_COMMAND_ROOM") != "1"
            || Environment.GetEnvironmentVariable("AIROOM_COMMAND_TEST_BODY") is not { } companion
            || Environment.GetEnvironmentVariable("AIROOM_COMMAND_TEST_PROVIDER") != provider.ToString()) return;
        using var scenario = new GitScenario();
        var room = await scenario.MakeRoom();
        room = room with
        {
            Commander = MemberID.Codex,
            Goal = "合成測試。先用 list_members。用 dispatch 派 Codex 寫 result.txt，內容只能是 READY。"
                + "請工作者使用 claim_files、write_worktree_file 和 commit。用 wait 等它。完成後用 report(done=true)。",
        };
        var binary = CommandPlan.ResolveExecutable(provider, new NativeSettings());
        Assert.NotNull(binary);
        var execution = new ToolExecution((member, server, call, token) => throw new InvalidOperationException("Use the real MCP test session."),
            (member, folder, server, call) => new CommandRoomConversation(provider, binary, folder, companion, server, "", "", call));
        using var runtime = new CommandRoomLiveRuntime(execution, scenario.Files, scenario.Files);
        using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(3));
        await runtime.RunAsync(room, "使用工具完成房間目標。", next => room = next, timeout.Token);
        Assert.True(room.Tasks.Count > 0, string.Join(Environment.NewLine, room.Entries.Select(entry => $"{entry.Kind}: {entry.Body}")));
        var path = Path.Combine(scenario.Checkout.Locate(room).Folder, "result.txt");
        Assert.True(File.Exists(path), string.Join(Environment.NewLine, room.Entries.Select(entry => $"{entry.Kind}: {entry.Body}")));
        Assert.Equal("READY", File.ReadAllText(path).Trim());
        Assert.Contains(room.Tasks.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomTask>), task => task.Commits.Count > 0);
        Assert.False(File.Exists(Path.Combine(scenario.Owner, "result.txt")));
    }


    [Fact]
    public async Task WorkspaceWorkerCanOnlySubmitPreclaimedPaths()
    {
        using var scenario = new GitScenario();
        var room = await scenario.MakeRoom();
        var execution = new SnapshotWorkerExecution(null);
        using var runtime = new CommandRoomLiveRuntime(execution, scenario.Files, scenario.Files);
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        await runtime.RunAsync(room, "begin", next => room = next, timeout.Token);
        var task = CommandRoomProtocol.RuntimeRecord<CommandRoomTask>(Assert.Single(room.Tasks));
        var workspace = scenario.Checkout.Locate(room).Folder;
        Assert.True(task.Status == "done", task.Result);
        Assert.Single(task.Commits);
        Assert.Equal(["outside.txt"], task.UnclaimedChanges);
        Assert.Equal("READY", File.ReadAllText(Path.Combine(workspace, "result.txt")));
        Assert.False(File.Exists(Path.Combine(workspace, "outside.txt")));
    }

    [Fact]
    public async Task CommandRoomLiveAntigravityWorker()
    {
        if (Environment.GetEnvironmentVariable("AIROOM_COMMAND_TEST_PROVIDER") != "Antigravity") return;
        using var scenario = new GitScenario();
        var room = await scenario.MakeRoom();
        using var runtime = new CommandRoomLiveRuntime(new SnapshotWorkerExecution(new CliProcessRunner()), scenario.Files, scenario.Files);
        using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(2));
        await runtime.RunAsync(room, "start", next => room = next, timeout.Token);
        var result = CommandRoomProtocol.RuntimeRecord<CommandRoomTask>(Assert.Single(room.Tasks));
        Assert.True(result.Status == "done", result.Result);
        Assert.Single(result.Commits);
        Assert.Equal("READY", File.ReadAllText(Path.Combine(scenario.Checkout.Locate(room).Folder, "result.txt")).Trim());
    }

    sealed class SnapshotWorkerExecution(CliProcessRunner? realRunner) : ICommandRoomExecution, ICommandRoomWorkspaceWorker
    {
        public bool Available(MemberID member) => true;
        public Executor ExecutorFor(MemberID member) => member == MemberID.Codex ? Executor.Antigravity : Executor.Claude;
        public string NameFor(MemberID member) => member.RawValue;
        public bool HasTools(MemberID member) => member == MemberID.Claude;
        public bool UsesWorkspace(MemberID member) => !HasTools(member);
        public Task<CommandRoomAgentReply> AskAsync(MemberID member, string work, string prompt, CancellationToken cancellation) =>
            throw new InvalidOperationException("Use the workspace worker.");
        public Task<ICommandRoomConversation> OpenAsync(MemberID member, string work, string server,
            Func<string, JsonObject, CancellationToken, Task<JsonObject>> call, CancellationToken cancellation) =>
            Task.FromResult<ICommandRoomConversation>(new SnapshotCommander(call));

        public async Task<CommandRoomAgentReply> RunWorkspaceAsync(MemberID member, string work, string prompt, CancellationToken cancellation)
        {
            if (realRunner is null)
            {
                await File.WriteAllTextAsync(Path.Combine(work, "result.txt"), "READY", cancellation);
                await File.WriteAllTextAsync(Path.Combine(work, "outside.txt"), "not declared", cancellation);
                return new("wrote a fixture");
            }
            realRunner.SetDefaults(member, Executor.Antigravity, "", "");
            return new(await realRunner.RunAsync(agent: member, prompt: prompt, fallbackWorkspace: work,
                access: ExecutionAccess.CommandRoomWrite, cancellationToken: cancellation));
        }

        sealed class SnapshotCommander(Func<string, JsonObject, CancellationToken, Task<JsonObject>> call) : ICommandRoomConversation
        {
            int turns;
            public async Task<CommandRoomAgentReply> SendAsync(string prompt, CancellationToken cancellation)
            {
                if (++turns == 1)
                {
                    var response = await call("dispatch", new()
                    {
                        ["member"] = MemberID.Codex.RawValue,
                        ["instruction"] = "只建立 result.txt，檔案內容只放 READY。使用寫檔工具，不使用 shell。",
                        ["files"] = new JsonArray("result.txt"),
                    }, cancellation);
                    Assert.False(IsToolError(response));
                }
                else await call("report", new() { ["summary"] = "完成", ["done"] = true }, cancellation);
                return new("");
            }
            public void Dispose() { }
        }
    }

    [Fact]
    public void DeepSeekHarnessUsesOfficialHeadlessFlagsAndParsesWireEvents()
    {
        var arguments = CommandPlan.Arguments(Executor.DeepSeek, ExecutionAccess.CommandRoomWrite, deepSeekPatch: @"C:\temp\overlay.yml");
        Assert.Equal(["--profile", "headless", "--patch", @"C:\temp\overlay.yml", "--json", "--permission-mode",
            "workspace-write", "--approval-policy", "never", "-"], arguments);
        Assert.Contains("deepseek-flash", DeepSeekHarness.Patch("-invalid"));
        var output = new CliEventAccumulator(Executor.DeepSeek);
        output.Consume("""{"type":"session","sessionId":"safe-id"}""");
        Assert.Null(output.Consume("""{"type":"thinking","text":"private"}"""));
        Assert.Equal("Re", output.Consume("""{"type":"text","text":"Re"}"""));
        Assert.Equal("Ready", output.Consume("""{"type":"text","text":"ady"}"""));
        Assert.Equal("ready", output.Consume("""{"type":"final","text":"ready"}"""));
        output.Consume("""{"type":"status","phase":"turn_end","reason":{"kind":"failed","error":{"message":"provider unavailable"}}}""");
        Assert.Equal("provider unavailable", output.Failure);
        Assert.Equal("safe-id", output.SessionID);
    }



    [Fact]
    public async Task OwnerCanPostWhileCommanderWaitsAndCancelLeavesItsUncommittedFile()
    {
        using var scenario = new GitScenario();
        var room = await scenario.MakeRoom();
        var wrote = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var posted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var turns = 0;
        var execution = new ToolExecution(async (member, server, call, token) =>
        {
            if (server == "worktree")
            {
                Assert.False(IsToolError(await call("claim_files", new() { ["paths"] = new JsonArray("in-progress.txt") }, token)));
                Assert.False(IsToolError(await call("write_worktree_file", new() { ["path"] = "in-progress.txt", ["content"] = "draft" }, token)));
                wrote.SetResult();
                await Task.Delay(Timeout.InfiniteTimeSpan, token);
                return new("");
            }
            if (++turns == 1)
            {
                var reply = await call("dispatch", new() { ["member"] = MemberID.Codex.RawValue, ["instruction"] = "write then wait" }, token);
                Assert.False(IsToolError(reply));
                var result = reply["content"]![0]!["text"]!.GetValue<string>();
                var taskID = JsonNode.Parse(result)!["id"]!.GetValue<string>();
                await posted.Task.WaitAsync(token);
                Assert.False(IsToolError(await call("cancel", new() { ["task_id"] = taskID }, token)));
                Assert.False(IsToolError(await call("wait", new() { ["task_ids"] = new JsonArray(taskID) }, token)));
                return new("");
            }
            Assert.False(IsToolError(await call("ask_owner", new() { ["question"] = "留待你確認。" }, token)));
            return new("");
        });
        using var runtime = new CommandRoomLiveRuntime(execution, scenario.Files, scenario.Files);
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(25));
        var head = room.Head;
        var live = runtime.RunAsync(room, "開始", next => room = next, timeout.Token);
        await wrote.Task.WaitAsync(timeout.Token);
        await runtime.PostAsync("請保留草稿。");
        posted.SetResult();
        await live;
        var task = CommandRoomProtocol.RuntimeRecord<CommandRoomTask>(Assert.Single(room.Tasks));
        Assert.Equal("cancelled", task.Status);
        Assert.Empty(task.Commits);
        Assert.Equal(head, room.Head);
        Assert.Contains(room.Entries, entry => entry.Kind == "owner" && entry.Body == "請保留草稿。");
        Assert.Equal("draft", File.ReadAllText(Path.Combine(scenario.Checkout.Locate(room).Folder, "in-progress.txt")));
    }

    [Fact]
    public async Task CommandRoomLiveDeepSeekLauncherWithoutCredentials()
    {
        if (Environment.GetEnvironmentVariable("AIROOM_DSH_TEST_SHIM") is not { } shim
            || Environment.GetEnvironmentVariable("DSH_HOME") is not { } home) return;
        Assert.True(Path.IsPathFullyQualified(home));
        Assert.False(DeepSeekHarness.HasSavedCredentials());
        using var scenario = new GitScenario();
        var runner = new CliProcessRunner();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(45));
        var member = new MemberID("deepseek-fixture");
        runner.SetDefaults(member, Executor.DeepSeek, "", "");
        var failure = await Assert.ThrowsAsync<NativeCLIError>(() => runner.RunAsync(agent: member,
            prompt: "合成測試，只回覆 READY。", settings: new() { DeepseekPath = shim },
            fallbackWorkspace: scenario.Owner, access: ExecutionAccess.CommandRoomRead, cancellationToken: timeout.Token));
        Assert.Contains("DeepSeek", failure.Message);
        Assert.Matches("(?i)credential|API.?key|auth|provider", failure.Message);
    }

    [Fact]
    public void RoomSecretIsExpandedByClaudeAndOnlyOverStdinForCodex()
    {
        const string sentinel = "fixture-room-secret";
        var launch = new LiveBodyLaunch("airoom-body.exe", ["--command-room-tools", "command", "fixture-pipe"], "fixture-pipe")
        {
            Server = "command",
            EnvironmentOverrides = new() { [CommandRoomMcp.SecretName] = sentinel },
        };
        var claude = string.Join("\n", LiveAgentPlan.ClaudeArguments(launch, "", ""));
        Assert.Contains("\u0024{" + CommandRoomMcp.SecretName + "}", claude);
        Assert.DoesNotContain(sentinel, claude);
        var codex = LiveAgentPlan.CodexThreadConfig(launch, ["unrelated"]);
        Assert.Equal(sentinel, codex["mcp_servers.command.env"]![CommandRoomMcp.SecretName]!.GetValue<string>());
        Assert.Equal("approve", codex["mcp_servers.command.default_tools_approval_mode"]!.GetValue<string>());
        Assert.False(codex["mcp_servers.unrelated.enabled"]!.GetValue<bool>());
    }


    static bool IsToolError(JsonObject result) => result["isError"]?.GetValue<bool>() != false;

    sealed class ToolExecution(
        Func<MemberID, string, Func<string, JsonObject, CancellationToken, Task<JsonObject>>, CancellationToken, Task<CommandRoomAgentReply>> send,
        Func<MemberID, string, string, Func<string, JsonObject, CancellationToken, Task<JsonObject>>, ICommandRoomConversation>? open = null)
        : ICommandRoomExecution
    {
        public int CommanderStarts { get; private set; }
        public bool Available(MemberID member) => true;
        public bool HasTools(MemberID member) => true;
        public string NameFor(MemberID member) => member.RawValue;
        public Executor ExecutorFor(MemberID member) => member.BuiltInExecutor ?? Executor.Codex;

        public Task<ICommandRoomConversation> OpenAsync(MemberID member, string folder, string server,
            Func<string, JsonObject, CancellationToken, Task<JsonObject>> tools, CancellationToken cancellation)
        {
            if (server == "command") CommanderStarts++;
            return Task.FromResult(open?.Invoke(member, folder, server, tools)
                ?? new FakeConversation(token => send(member, server, tools, token)));
        }

        public Task<CommandRoomAgentReply> AskAsync(MemberID member, string workspace, string prompt,
            CancellationToken cancellation) => throw new InvalidOperationException("This fixture uses MCP.");

        sealed class FakeConversation(Func<CancellationToken, Task<CommandRoomAgentReply>> send) : ICommandRoomConversation
        {
            public Task<CommandRoomAgentReply> SendAsync(string prompt, CancellationToken cancellation) => send(cancellation);
            public void Dispose() { }
        }
    }


    [Theory]
    [InlineData(null)]
    [InlineData("rev-list")]
    [InlineData("update-ref")]
    public async Task InterruptedApprovalRecoversOneExactCommit(string? gitFailure)
    {
        using var scenario = new GitScenario();
        File.WriteAllText(Path.Combine(scenario.Owner, "AGENTS.md"), "original");
        var room = await scenario.MakeRoom();
        var originalHead = room.Head;
        var draft = await PrepareApprovalAsync(scenario, room);
        room = draft.Room;
        var failureGit = gitFailure is null ? scenario.Runner : new CommitFaultGit(scenario.Runner, gitFailure);
        var files = new CommandRoomFiles(scenario.Checkout, failureGit);
        using var stop = new CancellationTokenSource(TimeSpan.FromSeconds(35));
        await Assert.ThrowsAnyAsync<Exception>(() => new CommandRoomRuntime(new LiveAgent(Executor.Codex), files)
            .DecideAsync(room, draft.Approval.Id, true, null, _ => throw new IOException("checkpoint unavailable"), stop.Token));
        var work = scenario.Checkout.Locate(room).Folder;
        var working = Path.Combine(work, "AGENTS.md");
        Assert.Equal("original", File.ReadAllText(Path.Combine(scenario.Owner, "AGENTS.md")));
        if (gitFailure == "rev-list") Assert.Equal("original", File.ReadAllText(working));
        var beforeRecovery = (await scenario.Git(work, "rev-parse", "HEAD")).Trim();
        Assert.Equal(gitFailure is not null, beforeRecovery == originalHead);

        // Reopening the app uses a new Files service and the last durable room record.
        files = new CommandRoomFiles(scenario.Checkout, scenario.Runner);
        var runtime = new CommandRoomRuntime(new LiveAgent(Executor.Codex), files);
        await runtime.DecideAsync(room, draft.Approval.Id, true, null, next => room = next, stop.Token);
        Assert.Equal("approved", CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>(Assert.Single(room.Approvals)).Decision);
        var task = CommandRoomProtocol.RuntimeRecord<CommandRoomTask>(Assert.Single(room.Tasks));
        Assert.Equal(room.Head, Assert.Single(task.Commits));
        Assert.Equal("approved content", File.ReadAllText(working));
        Assert.Empty(await scenario.Git(work, "status", "--porcelain"));
        var range = await scenario.Git(work, "rev-list", "--count", $"{originalHead}..HEAD");
        Assert.Equal("1", range.Trim());
        await runtime.DecideAsync(room, draft.Approval.Id, true, null, _ => throw new Exception("duplicate checkpoint"), stop.Token);
        Assert.Equal("original", File.ReadAllText(Path.Combine(scenario.Owner, "AGENTS.md")));
    }

    [Fact]
    public async Task CommitRecoveryPreservesNewerUncommittedEditAndIndex()
    {
        using var scenario = new GitScenario();
        File.WriteAllText(Path.Combine(scenario.Owner, "AGENTS.md"), "original");
        var draft = await PrepareApprovalAsync(scenario, await scenario.MakeRoom());
        var room = draft.Room;
        var stuck = new CommandRoomFiles(scenario.Checkout, new CommitFaultGit(scenario.Runner, "rev-list"));
        using var stop = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        await Assert.ThrowsAsync<IOException>(() => new CommandRoomRuntime(new LiveAgent(Executor.Codex), stuck)
            .DecideAsync(room, draft.Approval.Id, true, null, _ => { }, stop.Token));
        var work = scenario.Checkout.Locate(room).Folder;
        var path = Path.Combine(work, "AGENTS.md");
        File.WriteAllText(path, "manual draft");
        var files = new CommandRoomFiles(scenario.Checkout, scenario.Runner);
        await Assert.ThrowsAsync<IOException>(() => files.RecoverCommitAsync(room, _ => { }, stop.Token));
        Assert.Equal("manual draft", File.ReadAllText(path));
        Assert.Equal(room.Head, (await scenario.Git(work, "rev-parse", "HEAD")).Trim());

        File.WriteAllText(path, "original");
        File.WriteAllText(Path.Combine(work, "outside.txt"), "manual stage");
        await scenario.Git(work, "add", "--", "outside.txt");
        await Assert.ThrowsAsync<IOException>(() => files.RecoverCommitAsync(room, _ => { }, stop.Token));
        Assert.Equal("outside.txt", (await scenario.Git(work, "diff", "--cached", "--name-only")).Trim());
        Assert.Equal("original", File.ReadAllText(path));
    }

    static async Task<(CommandRoomSetupRecord Room, CommandRoomApproval Approval)> PrepareApprovalAsync(
        GitScenario scenario, CommandRoomSetupRecord room)
    {
        var review = await scenario.Files.ReviewAsync(room, new("AGENTS.md", "approved content", "Update fixture"), default);
        Assert.NotNull(review);
        var task = new CommandRoomTask(Guid.NewGuid(), MemberID.Codex, "review", ["AGENTS.md"], "done", "", [], [], DateTimeOffset.Now);
        var card = new CommandRoomApproval(Guid.NewGuid(),
            CommandRoomProtocol.ToRecord(new { commit = new { path = "AGENTS.md" } }), "sensitivePath", task.Id,
            DateTimeOffset.Now, WindowsReview: review);
        return (room with { Approvals = [CommandRoomProtocol.ToRecord(card)], Tasks = [CommandRoomProtocol.ToRecord(task)] }, card);
    }

    sealed class CommitFaultGit(ICommandRoomGit inner, string command) : ICommandRoomGit
    {
        public Task<CommandRoomGitResult> RunAsync(string folder, IReadOnlyList<string> arguments, CancellationToken cancellation) =>
            arguments.Contains(command) ? throw new IOException("Git interrupted") : inner.RunAsync(folder, arguments, cancellation);

        public Task<CommandRoomGitResult> RunWithIndexAsync(string folder, IReadOnlyList<string> arguments, string indexFile,
            CancellationToken cancellation) => inner.RunWithIndexAsync(folder, arguments, indexFile, cancellation);
    }

    [Fact]
    public async Task NewConfigurationReopensTheCommanderButUnchangedConfigurationReusesIt()
    {
        using var scenario = new GitScenario();
        var room = await scenario.MakeRoom();
        var execution = new RetryExecution();
        using var runtime = new CommandRoomLiveRuntime(execution, scenario.Files, scenario.Files);
        using var stop = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        await runtime.RunAsync(room, "first", next => room = next, stop.Token);
        await runtime.RunAsync(room, "same configuration", next => room = next, stop.Token);
        execution.Executor = Executor.Claude;
        await runtime.RunAsync(room, "new executor", next => room = next, stop.Token);
        execution.Model = "different-model";
        await runtime.RunAsync(room, "new model", next => room = next, stop.Token);
        Assert.Equal([Executor.Codex, Executor.Codex, Executor.Claude, Executor.Claude], execution.DeliveredTo);
        Assert.Equal(3, execution.CommandersOpened);
        Assert.Equal(2, execution.CommandersDisposed);
    }

    [Fact]
    public async Task DispatchRetryReusesTheSavedTaskIncludingAcrossSessions()
    {
        using var scenario = new GitScenario();
        var room = await scenario.MakeRoom();
        using var stop = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        var execution = new RetryExecution();
        execution.Dispatch = true;
        using (var first = new CommandRoomLiveRuntime(execution, scenario.Files, scenario.Files))
            await first.RunAsync(room, "start", next => room = next, stop.Token);
        Assert.Equal(2, room.Tasks.Count);
        Assert.Equal(2, execution.WorkersOpened);
        var original = room.Tasks.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomTask>)
            .Single(item => item.DispatchRequestId == "stable-key").Id;
        Assert.Equal(original, execution.KeyedReplies[0]);
        Assert.Equal(original, execution.KeyedReplies[1]);
        Assert.Equal(execution.UnkeyedReplies[0], execution.UnkeyedReplies[1]);

        using var resumed = new CommandRoomLiveRuntime(execution, scenario.Files, scenario.Files);
        execution.ReplayOnly = true;
        await resumed.RunAsync(room, "retry after reopening", next => room = next, stop.Token);
        Assert.Equal(3, room.Tasks.Count);
        Assert.Equal(3, execution.WorkersOpened);
        Assert.Equal(original, execution.KeyedReplies[2]);
        Assert.NotEqual(original, execution.KeyedReplies[3]);
        Assert.Equal(3, room.Entries.Count(entry => entry.Kind == "dispatch"));
    }

    sealed class RetryExecution : ICommandRoomExecution
    {
        public bool Dispatch { get; set; }
        public bool ReplayOnly { get; set; }
        bool dispatched;
        bool replayed;
        public Executor Executor { get; set; } = Executor.Codex;
        public string Model { get; set; } = "initial";
        public int CommandersOpened { get; private set; }
        public int CommandersDisposed { get; private set; }
        int workersOpened;
        public int WorkersOpened => workersOpened;
        public List<Executor> DeliveredTo { get; } = [];
        public List<Guid> KeyedReplies { get; } = [];
        public List<Guid> UnkeyedReplies { get; } = [];

        public bool Available(MemberID member) => true;
        public bool HasTools(MemberID member) => true;
        public string NameFor(MemberID member) => member.RawValue;
        public Executor ExecutorFor(MemberID member) => Executor;
        public CommandRoomConversationBinding BindingFor(MemberID member) => new(member, Executor, Model: Model);

        public Task<CommandRoomAgentReply> AskAsync(MemberID member, string workspace, string prompt, CancellationToken cancellation) =>
            throw new InvalidOperationException("This fixture uses MCP.");

        public Task<ICommandRoomConversation> OpenAsync(MemberID member, string folder, string server,
            Func<string, JsonObject, CancellationToken, Task<JsonObject>> call, CancellationToken cancellation)
        {
            if (server != "command")
            {
                Interlocked.Increment(ref workersOpened);
                return Task.FromResult<ICommandRoomConversation>(new TestConversation(_ => Task.FromResult(new CommandRoomAgentReply("Done")), () => { }));
            }
            CommandersOpened++;
            var captured = Executor;
            return Task.FromResult<ICommandRoomConversation>(new TestConversation(async token =>
            {
                DeliveredTo.Add(captured);
                if (Dispatch && !dispatched)
                {
                    dispatched = true;
                    KeyedReplies.Add(await Send("keyed", "stable-key"));
                    KeyedReplies.Add(await Send("keyed", "stable-key"));
                    UnkeyedReplies.Add(await Send("unkeyed", null));
                    UnkeyedReplies.Add(await Send("unkeyed", null));
                }
                else if (ReplayOnly && !replayed)
                {
                    replayed = true;
                    KeyedReplies.Add(await Send("keyed", "stable-key"));
                    var rejected = await call("dispatch", new()
                    {
                        ["member"] = MemberID.Claude.RawValue, ["instruction"] = "different work", ["request_id"] = "stable-key",
                    }, token);
                    Assert.True(IsToolError(rejected));
                    KeyedReplies.Add(await Send("keyed", "intentional-new-task"));
                }
                return new("");

                async Task<Guid> Send(string instruction, string? key)
                {
                    var args = new JsonObject { ["member"] = MemberID.Claude.RawValue, ["instruction"] = instruction };
                    if (key is not null) args["request_id"] = key;
                    var output = await call("dispatch", args, token);
                    Assert.False(IsToolError(output));
                    return Guid.Parse(JsonNode.Parse(output["content"]![0]!["text"]!.GetValue<string>())!["id"]!.GetValue<string>());
                }
            }, () => CommandersDisposed++));
        }

        sealed class TestConversation(Func<CancellationToken, Task<CommandRoomAgentReply>> send, Action dispose) : ICommandRoomConversation
        {
            public Task<CommandRoomAgentReply> SendAsync(string prompt, CancellationToken cancellation) => send(cancellation);
            public void Dispose() => dispose();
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
