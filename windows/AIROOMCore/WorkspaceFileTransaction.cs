namespace AIROOMCore;

/// <summary>Verified changes to ordinary files, with a journal retained if rollback fails.</summary>
internal static class WorkspaceFileTransaction
{
    internal sealed record ChangeSet(string Target, string Before, string After, IReadOnlyList<string> Paths);
    sealed record Entry(string Target, string RelativePath, bool HadOriginal, bool HasReplacement);
    sealed record Journal(int Version, List<Entry> Files);

    internal static string? ExistingFile(string root, string relativePath)
    {
        if (Path.IsPathRooted(relativePath)) throw WorkspaceError.UnsafeFile(relativePath);
        var parts = relativePath.Split([Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar]);
        if (parts.Any(part => part.Length == 0 || part is "." or ".." || part.Contains(':')))
            throw WorkspaceError.UnsafeFile(relativePath);
        RequirePlainDirectory(root);
        var current = root;
        for (var index = 0; index < parts.Length; index++)
        {
            current = Path.Combine(current, parts[index]);
            FileAttributes attributes;
            try { attributes = File.GetAttributes(current); }
            catch (FileNotFoundException) { return null; }
            catch (DirectoryNotFoundException) { return null; }
            if ((attributes & FileAttributes.ReparsePoint) != 0) throw WorkspaceError.UnsafeFile(relativePath);
            var directory = (attributes & FileAttributes.Directory) != 0;
            if (index == parts.Length - 1)
            {
                if (directory) throw WorkspaceError.Conflict([relativePath]);
                return current;
            }
            if (!directory) throw WorkspaceError.Conflict([relativePath]);
        }
        return null;
    }

    internal static void RequirePlainDirectory(string root)
    {
        for (var directory = new DirectoryInfo(root); directory is not null; directory = directory.Parent)
        {
            if (!directory.Exists) throw WorkspaceError.Missing(directory.FullName);
            if ((directory.Attributes & FileAttributes.ReparsePoint) != 0)
                throw WorkspaceError.UnsafeFile(directory.FullName);
        }
    }

    internal static void Apply(string target, string before, string after, IReadOnlyList<string> paths,
        string journal) => Apply([new(target, before, after, paths)], journal);

    internal static void Apply(IReadOnlyList<ChangeSet> changes, string journal)
    {
        if (File.Exists(journal)) throw WorkspaceError.UnsafeFile($"上次操作仍待回復：{journal}");
        var files = changes.SelectMany(change => change.Paths.Select(path => (
            Target: change.Target, Path: path, Before: ExistingFile(change.Before, path), After: ExistingFile(change.After, path))))
            .Where(file => !WorkspaceStaging.EqualFiles(file.Before, file.After)).ToList();
        if (files.Count == 0) return;
        var conflicts = files.Where(file => !WorkspaceStaging.EqualFiles(ExistingFile(file.Target, file.Path), file.Before))
            .Select(file => file.Path).ToArray();
        if (conflicts.Length != 0) throw WorkspaceError.Conflict(conflicts);
        var snapshot = journal + ".files";
        if (Directory.Exists(snapshot))
            throw WorkspaceError.UnsafeFile($"發現保留的復原快照：{snapshot}");
        Directory.CreateDirectory(snapshot);
        var manifest = new Journal(1, []);
        var pending = journal + ".new";
        try
        {
            foreach (var file in files)
            {
                var index = manifest.Files.Count;
                var current = ExistingFile(file.Target, file.Path);
                if (!WorkspaceStaging.EqualFiles(current, file.Before)) throw WorkspaceError.Conflict([file.Path]);
                if (current is not null) Snapshot(current, SnapshotPath(snapshot, index, before: true));
                if (file.After is not null) Snapshot(file.After, SnapshotPath(snapshot, index, before: false));
                manifest.Files.Add(new Entry(file.Target, file.Path, current is not null, file.After is not null));
            }
            using (var output = new FileStream(pending, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                System.Text.Json.JsonSerializer.Serialize(output, manifest);
                output.Flush(flushToDisk: true);
            }
            File.Move(pending, journal);
        }
        catch
        {
            File.Delete(pending);
            RemoveSnapshot(snapshot);
            throw;
        }

        var visited = 0;
        try
        {
            foreach (var entry in manifest.Files)
            {
                var index = visited++;
                Replace(entry.Target, entry.RelativePath, Before(entry, snapshot, index), After(entry, snapshot, index));
            }
        }
        catch (Exception error)
        {
            try
            {
                RecoverEntries(manifest, snapshot, visited);
            }
            catch (Exception rollbackError)
            {
                throw new IOException($"寫入中斷且未能完整復原。已保留紀錄：{journal}",
                    new AggregateException(error, rollbackError));
            }
            File.Delete(journal);
            RemoveSnapshot(snapshot);
            throw;
        }
        File.Delete(journal);
        RemoveSnapshot(snapshot);
    }

    internal static void Recover(string journal, IReadOnlyList<string> allowedTargets)
    {
        var record = System.Text.Json.JsonSerializer.Deserialize<Journal>(File.ReadAllText(journal));
        if (record is not { Version: 1, Files: { Count: > 0 } } || record.Files.Any(entry =>
                !allowedTargets.Contains(entry.Target, StringComparer.OrdinalIgnoreCase)))
            throw WorkspaceError.UnsafeFile($"無法核對復原紀錄：{journal}");
        var snapshot = journal + ".files";
        RecoverEntries(record, snapshot, record.Files.Count);
        File.Delete(journal);
        RemoveSnapshot(snapshot);
    }

    static void RecoverEntries(Journal record, string snapshot, int count)
    {
        RequirePlainDirectory(snapshot);
        var reverse = new List<(Entry File, string? Current, string? Before)>();
        for (var index = count - 1; index >= 0; index--)
        {
            var entry = record.Files[index];
            var before = Before(entry, snapshot, index);
            var current = ExistingFile(entry.Target, entry.RelativePath);
            if (WorkspaceStaging.EqualFiles(current, before)) continue;
            var after = After(entry, snapshot, index);
            if (!WorkspaceStaging.EqualFiles(current, after)) throw WorkspaceError.Conflict([entry.RelativePath]);
            reverse.Add((entry, after, before));
        }
        foreach (var item in reverse)
            Replace(item.File.Target, item.File.RelativePath, item.Current, item.Before);
    }

    static string SnapshotPath(string snapshot, int index, bool before) =>
        Path.Combine(snapshot, $"{index}.{(before ? "before" : "after")}");

    static string? Before(Entry entry, string snapshot, int index) => entry.HadOriginal
        ? SnapshotEntry(snapshot, index, before: true) : null;

    static string? After(Entry entry, string snapshot, int index) => entry.HasReplacement
        ? SnapshotEntry(snapshot, index, before: false) : null;

    static string SnapshotEntry(string snapshot, int index, bool before) =>
        ExistingFile(snapshot, Path.GetFileName(SnapshotPath(snapshot, index, before))) ?? throw WorkspaceError.Missing(snapshot);

    static void Snapshot(string source, string destination)
    {
        File.Copy(source, destination, overwrite: false);
    }

    static void RemoveSnapshot(string path)
    {
        try { Directory.Delete(path, recursive: true); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { /* leave retained files in place */ }
    }

    static void Replace(string target, string path, string? expected, string? replacement)
    {
        if (!WorkspaceStaging.EqualFiles(ExistingFile(target, path), expected))
            throw WorkspaceError.Conflict([path]);
        var destination = Path.Combine(target, path);
        if (replacement is null)
        {
            File.Delete(destination);
            return;
        }
        var parent = Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
        RequirePlainDirectory(parent.FullName);
        var temporary = Path.Combine(parent.FullName, $".airoom-write-{Guid.NewGuid():N}.tmp");
        try
        {
            File.Copy(replacement, temporary, overwrite: false);
            if (!WorkspaceStaging.EqualFiles(ExistingFile(target, path), expected))
                throw WorkspaceError.Conflict([path]);
            if (expected is null) File.Move(temporary, destination);
            else File.Replace(temporary, destination, destinationBackupFileName: null);
        }
        finally
        {
            if (File.Exists(temporary)) File.Delete(temporary);
        }
    }
}
