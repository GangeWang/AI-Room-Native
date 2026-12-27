namespace AIROOMCore;

/// A desk undo must have all of its inputs before changing any live folder.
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
            if (directory) Directory.Move(source, target);
            else File.Move(source, target);
        }

        public void Clean(string path)
        {
            // Cleanup must not undo a committed change or delete a backup we failed to restore.
            try
            {
                if (directory) Directory.Delete(path, recursive: true);
                else File.Delete(path);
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
