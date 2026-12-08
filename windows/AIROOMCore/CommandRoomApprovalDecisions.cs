namespace AIROOMCore;

/// <summary>Applies an owner's approval to the checkpointed room without starting an agent.</summary>
public sealed class CommandRoomApprovalDecisions(ICommandRoomFiles files, TimeProvider? clock = null)
{
    DateTimeOffset Now => (clock ?? TimeProvider.System).GetUtcNow();

    public async Task DecideAsync(CommandRoomSetupRecord room, Guid id, bool approve, int? budget,
        Action<CommandRoomSetupRecord> checkpoint, CancellationToken cancellation)
    {
        room = await files.RecoverCommitAsync(room, checkpoint, cancellation).ConfigureAwait(false);
        if (approve && room.Approvals.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>)
            .Any(item => item.Id == id && item.Decision == "approved"))
            return;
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
            var task = CommandRoomTaskRecords.Read(room).SingleOrDefault(item => item.Id == card.TaskID)
                ?? throw new IOException("找不到核准所屬的任務。");
            var hash = await files.CommitApprovedAsync(room, task, review, id, cancellation).ConfigureAwait(false);
            next = CommandRoomTaskRecords.Replace(next, task with { Commits = [.. task.Commits, hash] }) with { Head = hash };
        }
        if (approve && card.Reason != "budgetExhausted" && card.WindowsReview is null)
            throw new IOException("此項核准缺少可驗證的檔案內容。");
        var changed = card with { Decision = approve ? "approved" : "rejected", DecidedAt = Now };
        CommandRoomCheckpointFailure.Write(checkpoint, next with
        {
            Approvals = next.Approvals.Select(raw => CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>(raw).Id == id
                ? CommandRoomProtocol.ToRecord(changed) : raw).ToArray(),
            Entries = [.. next.Entries, new(Guid.NewGuid(), "approval",
                approve ? "擁有者已核准提案。" : "擁有者已拒絕提案。", Now)],
            UpdatedAt = Now,
        });
    }
}
