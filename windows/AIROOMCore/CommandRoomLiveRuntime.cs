using System.Text.Json;
using System.Text.Json.Nodes;

namespace AIROOMCore;

/// <summary>Persistent commander and concurrent workers for one room. Only state changes and single-file commits share the gate.</summary>
public sealed class CommandRoomLiveRuntime(ICommandRoomExecution execution, ICommandRoomFiles files, ICommandRoomWorktree worktree,
    TimeProvider? clock = null) : IDisposable
{
    sealed class Job(CommandRoomTask task, CancellationTokenSource stop)
    {
        public CommandRoomTask Task { get; } = task;
        public CancellationTokenSource Stop { get; } = stop;
        public Task Work { get; set; } = System.Threading.Tasks.Task.CompletedTask;
    }

    readonly TimeProvider time = clock ?? TimeProvider.System;
    readonly SemaphoreSlim gate = new(1);
    readonly CommandRoomFileClaims claims = new();
    readonly Dictionary<Guid, Job> jobs = [];
    readonly List<string> inbox = [];
    readonly HashSet<Executor> quotaBlocked = [];
    readonly HashSet<Guid> dispatchedThisTurn = [];
    TaskCompletionSource changed = new(TaskCreationOptions.RunContinuationsAsynchronously);
    ICommandRoomConversation? commander;
    CommandRoomConversationBinding? commanderBinding;
    CommandRoomSetupRecord? record;
    Action<CommandRoomSetupRecord>? checkpoint;
    string folder = "";
    CancellationToken runToken;
    bool running;
    bool awaitingOwner;
    bool stopping;
    volatile bool closed;
    Exception? workerFailure;
    DateTimeOffset Now => time.GetUtcNow();
    CommandRoomSetupRecord Room => record ?? throw new InvalidOperationException("尚未開啟指揮室。");

    public async Task RunAsync(CommandRoomSetupRecord room, string ownerMessage, Action<CommandRoomSetupRecord> save,
        CancellationToken token)
    {
        var message = ValidateOwner(ownerMessage);
        await gate.WaitAsync(token).ConfigureAwait(false);
        try
        {
            if (closed || running || room.Status is "stopped" or "finished" || room.Project is not null || room.Delivery is not null)
                throw new IOException("這間指揮室無法繼續。");
            room = await files.RecoverCommitAsync(room, save, token).ConfigureAwait(false);
            var verified = await files.VerifyAsync(room, token).ConfigureAwait(false);
            var binding = execution.BindingFor(room.Commander);
            if (commanderBinding != binding || !string.Equals(folder, verified, StringComparison.OrdinalIgnoreCase))
                ResetCommander();
            commanderBinding = binding;
            record = CommandRoomRuntime.Recover(room, Now);
            if (HasApproval()) throw new IOException("請先處理等待核准的項目。");
            folder = verified;
            checkpoint = save;
            awaitingOwner = false;
            stopping = false;
            runToken = token;
            workerFailure = null;
            if (commander is null) inbox.Clear();
            quotaBlocked.Clear();
            Save(Room with
            {
                Status = "running",
                UpdatedAt = Now,
                Entries = message.Length == 0 ? Room.Entries : [.. Room.Entries, new(Guid.NewGuid(), "owner", message, Now)],
            });
            if (commander is null) inbox.Add(Brief());
            else
            {
                inbox.Add(message.Length > 0 ? "擁有者：" + message : "擁有者請你繼續。請核對目前任務並處理下一步。");
                inbox.Add("最近核准結果：" + CoreJson.Serialize(Room.Approvals.TakeLast(8)
                    .Select(CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>)
                    .Select(card => new { card.Id, card.TaskID, card.Reason, card.Decision })));
            }
            running = true;
        }
        finally { gate.Release(); }

        try
        {
            await gate.WaitAsync(token).ConfigureAwait(false);
            try { Schedule(); }
            finally { gate.Release(); }
            for (var turn = 0; turn < 8; turn++)
            {
                var prompt = await NextPromptAsync(token).ConfigureAwait(false);
                if (prompt is null) break;
                await CommanderTurnAsync(prompt, token).ConfigureAwait(false);
            }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception failure) when (failure is IOException or NativeCLIError or InvalidOperationException
            or JsonException or ArgumentException or UnauthorizedAccessException or WorkspaceError)
        {
            await gate.WaitAsync(CancellationToken.None).ConfigureAwait(false);
            try { AddEntry("system", CommandRoomProtocol.Text(failure.Message, 1200)); }
            finally { gate.Release(); }
        }
        finally
        {
            await FinishAsync(token.IsCancellationRequested).ConfigureAwait(false);
        }
    }

    public async Task PostAsync(string ownerMessage)
    {
        var message = ValidateOwner(ownerMessage);
        await gate.WaitAsync().ConfigureAwait(false);
        try
        {
            if (!running || stopping || Room.Status != "running" || message.Length == 0)
                throw new IOException("目前無法將消息加入這一輪。");
            AddEntry("owner", message);
            inbox.Add("擁有者：" + message);
            awaitingOwner = false;
            Pulse();
        }
        finally { gate.Release(); }
    }

    async Task<string?> NextPromptAsync(CancellationToken token)
    {
        while (true)
        {
            Task signal;
            await gate.WaitAsync(token).ConfigureAwait(false);
            try
            {
                if (workerFailure is { } failure) throw new IOException("無法確認工作者狀態，已停止派工。", failure);
                if (Room.Status != "running" || awaitingOwner || HasApproval()) return null;
                if (inbox.Count > 0)
                {
                    var next = string.Join("\n\n", inbox);
                    inbox.Clear();
                    return next;
                }
                if (jobs.Count == 0) return null;
                signal = changed.Task;
            }
            finally { gate.Release(); }
            await signal.WaitAsync(token).ConfigureAwait(false);
        }
    }

    async Task CommanderTurnAsync(string prompt, CancellationToken token)
    {
        await gate.WaitAsync(token).ConfigureAwait(false);
        try
        {
            dispatchedThisTurn.Clear();
            if (!CommandRoomDraft.CanCommand(execution.ExecutorFor(Room.Commander)) || !execution.Available(Room.Commander))
            {
                AddEntry("system", "指揮官目前無法接工作。");
                awaitingOwner = true;
                return;
            }
            if (!CanSpend()) { PauseForBudget(); return; }
            Spend(1);
        }
        finally { gate.Release(); }
        CommandRoomAgentReply reply;
        try
        {
            commander ??= await execution.OpenAsync(Room.Commander, folder, "command", CommanderToolAsync, token).ConfigureAwait(false);
            reply = await commander.SendAsync(prompt, token).ConfigureAwait(false);
        }
        catch (Exception failure) when (failure is IOException or NativeCLIError or InvalidOperationException or UnauthorizedAccessException
            or ArgumentException or OperationCanceledException or System.ComponentModel.Win32Exception)
        {
            reply = new("", failure.Message, Sent: false);
        }
        await gate.WaitAsync(CancellationToken.None).ConfigureAwait(false);
        try
        {
            if (!reply.Sent || reply.QuotaExhausted) Spend(-1);
            if (reply.Error is null)
            {
                if (reply.Text.Length > 0) AddEntry("commander", CommandRoomProtocol.Text(reply.Text, 8000), Room.Commander);
                return;
            }
            ResetCommander();
            awaitingOwner = true;
            AddEntry("system", CommandRoomProtocol.Text(reply.Error, 1200));
        }
        finally { gate.Release(); }
    }

    Task<JsonObject> CommanderToolAsync(string name, JsonObject args, CancellationToken token) => name == "wait"
        ? ReplyAsync(() => WaitForTasksAsync(args, token))
        : ReplyAsync(async () =>
        {
            await gate.WaitAsync(token).ConfigureAwait(false);
            try
            {
                RequireActive();
                return name switch
                {
                    "list_members" => MCPWire.ToolResult(CoreJson.Serialize(Room.Members.Select(member => new
                    {
                        member = member.RawValue, name = execution.NameFor(member), executor = execution.ExecutorFor(member).ToString(),
                        available = execution.Available(member), tools = execution.HasTools(member),
                        running = jobs.Values.Count(job => job.Task.Member == member),
                    }))),
                    "dispatch" => Dispatch(args),
                    "task_status" => MarkSeen(Find(args)),
                    "cancel" => CancelTask(Find(args)),
                    "ask_owner" => AskOwner(CommandRoomMcpArguments.Required(args, "question", 4000)),
                    "report" => Report(CommandRoomMcpArguments.Required(args, "summary", 4000),
                        args["done"]?.GetValue<bool>() == true),
                    "list_worktree_directory" => CommandRoomWorktreeTools.List(folder, args),
                    "read_worktree_file" => CommandRoomWorktreeTools.Read(folder, args),
                    _ => MCPWire.ToolResult("這個工具只提供給工作者。", true),
                };
            }
            finally { gate.Release(); }
        });

    JsonObject Dispatch(JsonObject args)
    {
        var rawMember = CommandRoomMcpArguments.Required(args, "member", 64).Trim();
        var member = Room.Members.FirstOrDefault(id => string.Equals(rawMember, id.RawValue, StringComparison.OrdinalIgnoreCase)
            || string.Equals(rawMember, execution.NameFor(id), StringComparison.OrdinalIgnoreCase));
        if (string.IsNullOrEmpty(member.RawValue))
            return MCPWire.ToolResult("這位成員目前無法接工作。", true);
        var instruction = CommandRoomMcpArguments.Required(args, "instruction", 8000).Trim();
        PrivacyGuard.ValidatePrompt(instruction);
        var paths = CommandRoomMcpArguments.List(args, "files").Select(CommandRoomPath.Normalize)
            .Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        var requestId = CommandRoomMcpArguments.Text(args, "request_id", 80).Trim();
        if (requestId.Length > 0 && !requestId.All(character => char.IsAsciiLetterOrDigit(character) || character is '-' or '_' or '.'))
            throw new IOException("request_id 只能包含英數字、點、連字號或底線。");
        var tasks = Tasks();
        if (CommandRoomDispatchReplay.Find(tasks, dispatchedThisTurn, member, instruction, paths,
            requestId.Length == 0 ? null : requestId) is { } previous)
            return TaskDetail(previous);

        if (Room.Status != "running" || HasApproval() || awaitingOwner)
            return MCPWire.ToolResult("指揮室正在等待擁有者。", true);
        if (!execution.Available(member)) return MCPWire.ToolResult("這位成員目前無法接工作。", true);
        if (!execution.HasTools(member) && paths.Length == 0)
            return MCPWire.ToolResult("此執行器需要在派工時列出檔案路徑。", true);
        if (!CanSpend())
        {
            PauseForBudget();
            return MCPWire.ToolResult("預算已用完。", true);
        }
        if (tasks.Count(task => !Finished(task)) >= 50)
            return MCPWire.ToolResult("房間最多同時排隊 50 個任務。", true);
        var task = new CommandRoomTask(Guid.NewGuid(), member, instruction, paths, "queued", "", [], [], Now,
            DispatchRequestId: requestId.Length == 0 ? null : requestId);
        Save(Room with
        {
            Tasks = [.. Room.Tasks, CommandRoomProtocol.ToRecord(task)],
            Entries = [.. Room.Entries, new(Guid.NewGuid(), "dispatch", instruction, Now) { Author = member, TaskID = task.Id }],
            UpdatedAt = Now,
        });
        dispatchedThisTurn.Add(task.Id);
        Schedule();
        return TaskDetail(Tasks().Single(item => item.Id == task.Id));
    }

    void Schedule()
    {
        if (stopping || awaitingOwner || workerFailure is not null || Room.Status != "running" || HasApproval() || runToken.IsCancellationRequested) return;
        foreach (var task in Tasks().Where(item => item.Status is "queued" or "waitingQuota").ToArray())
        {
            if (jobs.Values.Any(job => job.Task.Member == task.Member)) continue;
            if (quotaBlocked.Contains(execution.ExecutorFor(task.Member)) || !execution.Available(task.Member))
            {
                if (task.Status != "waitingQuota") UpdateTask(task with { Status = "waitingQuota" });
                continue;
            }
            if (!CanSpend()) { PauseForBudget(); return; }
            try { claims.Claim(task.Id, task.DeclaredFiles, PendingPaths()); }
            catch (IOException) { continue; }
            try { UpdateTask(task with { Status = "running" }, used: Room.Budget.Used + 1); }
            catch { claims.Release(task.Id); throw; }
            var stop = CancellationTokenSource.CreateLinkedTokenSource(runToken);
            var job = new Job(task, stop);
            jobs.Add(task.Id, job);
            job.Work = Task.Run(() => RunWorkerAsync(job));
        }
    }

    async Task RunWorkerAsync(Job job)
    {
        var task = job.Task;
        var token = job.Stop.Token;
        CommandRoomAgentReply reply;
        CommandRoomWorkerReply? proposal = null;
        try
        {
            if (execution.HasTools(task.Member))
            {
                using var worker = await execution.OpenAsync(task.Member, folder, "worktree",
                    (tool, data, callToken) => WorkerToolAsync(job, tool, data, callToken), token).ConfigureAwait(false);
                reply = await worker.SendAsync($"你在指揮室工作。任務：{task.Instruction}\n"
                    + "使用工作區工具讀檔。改檔前先 claim_files，以 write_worktree_file 就地改檔，每個檔案改完後 commit。"
                    + "如果需要擁有者核准，請留下回報並結束。\n已宣告：" + string.Join("、", task.DeclaredFiles), token)
                    .ConfigureAwait(false);
            }
            else if (execution is ICommandRoomWorkspaceWorker available && available.UsesWorkspace(task.Member))
            {
                (reply, proposal) = await CommandRoomWorkerSnapshot.RunAsync(available, task, folder, token).ConfigureAwait(false);
            }
            else
            {
                await gate.WaitAsync(token).ConfigureAwait(false);
                string prompt;
                try { prompt = CommandRoomProtocol.WorkerPrompt(Room, task); }
                finally { gate.Release(); }
                reply = await execution.AskAsync(task.Member, folder, prompt, token).ConfigureAwait(false);
                if (reply.Error is null) proposal = CommandRoomProtocol.Worker(reply.Text);
            }
        }
        catch (Exception failure)
        {
            reply = new("", CommandRoomProtocol.Text(failure.Message, 1200), Sent: false);
        }
        await gate.WaitAsync(CancellationToken.None).ConfigureAwait(false);
        try
        {
            var current = Tasks().Single(item => item.Id == task.Id);
            if (!reply.Sent || reply.QuotaExhausted) Spend(-1);
            if (reply.QuotaExhausted) quotaBlocked.Add(execution.ExecutorFor(task.Member));
            var unclaimed = Array.Empty<string>();
            if (proposal is not null && !token.IsCancellationRequested)
            {
                var held = new HashSet<string>(claims.Held(task.Id), StringComparer.OrdinalIgnoreCase);
                unclaimed = proposal.Changes.Where(edit => !held.Contains(edit.Path)).Select(edit => edit.Path).ToArray();
                foreach (var edit in proposal.Changes.Where(edit => held.Contains(edit.Path)))
                {
                    try
                    {
                        if (await files.ReviewAsync(Room, edit, token).ConfigureAwait(false) is { } review)
                            await ReviewOrCommitAsync(current.Id, review, token).ConfigureAwait(false);
                    }
                    catch (Exception failure) when (failure is IOException or WorkspaceError or OperationCanceledException)
                    { reply = reply with { Error = failure.Message }; break; }
                }
                current = Tasks().Single(item => item.Id == task.Id);
            }
            var leftover = claims.Dirty(task.Id);
            var summary = CommandRoomProtocol.Text(reply.Error ?? proposal?.Summary ?? reply.Text, 7500);
            if (leftover.Length > 0) summary += "\n留在工作區的未提交檔案：" + string.Join("、", leftover);
            var status = token.IsCancellationRequested ? runToken.IsCancellationRequested ? "interrupted" : "cancelled"
                : reply.QuotaExhausted ? "waitingQuota" : reply.Error is null ? "done" : "failed";
            UpdateTask(current with { Status = status, Result = summary, UnclaimedChanges = unclaimed,
                FinishedAt = status == "waitingQuota" ? null : Now });
            AddEntry("taskResult", summary, task.Member, task.Id);
            inbox.Add("任務 " + task.Id + " " + status + "\n" + summary);
        }
        catch (Exception failure) when (failure is IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            workerFailure = failure;
        }
        finally
        {
            jobs.Remove(task.Id);
            claims.Release(task.Id);
            job.Stop.Dispose();
            try { Schedule(); }
            catch (Exception failure) when (failure is IOException or UnauthorizedAccessException or InvalidOperationException)
            { workerFailure = failure; }
            finally { Pulse(); gate.Release(); }
        }
    }

    Task<JsonObject> WorkerToolAsync(Job job, string name, JsonObject args, CancellationToken connection) => ReplyAsync(async () =>
    {
        using var lifetime = CancellationTokenSource.CreateLinkedTokenSource(connection, job.Stop.Token);
        var token = lifetime.Token;
        await gate.WaitAsync(token).ConfigureAwait(false);
        try
        {
            RequireActive();
            if (!jobs.ContainsKey(job.Task.Id)) return MCPWire.ToolResult("這個任務已經結束。", true);
            var task = job.Task.Id;
            switch (name)
            {
                case "claim_files":
                    var paths = CommandRoomMcpArguments.List(args, "paths");
                    if (paths.Length == 0) return MCPWire.ToolResult("請列出要申請的檔案。", true);
                    return MCPWire.ToolResult(CoreJson.Serialize(claims.Claim(task, paths, PendingPaths())));
                case "write_worktree_file":
                    var path = PathArgument(args);
                    var previous = claims.Edit(task, path);
                    if (!args.ContainsKey("content")) return MCPWire.ToolResult("缺少 content。", true);
                    var content = args["content"] is null ? null : CommandRoomMcpArguments.Text(args, "content", 262_144);
                    var edit = new CommandRoomEdit(path, content, "");
                    if (await worktree.WriteInPlaceAsync(Room, edit, previous, token).ConfigureAwait(false) is { } review)
                        claims.Set(path, review);
                    return MCPWire.ToolResult("已驗證工作區內容。改完後請提交此檔。");
                case "commit":
                    var target = PathArgument(args);
                    var existing = claims.Edit(task, target);
                    if (existing is null || existing.BeforeHash == existing.AppliedHash)
                    {
                        claims.Release(target);
                        return MCPWire.ToolResult("檔案沒有變更，已釋放申請。");
                    }
                    var message = CommandRoomMcpArguments.Required(args, "message", 4000);
                    PrivacyGuard.ValidatePrompt(message);
                    var outcome = await ReviewOrCommitAsync(task, existing with { Edit = existing.Edit with { Message = message } }, token)
                        .ConfigureAwait(false);
                    claims.Release(target);
                    Schedule();
                    return MCPWire.ToolResult(outcome);
                case "list_worktree_directory": return CommandRoomWorktreeTools.List(folder, args);
                case "read_worktree_file": return CommandRoomWorktreeTools.Read(folder, args);
                default: return MCPWire.ToolResult("這個工具只提供給指揮官。", true);
            }
        }
        finally { gate.Release(); }
    });

    async Task<string> ReviewOrCommitAsync(Guid taskID, CommandRoomFileReview review, CancellationToken token)
    {
        if (review.Risk is { } risk)
        {
            AddApproval("commit", risk, new { path = review.Edit.Path }, taskID, review);
            return "已等待擁有者核准。";
        }
        var task = Tasks().Single(item => item.Id == taskID);
        var head = await files.CommitAsync(Room, task, review, token).ConfigureAwait(false);
        UpdateTask(task with { Commits = [.. task.Commits, head] }, head);
        return head;
    }

    async Task<JsonObject> WaitForTasksAsync(JsonObject args, CancellationToken token)
    {
        var raw = CommandRoomMcpArguments.List(args, "task_ids");
        var seconds = CommandRoomMcpArguments.Integer(args, "timeout_seconds", 150, 1, 150);
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(token);
        deadline.CancelAfter(TimeSpan.FromSeconds(seconds));
        while (true)
        {
            Task signal;
            await gate.WaitAsync(token).ConfigureAwait(false);
            try
            {
                RequireActive();
                var tasks = raw.Length == 0
                    ? Tasks().Where(task => !seenCompletions.Contains(task.Id)).ToArray()
                    : raw.Select(Find).ToArray();
                var returned = tasks.Where(Finished).ToArray();
                if (returned.Length > 0)
                {
                    foreach (var item in returned) seenCompletions.Add(item.Id);
                    return MCPWire.ToolResult(CoreJson.Serialize(returned));
                }
                if (tasks.Length == 0 || jobs.Count == 0 || deadline.IsCancellationRequested)
                    return MCPWire.ToolResult(CoreJson.Serialize(tasks));
                signal = changed.Task;
            }
            finally { gate.Release(); }
            try { await signal.WaitAsync(deadline.Token).ConfigureAwait(false); }
            catch (OperationCanceledException) when (!token.IsCancellationRequested) { }
        }
    }

    readonly HashSet<Guid> seenCompletions = [];

    JsonObject MarkSeen(CommandRoomTask task)
    {
        if (Finished(task)) seenCompletions.Add(task.Id);
        return TaskDetail(task);
    }

    JsonObject TaskDetail(CommandRoomTask task) => MCPWire.ToolResult(CoreJson.Serialize(new
    {
        task.Id, task.Member, task.Status, task.Result, task.Commits, task.UnclaimedChanges, held = claims.Held(task.Id),
    }));

    JsonObject CancelTask(CommandRoomTask task)
    {
        if (jobs.TryGetValue(task.Id, out var job)) job.Stop.Cancel();
        else if (!Finished(task)) UpdateTask(task with { Status = "cancelled", FinishedAt = Now });
        Pulse();
        return TaskDetail(Tasks().Single(item => item.Id == task.Id));
    }

    JsonObject AskOwner(string question)
    {
        AddEntry("commander", CommandRoomProtocol.Text(question, 4000), Room.Commander);
        awaitingOwner = true;
        return MCPWire.ToolResult("已詢問擁有者。請結束這一輪。");
    }

    JsonObject Report(string summary, bool done)
    {
        if (done && (HasApproval() || Tasks().Any(task => !Finished(task))))
            return MCPWire.ToolResult("請先完成或中止待辦，並處理等候中的核准。", true);
        AddEntry("commander", CommandRoomProtocol.Text(summary, 4000), Room.Commander);
        if (done)
        {
            AddApproval("openPullRequest", "remote", new { branch = Room.Branch }, null, null);
            Save(Room with { Status = "finished", UpdatedAt = Now });
        }
        return MCPWire.ToolResult("已回報擁有者。");
    }

    async Task FinishAsync(bool cancelled)
    {
        Task[] active;
        await gate.WaitAsync(CancellationToken.None).ConfigureAwait(false);
        try
        {
            stopping = true;
            if (cancelled)
            {
                ResetCommander();
                foreach (var job in jobs.Values) job.Stop.Cancel();
            }
            active = jobs.Values.Select(job => job.Work).ToArray();
        }
        finally { gate.Release(); }
        try { await Task.WhenAll(active).ConfigureAwait(false); }
        finally
        {
            await gate.WaitAsync(CancellationToken.None).ConfigureAwait(false);
            try
            {
                if (Room.Status == "running")
                {
                    if (cancelled) AddEntry("system", "已停止指揮室作業。");
                    Save(cancelled ? CommandRoomRuntime.Recover(Room, Now) : Room with { Status = "paused", UpdatedAt = Now });
                }
                if (Room.Status == "finished")
                {
                    ResetCommander();
                }
            }
            finally
            {
                running = false;
                checkpoint = null;
                Pulse();
                gate.Release();
            }
        }
    }

    static async Task<JsonObject> ReplyAsync(Func<Task<JsonObject>> handle)
    {
        try { return await handle().ConfigureAwait(false); }
        catch (Exception error) when (error is IOException or WorkspaceError or OperationCanceledException
            or InvalidOperationException or ArgumentException or JsonException or UnauthorizedAccessException)
        { return MCPWire.ToolResult(CommandRoomProtocol.Text(error.Message, 1100), true); }
    }

    void RequireActive()
    {
        runToken.ThrowIfCancellationRequested();
        if (!running || Room.Status != "running") throw new IOException("指揮室已暫停。");
    }

    string Brief() =>
        "你是指揮官。使用 command 工具查成員、派工、等待結果、查狀態或中止任務。"
        + "遇到需要人決定的事用 ask_owner，完成後用 report(done=true)。不要在回覆中模擬工具呼叫。"
        + "\n房間目標：" + CommandRoomProtocol.Text(Room.Goal, 4000)
        + "\n最近紀錄：" + CoreJson.Serialize(Room.Entries.TakeLast(14).Select(entry =>
            new { entry.Kind, Body = CommandRoomProtocol.Text(entry.Body, 600) }));

    static string ValidateOwner(string message)
    {
        message = message.Trim();
        if (message.Length > 4000) throw new ArgumentException("訊息不可超過 4,000 字。");
        PrivacyGuard.ValidatePrompt(message);
        return message;
    }

    void Save(CommandRoomSetupRecord next)
    {
        (checkpoint ?? throw new InvalidOperationException("指揮室存檔已關閉。"))(next);
        record = next;
    }

    void Pulse()
    {
        var old = changed;
        changed = new(TaskCreationOptions.RunContinuationsAsynchronously);
        old.TrySetResult();
    }

    void AddEntry(string kind, string text, MemberID? author = null, Guid? task = null) => Save(Room with
    {
        Entries = [.. Room.Entries, new(Guid.NewGuid(), kind, text, Now) { Author = author, TaskID = task }], UpdatedAt = Now,
    });

    void UpdateTask(CommandRoomTask task, string? head = null, int? used = null) => Save(Room with
    {
        Tasks = Room.Tasks.Select(raw => CommandRoomProtocol.RuntimeRecord<CommandRoomTask>(raw).Id == task.Id
            ? CommandRoomProtocol.ToRecord(task) : raw).ToArray(),
        Head = head ?? Room.Head, Budget = Room.Budget with { Used = used ?? Room.Budget.Used }, UpdatedAt = Now,
    });

    CommandRoomTask[] Tasks() => Room.Tasks.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomTask>).ToArray();
    CommandRoomTask Find(JsonObject args) => Find(CommandRoomMcpArguments.Required(args, "task_id", 64));
    CommandRoomTask Find(string id)
    {
        var tasks = Tasks();
        if (Guid.TryParse(id, out var task))
            return tasks.FirstOrDefault(item => item.Id == task) ?? throw new IOException("沒有這個任務。");
        if (id.Length is < 8 or > 32 || !id.All(char.IsAsciiHexDigit)) throw new IOException("任務 ID 無效。");
        var matches = tasks.Where(item => item.Id.ToString("N").StartsWith(id, StringComparison.OrdinalIgnoreCase)).Take(2).ToArray();
        return matches.Length == 1 ? matches[0] : throw new IOException("找不到唯一符合的任務。");
    }
    static bool Finished(CommandRoomTask task) => task.Status is not ("running" or "queued" or "waitingQuota");
    static string PathArgument(JsonObject args) => CommandRoomPath.Normalize(CommandRoomMcpArguments.Required(args, "path", 240));

    void AddApproval(string action, string reason, object arguments, Guid? task, CommandRoomFileReview? review)
    {
        var card = new CommandRoomApproval(Guid.NewGuid(),
            CommandRoomProtocol.ToRecord(new Dictionary<string, object> { [action] = arguments }), reason, task, Now,
            Message: review?.Edit.Message, WindowsReview: review);
        Save(Room with { Approvals = [.. Room.Approvals, CommandRoomProtocol.ToRecord(card)], UpdatedAt = Now });
    }

    IEnumerable<CommandRoomApproval> Pending() => Room.Approvals.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>)
        .Where(card => card.Decision is null && card.Reason != "remote");
    bool HasApproval() => Pending().Any();
    HashSet<string> PendingPaths() => Pending().Where(card => card.WindowsReview is not null)
        .Select(card => card.WindowsReview!.Edit.Path).ToHashSet(StringComparer.OrdinalIgnoreCase);
    bool CanSpend() => Room.Budget.Used < int.MaxValue && (Room.Budget.Limit == 0 || Room.Budget.Used < Room.Budget.Limit);
    void Spend(int delta) => Save(Room with { Budget = Room.Budget with { Used = Math.Max(0, Room.Budget.Used + delta) }, UpdatedAt = Now });
    void PauseForBudget()
    {
        if (!Pending().Any(card => card.Reason == "budgetExhausted"))
            AddApproval("spend", "budgetExhausted", new { calls = 1 }, null, null);
    }

    void ResetCommander()
    {
        commander?.Dispose();
        commander = null;
        commanderBinding = null;
    }

    public void Dispose()
    {
        closed = true;
        ResetCommander();
    }
}
