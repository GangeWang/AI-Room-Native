using System.Text.Json;

namespace AIROOMCore;

public sealed record CommandRoomAgentReply(string Text, string? Error = null, bool Sent = true, bool QuotaExhausted = false);

public interface ICommandRoomAgents
{
    bool Available(MemberID member);
    Task<CommandRoomAgentReply> AskAsync(MemberID member, string workspace, string prompt, CancellationToken cancellation);
}

/// <summary>Serial execution of a room. Every externally visible transition is checkpointed.</summary>
public sealed class CommandRoomRuntime(ICommandRoomAgents agents, ICommandRoomFiles files, TimeProvider? clock = null)
{
    readonly TimeProvider time = clock ?? TimeProvider.System;
    DateTimeOffset Now => time.GetUtcNow();

    public async Task RunAsync(CommandRoomSetupRecord room, string ownerMessage, Action<CommandRoomSetupRecord> checkpoint,
        CancellationToken cancellation)
    {
        room = await files.RecoverCommitAsync(room, checkpoint, cancellation).ConfigureAwait(false);
        if (room.Status is "stopped" or "finished" || room.Project is not null || room.Delivery is not null)
            throw new IOException("這間指揮室已結束。");
        var work = await files.VerifyAsync(room, cancellation).ConfigureAwait(false);
        var run = new RoomRun(Recover(room, Now), checkpoint);
        if (run.Room.Approvals.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>).Any(card => card.Decision is null))
            throw new IOException("請先處理等待核准的項目。");

        var text = ownerMessage.Trim();
        if (text.Length > 4000) throw new ArgumentException("訊息不可超過 4,000 字。");
        PrivacyGuard.ValidatePrompt(text);
        run.Update(run.Room with { Status = "running", UpdatedAt = Now,
            Entries = text.Length == 0 ? run.Room.Entries : [.. run.Room.Entries, new(Guid.NewGuid(), "owner", text, Now)] });
        try
        {
            // Bound an unattended cycle, even if the room's total budget is unlimited.
            for (var cycle = 0; cycle < 4; cycle++)
            {
                cancellation.ThrowIfCancellationRequested();
                if (!await DrainTasksAsync(run, work, cancellation).ConfigureAwait(false)) break;
                var commander = run.Room.Commander;
                var reply = await AskAsync(run, commander, work, CommandRoomProtocol.CommanderPrompt(run.Room), null,
                    cancellation).ConfigureAwait(false);
                if (reply is null) break;
                var plan = CommandRoomProtocol.Plan(reply.Text, run.Room.Members);
                if (plan.Reply.Length > 0) AddEntry(run, "commander", plan.Reply, commander);
                foreach (var task in Tasks(run.Room).Where(task => plan.CancelTasks.Contains(task.Id)
                    && task.Status is "queued" or "waitingQuota"))
                    ChangeTask(run, task with { Status = "cancelled", FinishedAt = Now });
                if (plan.Done && plan.Tasks.Count == 0)
                {
                    AddApproval(run, "openPullRequest", "remote", new { branch = run.Room.Branch }, null, null);
                    run.Update(run.Room with { Status = "finished", UpdatedAt = Now });
                    return;
                }
                foreach (var task in plan.Tasks) Queue(run, task);
                if (plan.WaitForOwner || plan.Tasks.Count == 0) break;
                if (cycle == 3)
                {
                    await DrainTasksAsync(run, work, cancellation).ConfigureAwait(false);
                    AddEntry(run, "system", "已完成這一輪的自動派工。按「繼續」可由指揮官檢查結果。");
                }
            }
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            AddEntry(run, "system", "已停止指揮室作業。");
        }
        catch (Exception error) when (error is IOException or JsonException or NativeCLIError or WorkspaceError
            or InvalidOperationException or UnauthorizedAccessException or ArgumentException)
        {
            AddEntry(run, "system", CommandRoomProtocol.Text(error.Message, 1500));
        }
        run.Update(Pause(run.Room, Now, cancellation.IsCancellationRequested));
    }

    public async Task DecideAsync(CommandRoomSetupRecord room, Guid id, bool approve, int? budget,
        Action<CommandRoomSetupRecord> checkpoint, CancellationToken cancellation)
    {
        room = await files.RecoverCommitAsync(room, checkpoint, cancellation).ConfigureAwait(false);
        if (approve && room.Approvals.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>)
            .Any(item => item.Id == id && item.Decision == "approved"))
            return;
        var run = new RoomRun(room, checkpoint);
        var card = room.Approvals.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>)
            .SingleOrDefault(item => item.Id == id && item.Decision is null)
            ?? throw new IOException("找不到等待核准的項目。");
        if (card.Reason == "remote") throw new IOException("請使用「交付」分頁核對遠端操作。");
        await files.VerifyAsync(room, cancellation).ConfigureAwait(false);
        var next = room;
        if (approve && card.Reason == "budgetExhausted")
        {
            if (budget is null || budget < 0 || (budget > 0 && budget <= room.Budget.Used))
                throw new ArgumentException("預算必須大於已用次數，或設成 0 表示無上限。");
            next = room with { Budget = room.Budget with { Limit = budget.Value } };
        }
        if (approve && card.WindowsReview is { } review)
        {
            var task = Tasks(run.Room).SingleOrDefault(item => item.Id == card.TaskID)
                ?? throw new IOException("找不到核准所屬的任務。");
            var hash = await files.CommitApprovedAsync(run.Room, task, review, id, cancellation).ConfigureAwait(false);
            next = ReplaceTask(next, task with { Commits = [.. task.Commits, hash] }) with { Head = hash };
        }
        if (approve && card.Reason != "budgetExhausted" && card.WindowsReview is null)
            throw new IOException("此項核准缺少可驗證的檔案內容。");
        var changed = card with { Decision = approve ? "approved" : "rejected", DecidedAt = Now };
        run.Update(next with
        {
            Approvals = next.Approvals.Select(raw => CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>(raw).Id == id
                ? CommandRoomProtocol.ToRecord(changed) : raw).ToArray(),
            Entries = [.. next.Entries, new(Guid.NewGuid(), "approval",
                approve ? "擁有者已核准提案。" : "擁有者已拒絕提案。", Now)],
            UpdatedAt = Now,
        });
    }

    public static CommandRoomSetupRecord Recover(CommandRoomSetupRecord room, DateTimeOffset now) =>
        room.Status == "running" ? Pause(room, now, true) : room;

    static CommandRoomSetupRecord Pause(CommandRoomSetupRecord room, DateTimeOffset now, bool interrupt) =>
        room with
        {
            Status = "paused", UpdatedAt = now,
            Tasks = room.Tasks.Select(raw =>
            {
                var task = CommandRoomProtocol.RuntimeRecord<CommandRoomTask>(raw);
                return (task.Status == "running" || (interrupt && task.Status is "queued" or "waitingQuota"))
                    ? CommandRoomProtocol.ToRecord(task with { Status = "interrupted", FinishedAt = now }) : raw;
            }).ToArray(),
        };

    async Task<bool> DrainTasksAsync(RoomRun run, string work, CancellationToken cancellation)
    {
        foreach (var task in Tasks(run.Room).Where(task => task.Status is "queued" or "waitingQuota"))
        {
            cancellation.ThrowIfCancellationRequested();
            var answer = await AskAsync(run, task.Member, work, CommandRoomProtocol.WorkerPrompt(run.Room, task), task,
                cancellation).ConfigureAwait(false);
            if (answer is null) return false;
            var result = CommandRoomProtocol.Worker(answer.Text);
            var claims = new HashSet<string>(task.DeclaredFiles, StringComparer.OrdinalIgnoreCase);
            var unclaimed = result.Changes.Where(edit => !claims.Contains(edit.Path)).Select(edit => edit.Path).ToArray();
            var working = task with { Status = "running", Result = result.Summary, UnclaimedChanges = unclaimed };
            foreach (var edit in result.Changes.Where(edit => claims.Contains(edit.Path)))
            {
                cancellation.ThrowIfCancellationRequested();
                if (await files.ReviewAsync(run.Room, edit, cancellation).ConfigureAwait(false) is not { } review) continue;
                if (review.Risk is { } risk)
                {
                    AddApproval(run, "commit", risk, new { path = edit.Path, change = edit.Content is null ? "deleted"
                        : review.Before is null ? "added" : "modified", removedFraction = 0.0 }, task.Id, review);
                    continue;
                }
                var head = await files.CommitAsync(run.Room, working, review, cancellation).ConfigureAwait(false);
                working = working with { Commits = [.. working.Commits, head] };
                run.Update(ReplaceTask(run.Room, working) with { Head = head, UpdatedAt = Now });
            }
            ChangeTask(run, working with { Status = "done", FinishedAt = Now });
            AddEntry(run, "taskResult", unclaimed.Length == 0 ? result.Summary
                : result.Summary + "\n未宣告路徑已保留原樣：" + string.Join("、", unclaimed), task.Member, task.Id);
            if (run.Room.Approvals.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>).Any(card => card.Decision is null))
                return false;
        }
        return true;
    }

    async Task<CommandRoomAgentReply?> AskAsync(RoomRun run, MemberID member, string work, string prompt, CommandRoomTask? task,
        CancellationToken cancellation)
    {
        var budget = run.Room.Budget;
        if (budget.Used == int.MaxValue || (budget.Limit > 0 && budget.Used >= budget.Limit))
        {
            AddApproval(run, "spend", "budgetExhausted", new { calls = 1 }, task?.Id, null);
            return null;
        }
        if (!agents.Available(member))
        {
            if (task is not null) ChangeTask(run, task with { Status = "waitingQuota" });
            AddEntry(run, "system", $"{member.RawValue} 目前無法接新工作。");
            return null;
        }
        var next = task is null ? run.Room : ReplaceTask(run.Room, task with { Status = "running" });
        run.Update(next with { Budget = budget with { Used = budget.Used + 1 }, UpdatedAt = Now });
        var reply = await agents.AskAsync(member, work, prompt, cancellation).ConfigureAwait(false);
        if (!reply.Sent || reply.QuotaExhausted)
            run.Update(run.Room with { Budget = run.Room.Budget with { Used = budget.Used }, UpdatedAt = Now });
        if (reply.Error is null) return reply;
        if (task is not null)
            ChangeTask(run, task with { Status = reply.QuotaExhausted ? "waitingQuota" : cancellation.IsCancellationRequested ? "interrupted" : "failed",
                Result = CommandRoomProtocol.Text(reply.Error, 1500), FinishedAt = reply.QuotaExhausted ? null : Now });
        AddEntry(run, "system", CommandRoomProtocol.Text(reply.Error, 1500));
        return null;
    }

    void Queue(RoomRun run, CommandRoomDispatch dispatch)
    {
        var task = new CommandRoomTask(Guid.NewGuid(), dispatch.Member, dispatch.Instruction, dispatch.Files, "queued",
            "", [], [], Now);
        run.Update(run.Room with { Tasks = [.. run.Room.Tasks, CommandRoomProtocol.ToRecord(task)], UpdatedAt = Now });
        AddEntry(run, "dispatch", task.Instruction, task.Member, task.Id);
    }

    void AddApproval(RoomRun run, string action, string reason, object parameters, Guid? task, CommandRoomFileReview? review)
    {
        var card = new CommandRoomApproval(Guid.NewGuid(),
            CommandRoomProtocol.ToRecord(new Dictionary<string, object> { [action] = parameters }), reason, task,
            Now, Message: review?.Edit.Message, WindowsReview: review);
        run.Update(run.Room with { Approvals = [.. run.Room.Approvals, CommandRoomProtocol.ToRecord(card)], UpdatedAt = Now });
    }

    void AddEntry(RoomRun run, string kind, string body, MemberID? author = null, Guid? task = null) =>
        run.Update(run.Room with { Entries = [.. run.Room.Entries,
            new CommandRoomSetupEntry(Guid.NewGuid(), kind, body, Now) { Author = author, TaskID = task }], UpdatedAt = Now });

    void ChangeTask(RoomRun run, CommandRoomTask task) => run.Update(ReplaceTask(run.Room, task) with { UpdatedAt = Now });
    static IEnumerable<CommandRoomTask> Tasks(CommandRoomSetupRecord room) =>
        room.Tasks.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomTask>);
    static CommandRoomSetupRecord ReplaceTask(CommandRoomSetupRecord room, CommandRoomTask task) =>
        room with { Tasks = room.Tasks.Select(raw => CommandRoomProtocol.RuntimeRecord<CommandRoomTask>(raw).Id == task.Id
            ? CommandRoomProtocol.ToRecord(task) : raw).ToArray() };

    sealed class RoomRun(CommandRoomSetupRecord room, Action<CommandRoomSetupRecord> checkpoint)
    {
        public CommandRoomSetupRecord Room { get; private set; } = room;
        public void Update(CommandRoomSetupRecord next)
        {
            try { checkpoint(next); }
            catch (Exception failure) when (failure is IOException or UnauthorizedAccessException or InvalidOperationException)
            {
                throw new CommandRoomCheckpointFailure(failure);
            }
            Room = next;
        }
    }

    sealed class CommandRoomCheckpointFailure(Exception failure)
        : Exception($"無法確認指揮室存檔，已停止作業。{failure.Message}", failure);
}
