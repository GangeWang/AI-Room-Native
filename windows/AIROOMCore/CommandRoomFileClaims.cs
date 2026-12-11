namespace AIROOMCore;

/// <summary>File claims for one checkout, guarded by the room's mutation gate.</summary>
internal sealed class CommandRoomFileClaims
{
    readonly Dictionary<string, Guid> owners = new(StringComparer.OrdinalIgnoreCase);
    readonly Dictionary<string, CommandRoomFileReview> edits = new(StringComparer.OrdinalIgnoreCase);

    public string[] Claim(Guid task, IEnumerable<string> paths, IReadOnlySet<string> pending)
    {
        var normalized = paths.Select(CommandRoomPath.Normalize).Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        if (normalized.Any(path => normalized.Any(other => !path.Equals(other, StringComparison.OrdinalIgnoreCase) && Overlapping(path, other))))
            throw new IOException("同一次申請不能包含互為父子層級的檔案。");
        var conflicts = normalized.Select(path => Conflict(path, task, pending)).Where(item => item is not null).ToArray();
        if (conflicts.Length != 0) throw new IOException("以下路徑無法申請。\n" + string.Join("\n", conflicts));
        foreach (var path in normalized) owners[path] = task;
        return normalized;
    }

    string? Conflict(string path, Guid task, IReadOnlySet<string> pending)
    {
        var existing = owners.FirstOrDefault(pair => Overlapping(pair.Key, path)
            && (pair.Value != task || !pair.Key.Equals(path, StringComparison.OrdinalIgnoreCase)));
        if (existing.Key is not null) return $"{path} ← {existing.Value}";
        return pending.Any(approved => Overlapping(approved, path)) ? $"{path} 等候核准" : null;
    }

    static bool Overlapping(string left, string right) => left.Equals(right, StringComparison.OrdinalIgnoreCase)
        || left.StartsWith(right + "/", StringComparison.OrdinalIgnoreCase)
        || right.StartsWith(left + "/", StringComparison.OrdinalIgnoreCase);

    public string[] Held(Guid task) => owners.Where(item => item.Value == task).Select(item => item.Key).ToArray();
    public string[] Dirty(Guid task) => Held(task).Where(edits.ContainsKey).ToArray();

    public CommandRoomFileReview? Edit(Guid task, string path)
    {
        if (!owners.TryGetValue(path, out var owner) || owner != task)
            throw new IOException("必須先申請這個檔案。");
        return edits.GetValueOrDefault(path);
    }

    public void Set(string path, CommandRoomFileReview review) => edits[path] = review;

    public void Release(string path)
    {
        owners.Remove(path);
        edits.Remove(path);
    }

    public void Release(Guid task)
    {
        foreach (var path in Held(task)) Release(path);
    }
}
