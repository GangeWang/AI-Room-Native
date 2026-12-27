namespace AIROOMCore;

/// An old backup can be locked even after the write, or its reversal, has succeeded.
/// Only a matching receipt inside this particular backup permits deferred deletion.
internal sealed class WorkspaceBackup
{
    // Only publication and detachment share a gate. File copies and tree walks stay outside.
    static readonly object Transition = new();
    readonly string folder;
    readonly string ticket;
    readonly string receipt;

    WorkspaceBackup(string folder, Guid batch)
    {
        this.folder = folder;
        ticket = Ticket(folder);
        receipt = Path.Combine(folder, $".airoom-finished-{batch:N}");
    }

    static string Ticket(string folder) => Path.Combine(Path.GetDirectoryName(folder)!, "rollback-batch");

    // Never let a locked ticket cause a partial recursive discard. A stage that has
    // already disappeared needs no cleanup.
    public static void ClearStaleTicket(string folder)
    {
        lock (Transition)
        {
            try { _ = File.GetAttributes(folder); }
            catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException)
            {
                RemoveTicket(Ticket(folder));
                return;
            }
            throw new WorkspaceCleanupPendingException();
        }
    }

    static void RemoveTicket(string path)
    {
        try { File.Delete(path); }
        catch (DirectoryNotFoundException) { }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            throw new WorkspaceCleanupPendingException(error);
        }
    }

    public static WorkspaceBackup Begin(string folder)
    {
        lock (Transition) return Reserve(folder);
    }

    static WorkspaceBackup Reserve(string folder)
    {
        // Reserve an empty directory without ever adopting another writer's backup.
        var id = Guid.NewGuid();
        var batch = new WorkspaceBackup(folder, id);
        var pending = Path.Combine(Path.GetDirectoryName(folder)!, $".airoom-start-{id:N}");
        Directory.CreateDirectory(pending);
        try { Directory.Move(pending, folder); }
        catch
        {
            Directory.Delete(pending);
            throw;
        }

        try
        {
            // A stale ticket must be removed or the new write cannot start.
            RemoveTicket(batch.ticket);
            using var file = new FileStream(batch.ticket, FileMode.CreateNew, FileAccess.Write);
            file.Write(id.ToByteArray());
            return batch;
        }
        catch
        {
            Directory.Delete(folder);
            throw;
        }
    }

    public static WorkspaceBackup? Completed(string folder)
    {
        var ticket = Ticket(folder);
        try
        {
            if ((File.GetAttributes(ticket) & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
                return null;
            using var file = File.OpenRead(ticket);
            return ReadReceipt(folder, file);
        }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException) { return null; }
    }

    static WorkspaceBackup? ReadReceipt(string folder, FileStream file)
    {
        Span<byte> bytes = stackalloc byte[16];
        if (file.Length != bytes.Length) return null;
        file.ReadExactly(bytes);
        var batch = new WorkspaceBackup(folder, new Guid(bytes));
        if ((File.GetAttributes(folder) & FileAttributes.ReparsePoint) != 0) return null;
        var attributes = File.GetAttributes(batch.receipt);
        return (attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) == 0 ? batch : null;
    }

    public void Finish()
    {
        // Never publish a completion receipt for an incomplete reversal.
        try
        {
            using var marker = new FileStream(receipt, FileMode.CreateNew, FileAccess.Write);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return; }
        TryClean();
    }

    public bool TryClean()
    {
        try
        {
            var retired = Path.Combine(Path.GetDirectoryName(folder)!, Path.GetFileName(receipt));
            using (var lease = File.OpenRead(ticket))
            {
                // A check may be retried after a different write has claimed this same path.
                // Keep the ticket open without delete sharing while walking the backup.
                if (ReadReceipt(folder, lease)?.receipt != receipt) return false;
                foreach (var entry in Directory.EnumerateFileSystemEntries(folder))
                {
                    if (entry == receipt) continue;
                    if (Directory.Exists(entry)) WorkspaceCleanup.DeleteDirectory(entry);
                    else WorkspaceCleanup.DeleteFile(entry);
                }
            }
            lock (Transition)
            {
                // Recheck after releasing the handle, then detach the folder WITH its proof.
                // A directory lock leaves the entire pair available to the next check.
                if (Completed(folder)?.receipt != receipt) return false;
                Directory.Move(folder, retired);
                try { File.Delete(ticket); }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
            }
            WorkspaceCleanup.DeleteDirectory(retired);
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return false; }
    }
}
