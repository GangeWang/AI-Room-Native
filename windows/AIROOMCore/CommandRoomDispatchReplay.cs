namespace AIROOMCore;

/// <summary>Exact request keys survive restarts. Unkeyed repeats are coalesced within a turn or while work is pending.</summary>
internal static class CommandRoomDispatchReplay
{
    public static CommandRoomTask? Find(IReadOnlyList<CommandRoomTask> tasks, IReadOnlySet<Guid> turn, MemberID member,
        string instruction, IReadOnlyList<string> paths, string? key)
    {
        bool SameWork(CommandRoomTask task) => task.Member == member && task.Instruction.Trim() == instruction
            && new HashSet<string>(task.DeclaredFiles, StringComparer.OrdinalIgnoreCase).SetEquals(paths);

        if (key is not null)
        {
            var previous = tasks.SingleOrDefault(task => task.DispatchRequestId == key);
            if (previous is not null && !SameWork(previous))
                throw new IOException("request_id 已用於不同的派工。請替新工作選不同的識別碼。");
            return previous;
        }
        return tasks.LastOrDefault(task => SameWork(task)
            && (turn.Contains(task.Id) || task.Status is "queued" or "running" or "waitingQuota"));
    }
}
