namespace AIROOMCore;

/// <summary>Verified changes to ordinary files, with a journal retained if rollback fails.</summary>
internal static class WorkspaceFileTransaction
{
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
        string journal, Action? commit = null)
    {
        if (File.Exists(journal)) throw WorkspaceError.UnsafeFile($"上次操作仍待回復：{journal}");
        var files = paths.Select(path => (Path: path, Before: ExistingFile(before, path), After: ExistingFile(after, path)))
            .Where(change => !WorkspaceStaging.EqualFiles(change.Before, change.After)).ToArray();
        var conflicts = files.Where(change =>
            !WorkspaceStaging.EqualFiles(ExistingFile(target, change.Path), change.Before))
            .Select(change => change.Path).ToArray();
        if (conflicts.Length > 0) throw WorkspaceError.Conflict(conflicts);

        using (var output = new FileStream(journal, FileMode.CreateNew, FileAccess.Write, FileShare.None))
        {
            System.Text.Json.JsonSerializer.Serialize(output, new { target, before, after, paths });
            output.Flush(flushToDisk: true);
        }
        var applied = 0;
        try
        {
            foreach (var change in files)
            {
                Replace(target, change.Path, change.Before, change.After);
                applied++;
            }
            commit?.Invoke();
        }
        catch (Exception error)
        {
            try
            {
                for (var i = applied - 1; i >= 0; i--)
                {
                    var change = files[i];
                    Replace(target, change.Path, change.After, change.Before);
                }
            }
            catch (Exception rollbackError)
            {
                throw new IOException($"寫入中斷且未能完整復原。已保留紀錄：{journal}",
                    new AggregateException(error, rollbackError));
            }
            File.Delete(journal);
            throw;
        }
        File.Delete(journal);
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
            File.Move(temporary, destination, overwrite: expected is not null);
        }
        finally
        {
            if (File.Exists(temporary)) File.Delete(temporary);
        }
    }
}
