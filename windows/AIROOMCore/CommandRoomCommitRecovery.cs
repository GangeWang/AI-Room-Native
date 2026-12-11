namespace AIROOMCore;

internal static class CommandRoomCommitRecovery
{
    internal static CommandRoomSetupRecord Record(CommandRoomSetupRecord room, CommandRoomCommitIntent intent, DateTimeOffset now)
    {
        var task = room.Tasks.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomTask>).SingleOrDefault(item => item.Id == intent.Task)
            ?? throw new IOException("找不到提交紀錄所屬的指揮室任務。");
        var updated = task with { Commits = task.Commits.Contains(intent.Commit) ? task.Commits : [.. task.Commits, intent.Commit] };
        var next = room with
        {
            Head = intent.Commit,
            UpdatedAt = now,
            Tasks = room.Tasks.Select(raw => CommandRoomProtocol.RuntimeRecord<CommandRoomTask>(raw).Id == task.Id
                ? CommandRoomProtocol.ToRecord(updated) : raw).ToArray(),
        };
        if (intent.Approval is not { } id)
            return next with { Entries = [.. next.Entries, new(Guid.NewGuid(), "system", "已復原中斷的檔案提交。", now) { TaskID = task.Id }] };

        var approval = room.Approvals.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>)
            .SingleOrDefault(card => card.Id == id && card.TaskID == task.Id && card.Decision is null
                && card.WindowsReview?.Edit.Path == intent.Path)
            ?? throw new IOException("待復原的提交與擁有者核准紀錄不符。");
        var review = approval.WindowsReview!;
        var data = review.Edit.Content is null ? null : System.Text.Encoding.UTF8.GetBytes(review.Edit.Content);
        if (intent.SourceHash != (review.AppliedHash ?? review.BeforeHash)
            || CommandRoomCommitTransaction.Hash(intent.Content) != CommandRoomCommitTransaction.Hash(data))
            throw new IOException("待復原的檔案與核准內容不符。");
        return next with
        {
            Approvals = next.Approvals.Select(raw => CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>(raw).Id == id
                ? CommandRoomProtocol.ToRecord(approval with { Decision = "approved", DecidedAt = now }) : raw).ToArray(),
            Entries = [.. next.Entries, new(Guid.NewGuid(), "approval", "已復原擁有者核准的提交。", now) { TaskID = task.Id }],
        };
    }
}
