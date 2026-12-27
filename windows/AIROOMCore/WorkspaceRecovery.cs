namespace AIROOMCore;

/// A previous write-back could not be fully reversed. Never discard its only recovery copy.
public sealed class WorkspaceRecoveryException : IOException
{
    public string BackupPath { get; }

    internal WorkspaceRecoveryException(string path, Exception? cause = null)
        : base($"寫回未完全還原，請先救回原檔並移出備份資料夾：{path}", cause)
    {
        BackupPath = path;
    }
}

public static class WorkspaceRecovery
{
    // A locked or unreadable backup must not be treated as missing.
    internal static string CheckStage(string stage)
    {
        var backup = Path.Combine(stage, "rollback");
        try { _ = File.GetAttributes(backup); }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException) { return backup; }
        throw new WorkspaceRecoveryException(backup);
    }

    /// Project deletion bypasses per-round Discard. Check both kinds of stages first.
    public static void DiscardProjectCopies(string root, Guid flowID)
    {
        var directory = Path.Combine(root, "flows", flowID.ToString("D"));
        if (!Directory.Exists(directory)) return;
        foreach (var kind in new[] { "rounds", "tasks" })
        {
            var storage = Path.Combine(directory, kind);
            if (!Directory.Exists(storage)) continue;
            foreach (var stage in Directory.EnumerateDirectories(storage))
                CheckStage(stage);
        }
        WorkspaceCleanup.DeleteDirectory(directory);
    }
}
