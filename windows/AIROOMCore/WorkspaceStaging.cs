using System.Text;

namespace AIROOMCore;

public sealed class WorkspaceError : Exception
{
    // A comparison can outlive the selected language. Keep the original Message
    // for existing callers and the English reason with exactly the same paths.
    readonly string english;
    WorkspaceError(string message, string english) : base(message) => this.english = english;

    public string Describe(InterfaceLanguage language) => language == InterfaceLanguage.English ? english : Message;

    // These are explanations, not filenames. Do not translate a path supplied by the user.
    internal static WorkspaceError OverlappingProject => new("不允許符號連結、特殊檔案或不安全路徑：專案與工作副本存放位置不能互相包含",
        "The project folder and task copy storage cannot contain each other.");
    internal static WorkspaceError ExistingCopy => new("不允許符號連結、特殊檔案或不安全路徑：已有同一工作區，拒絕覆寫",
        "A workspace already exists. It was not overwritten.");
    internal static WorkspaceError OverlappingSource => new("不允許符號連結、特殊檔案或不安全路徑：來源與工作副本路徑互相包含",
        "The original folder and task copy storage cannot contain each other.");

    public static WorkspaceError UnsafeFile(string name) =>
        new($"不允許符號連結、特殊檔案或不安全路徑：{name}", $"Links, special files and unsafe paths are not allowed: {name}");
    public static WorkspaceError ExceedsLimit(string name) =>
        new($"專案超出安全複製限制：{name}", $"Project exceeds the copy limit: {name}");
    public static WorkspaceError Missing(string name) =>
        new($"找不到工作區：{name}", $"Workspace not found: {name}");
    public static WorkspaceError Conflict(IReadOnlyList<string> files)
    {
        var paths = string.Join(", ", files);
        return new($"原資料夾已有異動，未寫入：{paths}", $"The original folder has changed. No files were written: {paths}");
    }
    public static WorkspaceError InvalidPhase => new("目前狀態不允許此操作", "This action is unavailable at the current stage.");
}

public enum ChangeKind
{
    Added,
    Modified,
    Deleted,
}

public sealed record FileChange(string Path, ChangeKind Kind);

/// <summary>
/// A copy-on-write *workflow* layer, not an OS sandbox. Vendor CLIs can access
/// other paths with the user's privileges. Never use it as a security boundary
/// for untrusted prompts.
/// </summary>
public sealed class WorkspaceStaging
{
    const int DefaultMaximumFiles = 2000;
    const long DefaultMaximumBytes = 256 * 1024 * 1024;

    public string Storage { get; }
    public int MaximumFiles { get; }
    public long MaximumBytes { get; }

    public WorkspaceStaging(string storage, int maximumFiles = DefaultMaximumFiles, long maximumBytes = DefaultMaximumBytes)
    {
        Storage = Path.GetFullPath(storage);
        MaximumFiles = maximumFiles;
        MaximumBytes = maximumBytes;
        Directory.CreateDirectory(Storage);
    }

    public string StageDirectory(Guid id) => Path.Combine(Storage, id.ToString("D"));
    public string WorkingDirectory(Guid id) => Path.Combine(StageDirectory(id), "work");
    public string BaselineDirectory(Guid id) => Path.Combine(StageDirectory(id), "baseline");

    internal string CheckRecovery(Guid id, bool requireClean = false) =>
        WorkspaceRecovery.CheckStage(StageDirectory(id), requireClean);

    /// <summary>
    /// Rejects links before copying, so copying cannot dereference a link
    /// outside the project. Returns relativePath → absolute path.
    /// </summary>
    Dictionary<string, string> Inventory(string directory, bool ignoreSensitive = false)
    {
        var files = new Dictionary<string, string>(StringComparer.Ordinal);
        long total = 0;
        var root = Path.GetFullPath(directory);
        var queue = new Queue<string>();
        queue.Enqueue(root);
        while (queue.Count > 0)
        {
            var next = queue.Dequeue();
            foreach (var entry in Directory.EnumerateFileSystemEntries(next))
            {
                var full = Path.GetFullPath(entry);
                if (!full.StartsWith(root + Path.DirectorySeparatorChar, StringComparison.Ordinal)
                    && !string.Equals(full, root, StringComparison.Ordinal))
                {
                    throw WorkspaceError.UnsafeFile(full);
                }
                var relative = full[(root.Length + 1)..];
                // Sensitive files are never copied into a CLI-accessible work directory.
                // A newly created sensitive file in a working copy is a hard error, not
                // silently omitted from the review or accepted on writeback.
                if (PrivacyGuard.BlockedRelativePath(relative))
                {
                    if (ignoreSensitive) continue;
                    throw NativeCLIError.BlockedFile(relative);
                }
                var info = new FileInfo(entry);
                if (info.Attributes.HasFlag(FileAttributes.ReparsePoint)) throw WorkspaceError.UnsafeFile(relative);
                if (info.Attributes.HasFlag(FileAttributes.Directory))
                {
                    queue.Enqueue(full);
                    continue;
                }
                if (PrivacyGuard.UnsafeContent(full, info.Length))
                {
                    if (ignoreSensitive) continue;
                    throw NativeCLIError.BlockedFile(relative);
                }
                total += info.Length;
                files[relative] = full;
                if (files.Count > MaximumFiles || total > MaximumBytes) throw WorkspaceError.ExceedsLimit(relative);
            }
        }
        return files;
    }

    static void RequireDirectory(string directory)
    {
        var info = new DirectoryInfo(directory);
        if (!info.Exists) throw WorkspaceError.Missing(directory);
        if (info.Attributes.HasFlag(FileAttributes.ReparsePoint)) throw WorkspaceError.UnsafeFile(directory);
    }

    /// <summary>Creates a stage with a verified baseline and an editable work copy.</summary>
    public string Prepare(Guid id, string source)
    {
        var folder = Path.GetFullPath(source);
        if (SameOrNested(folder, Storage) || SameOrNested(Storage, folder))
        {
            throw WorkspaceError.OverlappingProject;
        }
        RequireDirectory(folder);
        var approved = Inventory(folder, ignoreSensitive: true);
        var stage = StageDirectory(id);
        if (Directory.Exists(stage)) throw WorkspaceError.ExistingCopy;
        var baseline = BaselineDirectory(id);
        var work = WorkingDirectory(id);
        try
        {
            Directory.CreateDirectory(baseline);
            Directory.CreateDirectory(work);
            // Never copy the source root blindly: it would bring .env, credentials,
            // cloud profiles and hidden VCS internals along as well.
            foreach (var relative in approved.Keys.Order())
            {
                var sourceFile = approved[relative];
                foreach (var destinationRoot in new[] { baseline, work })
                {
                    var destination = Path.Combine(destinationRoot, relative);
                    Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
                    File.Copy(sourceFile, destination, overwrite: false);
                }
            }
        }
        catch
        {
            try { WorkspaceCleanup.DeleteDirectory(stage); } catch { /* best effort */ }
            throw;
        }
        return work;
    }

    static bool SameOrNested(string inner, string outer) =>
        inner.StartsWith(outer + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)
        || string.Equals(inner, outer, StringComparison.OrdinalIgnoreCase);

    static bool EqualFiles(string a, string b)
    {
        using var left = new FileStream(a, FileMode.Open, FileAccess.Read, FileShare.Read, 65536);
        using var right = new FileStream(b, FileMode.Open, FileAccess.Read, FileShare.Read, 65536);
        if (left.Length != right.Length) return false;
        Span<byte> leftBuffer = stackalloc byte[65536];
        Span<byte> rightBuffer = stackalloc byte[65536];
        while (true)
        {
            var leftRead = left.Read(leftBuffer);
            var rightRead = right.Read(rightBuffer);
            if (leftRead != rightRead) return false;
            if (leftRead == 0) return true;
            if (!leftBuffer[..leftRead].SequenceEqual(rightBuffer[..rightRead])) return false;
        }
    }

    /// <summary>Added / modified / deleted paths between the baseline and the work copy.</summary>
    public List<FileChange> Changes(Guid id)
    {
        var baseline = BaselineDirectory(id);
        var work = WorkingDirectory(id);
        RequireDirectory(baseline);
        RequireDirectory(work);
        var before = Inventory(baseline);
        var after = Inventory(work);
        var changes = new List<FileChange>();
        foreach (var path in before.Keys.Union(after.Keys).Order())
        {
            if (!before.TryGetValue(path, out var oldFile)) changes.Add(new FileChange(path, ChangeKind.Added));
            else if (!after.TryGetValue(path, out var newFile)) changes.Add(new FileChange(path, ChangeKind.Deleted));
            else if (!EqualFiles(oldFile, newFile)) changes.Add(new FileChange(path, ChangeKind.Modified));
        }
        return changes;
    }

    /// <summary>Human-readable preview only. Binary files are identified but not emitted.</summary>
    public (string Before, string After) Preview(Guid id, string path, int limit = 12_000)
    {
        var changes = Changes(id);
        if (PrivacyGuard.BlockedRelativePath(path) || !changes.Any(change => change.Path == path))
        {
            throw WorkspaceError.UnsafeFile(path);
        }
        string Read(string root)
        {
            var url = Path.Combine(root, path);
            // A missing side means the file was added (no "before") or deleted (no "after").
            if (!File.Exists(url)) return "（這一側沒有這個檔案：新增或已刪除）";
            try
            {
                var data = File.ReadAllBytes(url);
                if (data.Length > limit || data.Contains((byte)0)) return "（二進位或內容過長，不顯示）";
                return PrivacyGuard.Redact(Encoding.UTF8.GetString(data));
            }
            catch
            {
                return "（二進位或內容過長，不顯示）";
            }
        }
        return (Read(BaselineDirectory(id)), Read(WorkingDirectory(id)));
    }

    /// <summary>
    /// Refuses every changed path if the original differs from the preserved
    /// baseline. Applies a verified, user-approved changeset. On error, restores
    /// pre-apply files.
    /// </summary>
    public List<FileChange> Apply(Guid id, string original) => Apply(id, original, null);

    internal List<FileChange> Apply(Guid id, string original, Action<string, List<FileChange>>? publish)
    {
        var folder = Path.GetFullPath(original);
        RequireDirectory(folder);
        if (SameOrNested(folder, Storage) || SameOrNested(Storage, folder))
        {
            throw WorkspaceError.OverlappingSource;
        }
        var rollback = CheckRecovery(id, requireClean: true);
        var changed = Changes(id);
        if (changed.Count == 0) return changed;
        var initial = Inventory(BaselineDirectory(id));
        var current = Inventory(folder, ignoreSensitive: true);
        var modified = changed.Select(change => change.Path).ToList();
        var conflicts = modified.Where(path =>
        {
            // A directory at an expected file path must never be replaced/deleted.
            var target = Path.Combine(folder, path);
            if (Directory.Exists(target)) return true;
            switch ((initial.ContainsKey(path), current.ContainsKey(path)))
            {
                // An omitted original or a case-only alias can exist outside both inventories.
                case (false, false): return File.Exists(target);
                case (true, true): return !EqualFiles(initial[path], current[path]);
                default: return true;
            }
        }).ToList();
        if (conflicts.Count > 0) throw WorkspaceError.Conflict(conflicts);

        // Capture each changed file before writing, to permit rollback on I/O errors.
        var batch = WorkspaceBackup.Begin(rollback);
        var undo = new Stack<Action>();
        var keepRollback = false;
        try
        {
            foreach (var path in modified.Where(current.ContainsKey))
            {
                var destination = Path.Combine(rollback, path);
                Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
                File.Copy(Path.Combine(folder, path), destination, overwrite: false);
            }
            foreach (var change in changed)
            {
                var path = change.Path;
                var destination = Path.Combine(folder, path);
                // An addition never owns an existing name, even if it appeared after preflight.
                if (change.Kind != ChangeKind.Added)
                {
                    File.Delete(destination);
                    undo.Push(() =>
                    {
                        RequireParents(folder, path);
                        File.Copy(Path.Combine(rollback, path), destination, overwrite: false);
                    });
                }
                if (change.Kind != ChangeKind.Deleted)
                {
                    var source = Path.Combine(WorkingDirectory(id), path);
                    RequireParents(folder, path, undo);
                    File.Copy(source, destination, overwrite: false);
                    // Only a completed exclusive copy belongs to this batch.
                    undo.Push(() =>
                    {
                        RequireParents(folder, path);
                        if (!File.Exists(destination)) return;
                        if (!EqualFiles(destination, source)) throw WorkspaceError.Conflict([path]);
                        WorkspaceCleanup.DeleteFile(destination);
                    });
                }
            }
            // Only a successful batch may replace the desk's previous undo material.
            publish?.Invoke(rollback, changed);
        }
        catch (Exception failure)
        {
            var errors = new List<Exception> { failure };
            while (undo.TryPop(out var revert))
            {
                try { revert(); }
                catch (Exception restoreError) { errors.Add(restoreError); }
            }
            if (errors.Count > 1)
            {
                keepRollback = true;
                throw new WorkspaceRecoveryException(rollback, new AggregateException(errors));
            }
            throw;
        }
        finally
        {
            if (!keepRollback) batch.Finish();
        }
        return changed;
    }

    // Register each newly created parent between the original's removal and its children's
    // copies. Rollback then unlinks our files, removes only empty new folders, and restores
    // the original file. Never enumerate or recursively delete an owner's directory.
    static void RequireParents(string root, string relative, Stack<Action>? undo = null)
    {
        var parent = Path.GetDirectoryName(relative);
        if (string.IsNullOrEmpty(parent)) return;
        var current = root;
        foreach (var component in parent.Split(Path.DirectorySeparatorChar))
        {
            var folder = Path.Combine(current, component);
            if (undo is not null && !Directory.Exists(folder))
            {
                Directory.CreateDirectory(folder);
                undo.Push(() =>
                {
                    RequireParents(root, Path.GetRelativePath(root, folder));
                    if (!Directory.Exists(folder)) return;
                    RequireDirectory(folder);
                    Directory.Delete(folder, recursive: false);
                });
            }
            RequireDirectory(folder);
            current = folder;
        }
    }

    /// <summary>After a write-back, the written state becomes the new baseline.</summary>
    public void Rebaseline(Guid id)
    {
        using var update = new DeskSnapshotUpdate();
        PrepareBaseline(id, update);
        update.Commit();
    }

    internal void PrepareBaseline(Guid id, DeskSnapshotUpdate update)
    {
        var work = WorkingDirectory(id);
        RequireDirectory(work);
        _ = Inventory(work); // refuse links / sensitive files before copying
        CopyDirectory(work, update.PrepareFolder(BaselineDirectory(id)));
    }

    public void Discard(Guid id)
    {
        var directory = StageDirectory(id);
        if (!string.Equals(Path.GetDirectoryName(Path.GetFullPath(directory)), Storage, StringComparison.OrdinalIgnoreCase))
        {
            throw WorkspaceError.UnsafeFile(directory);
        }
        CheckRecovery(id, requireClean: true);
        if (Directory.Exists(directory)) WorkspaceCleanup.DeleteDirectory(directory);
    }

    static void CopyDirectory(string source, string destination)
    {
        Directory.CreateDirectory(destination);
        foreach (var directory in Directory.EnumerateDirectories(source, "*", SearchOption.AllDirectories))
        {
            var relative = Path.GetRelativePath(source, directory);
            Directory.CreateDirectory(Path.Combine(destination, relative));
        }
        foreach (var file in Directory.EnumerateFiles(source, "*", SearchOption.AllDirectories))
        {
            var relative = Path.GetRelativePath(source, file);
            File.Copy(file, Path.Combine(destination, relative), overwrite: false);
        }
    }
}
