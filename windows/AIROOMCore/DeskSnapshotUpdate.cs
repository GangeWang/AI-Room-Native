namespace AIROOMCore;

/// A directory could not be moved. The caller can suggest closing programs and retrying.
public sealed class DeskFolderMoveException : IOException
{
    internal DeskFolderMoveException(Exception cause) : base(cause.Message, cause) { }
}

/// A desk update must have all of its inputs before changing any live folder.
/// Keep replacements beside their destinations so that each move stays on one volume.
internal sealed class DeskSnapshotUpdate : IDisposable
{
    sealed class Entry(string destination, bool directory, bool present)
    {
        public readonly string Destination = destination;
        public readonly string Incoming = Sibling(destination, "next");
        public readonly string Backup = Sibling(destination, "previous");
        static string Sibling(string path, string kind) =>
            Path.Combine(Path.GetDirectoryName(path)!, $".airoom-{kind}-{Guid.NewGuid():N}");
        public readonly bool Present = present;
        public bool Prepared, Saved, Installed;

        public void Move(string source, string target)
        {
            if (!directory)
            {
                File.Move(source, target);
                return;
            }
            try { Directory.Move(source, target); }
            catch (Exception error) when (OperatingSystem.IsWindows() &&
                (error is UnauthorizedAccessException or IOException) && (error.HResult & 0xffff) is 5 or 32 or 33)
            {
                // An open directory handle and denied permissions can both surface as ERROR_ACCESS_DENIED.
                throw new DeskFolderMoveException(error);
            }
        }

        public void Clean(string path)
        {
            // Cleanup must not undo a committed change or delete a backup we failed to restore.
            try
            {
                if (directory) WorkspaceCleanup.DeleteDirectory(path);
                else WorkspaceCleanup.DeleteFile(path);
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    readonly List<Entry> entries = [];
    bool committed;

    public string PrepareFolder(string destination)
    {
        var entry = new Entry(destination, directory: true, present: Directory.Exists(destination));
        entries.Add(entry);
        Directory.CreateDirectory(entry.Incoming);
        entry.Prepared = true;
        return entry.Incoming;
    }

    public void RestoreFile(string destination, string? saved, bool present)
    {
        var entry = new Entry(destination, directory: false, present: present);
        entries.Add(entry);
        if (saved is null) return;
        Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
        entry.Prepared = true;
        File.Copy(saved, entry.Incoming, overwrite: false);
    }

    public void PrepareText(string destination, string text)
    {
        var entry = new Entry(destination, directory: false, present: File.Exists(destination));
        entries.Add(entry);
        using var stream = new FileStream(entry.Incoming, FileMode.CreateNew, FileAccess.Write);
        entry.Prepared = true;
        using var writer = new StreamWriter(stream);
        writer.Write(text);
    }

    public void RetireFolder(string folder) => entries.Add(new Entry(folder, directory: true, present: true));

    public void Commit()
    {
        try
        {
            foreach (var entry in entries)
            {
                if (entry.Present)
                {
                    entry.Move(entry.Destination, entry.Backup);
                    entry.Saved = true;
                }
                if (entry.Prepared)
                {
                    entry.Move(entry.Incoming, entry.Destination);
                    entry.Installed = true;
                }
            }
            committed = true;
        }
        catch (Exception failure)
        {
            var errors = new List<Exception> { failure };
            foreach (var entry in entries.AsEnumerable().Reverse())
            {
                try
                {
                    if (entry.Installed) entry.Move(entry.Destination, entry.Incoming);
                    if (entry.Saved) entry.Move(entry.Backup, entry.Destination);
                }
                catch (Exception rollback) { errors.Add(rollback); }
            }
            if (errors.Count > 1) throw new AggregateException(errors);
            throw;
        }
    }

    public void Dispose()
    {
        foreach (var entry in entries)
        {
            if (committed && entry.Saved) entry.Clean(entry.Backup);
            if (!committed && entry.Prepared) entry.Clean(entry.Incoming);
        }
    }
}
