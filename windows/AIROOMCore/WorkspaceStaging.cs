using System.Text;

namespace AIROOMCore;

public sealed class WorkspaceError : Exception
{
    WorkspaceError(string message) : base(message) { }

    public static WorkspaceError UnsafeFile(string name) =>
        new($"不允許符號連結、特殊檔案或不安全路徑：{name}");
    public static WorkspaceError ExceedsLimit(string name) =>
        new($"專案超出安全複製限制：{name}");
    public static WorkspaceError Missing(string name) =>
        new($"找不到工作區：{name}");
    public static WorkspaceError Conflict(IReadOnlyList<string> files) =>
        new($"原資料夾已有異動，未寫入：{string.Join(", ", files)}");
    public static WorkspaceError InvalidPhase => new("目前狀態不允許此操作");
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
    static readonly HashSet<string> GeneratedNames = new(StringComparer.OrdinalIgnoreCase)
    {
        ".build", "DerivedData", ".gradle", ".next", ".nuxt", ".turbo", ".parcel-cache", ".vs", ".DS_Store",
    };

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

    /// <summary>
    /// Rejects links before copying, so copying cannot dereference a link
    /// outside the project. Returns relativePath → absolute path.
    /// </summary>
    Dictionary<string, string> Inventory(string directory, bool ignoreSensitive = false,
        CancellationToken cancellation = default, List<string>? withheld = null)
    {
        var files = new Dictionary<string, string>(StringComparer.Ordinal);
        long total = 0;
        var root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(directory));
        var prefix = Path.EndsInDirectorySeparator(root) ? root : root + Path.DirectorySeparatorChar;
        var queue = new Queue<string>();
        queue.Enqueue(root);
        while (queue.Count > 0)
        {
            var next = queue.Dequeue();
            foreach (var entry in Directory.EnumerateFileSystemEntries(next))
            {
                cancellation.ThrowIfCancellationRequested();
                var full = Path.GetFullPath(entry);
                if (!full.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
                {
                    throw WorkspaceError.UnsafeFile(full);
                }
                var relative = full[prefix.Length..];
                // Sensitive files are never copied into a CLI-accessible work directory.
                // A newly created sensitive file in a working copy is a hard error, not
                // silently omitted from the review or accepted on writeback.
                if (PrivacyGuard.BlockedRelativePath(relative))
                {
                    if (ignoreSensitive)
                    {
                        if (!string.Equals(Path.GetFileName(entry), ".git", StringComparison.OrdinalIgnoreCase))
                            withheld?.Add(relative);
                        continue;
                    }
                    throw new NativeCLIError($"禁止存取機密檔案：{relative} / Sensitive path blocked");
                }
                if (GeneratedNames.Contains(Path.GetFileName(entry))) continue;
                var info = new FileInfo(entry);
                if (info.Attributes.HasFlag(FileAttributes.ReparsePoint)) throw WorkspaceError.UnsafeFile(relative);
                if (info.Attributes.HasFlag(FileAttributes.Directory))
                {
                    queue.Enqueue(full);
                    continue;
                }
                if (PrivacyGuard.UnsafeContent(full, info.Length))
                {
                    if (ignoreSensitive)
                    {
                        withheld?.Add(relative);
                        continue;
                    }
                    throw new NativeCLIError($"禁止存取機密檔案：{relative} / Sensitive path blocked");
                }
                total += info.Length;
                files[relative] = full;
                if (files.Count > MaximumFiles || total > MaximumBytes) throw WorkspaceError.ExceedsLimit(relative);
            }
        }
        return files;
    }

    static void RequireDirectory(string directory) => WorkspaceFileTransaction.RequirePlainDirectory(directory);

    string WithheldList(Guid id) => Path.Combine(StageDirectory(id), "withheld.json");

    public IReadOnlyList<string> Withheld(Guid id)
    {
        try { return CoreJson.Deserialize<List<string>>(File.ReadAllText(WithheldList(id))); }
        catch (FileNotFoundException) { return []; }
        catch (DirectoryNotFoundException) { return []; }
    }

    /// <summary>Creates a stage with a verified baseline and an editable work copy.</summary>
    public string Prepare(Guid id, string source, CancellationToken cancellation = default) =>
        Prepare(id, source, keepBaseline: true, cancellation);

    internal string PrepareTemporary(Guid id, string source, CancellationToken cancellation, List<string>? report = null) =>
        Prepare(id, source, keepBaseline: false, cancellation, report);

    string Prepare(Guid id, string source, bool keepBaseline, CancellationToken cancellation, List<string>? report = null)
    {
        cancellation.ThrowIfCancellationRequested();
        var folder = Path.TrimEndingDirectorySeparator(Path.GetFullPath(source));
        if (SameOrNested(folder, Storage) || SameOrNested(Storage, folder))
        {
            throw WorkspaceError.UnsafeFile("專案與工作副本存放位置不能互相包含");
        }
        RequireDirectory(folder);
        var withheld = keepBaseline ? new List<string>() : report;
        var approved = Inventory(folder, ignoreSensitive: true, cancellation, withheld);
        var stage = StageDirectory(id);
        if (Directory.Exists(stage)) throw WorkspaceError.UnsafeFile("已有同一工作區，拒絕覆寫");
        var baseline = BaselineDirectory(id);
        var work = WorkingDirectory(id);
        try
        {
            Directory.CreateDirectory(work);
            if (keepBaseline) Directory.CreateDirectory(baseline);
            var destinations = keepBaseline ? new[] { baseline, work } : new[] { work };
            // Never copy the source root blindly: it would bring .env, credentials,
            // cloud profiles and hidden VCS internals along as well.
            foreach (var relative in approved.Keys.Order())
            {
                cancellation.ThrowIfCancellationRequested();
                var sourceFile = approved[relative];
                _ = WorkspaceFileTransaction.ExistingFile(folder, relative) ?? throw WorkspaceError.Missing(relative);
                foreach (var destinationRoot in destinations)
                {
                    var destination = Path.Combine(destinationRoot, relative);
                    Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
                    File.Copy(sourceFile, destination, overwrite: false);
                }
            }
            if (keepBaseline && withheld is { Count: > 0 })
            {
                var list = WithheldList(id);
                File.WriteAllText(list + ".tmp", CoreJson.Serialize(withheld));
                File.Move(list + ".tmp", list);
            }
        }
        catch
        {
            try { Directory.Delete(stage, recursive: true); } catch { /* best effort */ }
            throw;
        }
        return work;
    }

    static bool SameOrNested(string inner, string outer) =>
        inner.StartsWith(Path.EndsInDirectorySeparator(outer) ? outer : outer + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)
        || string.Equals(inner, outer, StringComparison.OrdinalIgnoreCase);

    internal static bool EqualFiles(string? a, string? b)
    {
        if (a is null || b is null) return a is null && b is null;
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
    public List<FileChange> Apply(Guid id, string original)
    {
        var folder = WriteBackTarget(id, original);
        var changed = Changes(id);
        WorkspaceFileTransaction.Apply(folder, BaselineDirectory(id), WorkingDirectory(id),
            changed.Select(change => change.Path).ToList(), Path.Combine(StageDirectory(id), "write-back.json"));
        return changed;
    }

    internal string WriteBackTarget(Guid id, string original)
    {
        var folder = Path.GetFullPath(original);
        RequireDirectory(folder);
        if (SameOrNested(folder, Storage) || SameOrNested(Storage, folder))
        {
            throw WorkspaceError.UnsafeFile("來源與工作副本路徑互相包含");
        }
        var stage = StageDirectory(id);
        if (Directory.Exists(Path.Combine(stage, "rollback")))
            throw WorkspaceError.UnsafeFile($"上次操作仍待回復：{stage}");
        return folder;
    }

    /// <summary>After a write-back, the written state becomes the new baseline.</summary>
    public void Rebaseline(Guid id)
    {
        var baseline = BaselineDirectory(id);
        var work = WorkingDirectory(id);
        RequireDirectory(work);
        var files = Inventory(work);
        var fresh = Path.Combine(StageDirectory(id), "baseline-next");
        var previous = Path.Combine(StageDirectory(id), "baseline-previous");
        if (Directory.Exists(fresh) || Directory.Exists(previous))
            throw WorkspaceError.UnsafeFile("已有待確認的工作副本基準");
        Directory.CreateDirectory(fresh);
        try
        {
            foreach (var (relative, source) in files)
            {
                var destination = Path.Combine(fresh, relative);
                Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
                File.Copy(source, destination, overwrite: false);
            }
            Directory.Move(baseline, previous);
            try { Directory.Move(fresh, baseline); }
            catch
            {
                Directory.Move(previous, baseline);
                throw;
            }
        }
        finally
        {
            if (Directory.Exists(fresh)) Directory.Delete(fresh, recursive: true);
        }
        try { Directory.Delete(previous, recursive: true); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { /* retained for recovery */ }
    }

    public void Discard(Guid id)
    {
        var directory = StageDirectory(id);
        if (!string.Equals(Path.GetDirectoryName(Path.GetFullPath(directory)), Storage, StringComparison.OrdinalIgnoreCase))
        {
            throw WorkspaceError.UnsafeFile(directory);
        }
        if (File.Exists(Path.Combine(directory, "write-back.json")) || Directory.Exists(Path.Combine(directory, "rollback")))
            throw WorkspaceError.UnsafeFile($"上次操作仍待回復：{directory}");
        if (Directory.Exists(directory)) Directory.Delete(directory, recursive: true);
    }

}
