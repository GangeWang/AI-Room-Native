namespace AIROOMCore;

/// <summary>Worker executors without MCP can edit a disposable copy. Only claimed paths are submitted.</summary>
public interface ICommandRoomWorkspaceWorker
{
    bool UsesWorkspace(MemberID member);
    Task<CommandRoomAgentReply> RunWorkspaceAsync(MemberID member, string work, string prompt, CancellationToken cancellation);
}

internal static class CommandRoomWorkerSnapshot
{
    public static async Task<(CommandRoomAgentReply Reply, CommandRoomWorkerReply? Proposal)> RunAsync(
        ICommandRoomWorkspaceWorker execution, CommandRoomTask task, string root, CancellationToken token)
    {
        var scratch = Directory.CreateTempSubdirectory("airoom-room-worker-").FullName;
        try
        {
            var staging = new WorkspaceStaging(scratch);
            var work = staging.Prepare(task.Id, root, token);
            var reply = await execution.RunWorkspaceAsync(task.Member, work,
                "只在目前工作資料夾完成任務。任務：" + task.Instruction + "\n允許提交的路徑："
                + string.Join("、", task.DeclaredFiles) + "\n完成後回報結果。", token).ConfigureAwait(false);
            if (reply.Error is not null) return (reply, null);

            var declared = task.DeclaredFiles.ToHashSet(StringComparer.OrdinalIgnoreCase);
            var changes = new List<CommandRoomEdit>();
            foreach (var change in staging.Changes(task.Id))
            {
                token.ThrowIfCancellationRequested();
                var path = CommandRoomPath.Normalize(change.Path);
                if (!declared.Contains(path))
                {
                    // Keep the path for reporting. The room will never apply this change.
                    changes.Add(new(path, null, ""));
                    continue;
                }
                string? content = null;
                if (change.Kind != ChangeKind.Deleted)
                {
                    var file = WorkspaceFileTransaction.ExistingFile(work, path) ?? throw new IOException("工作者檔案已移除。");
                    if (new FileInfo(file).Length > 262_144) throw new IOException($"檔案超出文字提交上限：{path}");
                    content = CommandRoomMcp.Utf8.GetString(await File.ReadAllBytesAsync(file, token).ConfigureAwait(false));
                    if (content.Contains('\0') || PrivacyGuard.ContainsSecrets(content))
                        throw new IOException($"檔案不是可提交的文字，或可能含有機密：{path}");
                }
                changes.Add(new(path, content, $"Update {path}"));
            }
            return (reply, new(reply.Text, changes));
        }
        finally
        {
            // Transient snapshots can include read-only Git checkout files.
            try { Directory.Delete(scratch, recursive: true); }
            catch (Exception failure) when (failure is IOException or UnauthorizedAccessException) { }
        }
    }
}
