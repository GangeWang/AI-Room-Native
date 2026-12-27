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

public sealed class WorkspaceCleanupPendingException : IOException
{
    internal WorkspaceCleanupPendingException(Exception? cause = null)
        : base("上次寫回的暫存檔仍在使用中，請關閉相關程式後再試。", cause) { }
}

public static class WorkspaceRecovery
{
    // A locked or unreadable backup must not be treated as missing.
    static FileAttributes? Attributes(string path, Func<string, FileAttributes>? read = null)
    {
        try { return (read ?? File.GetAttributes)(path); }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException) { return null; }
    }

    static bool HasDirectory(string path)
    {
        var attributes = Attributes(path);
        if (attributes is null) return false;
        if ((attributes.Value & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != FileAttributes.Directory)
            throw WorkspaceError.UnsafeFile(path);
        return true;
    }

    static WorkspaceBackup? Inspect(string backup, Func<string, FileAttributes>? read = null)
    {
        var attributes = Attributes(backup, read);
        if (attributes is null) return null;
        if ((attributes.Value & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != FileAttributes.Directory)
            throw new WorkspaceRecoveryException(backup);
        return WorkspaceBackup.Completed(backup) ?? throw new WorkspaceRecoveryException(backup);
    }

    internal static string CheckStage(string stage, bool requireClean = false, Func<string, FileAttributes>? read = null)
    {
        var backup = Path.Combine(stage, "rollback");
        if (!HasDirectory(stage)) return backup;
        var retired = Inspect(backup, read);
        if (retired is not null && !retired.TryClean() && requireClean) throw new WorkspaceCleanupPendingException();
        if (requireClean) WorkspaceBackup.ClearStaleTicket(backup);
        return backup;
    }

    /// Project deletion bypasses per-round Discard. Check both kinds of stages first.
    public static void DiscardProjectCopies(string root, Guid flowID)
    {
        var directory = Path.Combine(root, "flows", flowID.ToString("D"));
        if (!HasDirectory(directory)) return;
        foreach (var kind in new[] { "rounds", "tasks" })
        {
            var storage = Path.Combine(directory, kind);
            if (!HasDirectory(storage)) continue;
            foreach (var stage in Directory.EnumerateDirectories(storage))
            {
                if (HasDirectory(stage)) _ = Inspect(Path.Combine(stage, "rollback"));
            }
        }
        // Recovery checks must succeed before any ordinary busy file can be ignored.
        try { WorkspaceCleanup.DeleteDirectory(directory); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }
}
