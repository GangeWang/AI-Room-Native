namespace AIROOM.Desktop.Controls;

/// <summary>Only the host chooses which paths need protection. The UI can return one ticket or cancel.</summary>
internal sealed record WriteSelection(Guid Number, IReadOnlyList<KeptOriginal> Kept, IReadOnlyList<PendingWrite> Remaining)
{
    internal sealed record Reply(bool Applied, string? Notice, WriteSelection? Question);

    public static async Task<Reply?> Run(Func<bool> current, Func<Guid?, Task<Reply?>> write, Func<WriteSelection, Task<bool>> ask)
    {
        if (!current()) return null;
        var result = await write(null);
        if (result is { Applied: true, Question: null }) return result;
        if (result is not { Applied: false, Question: { } question } || !question.IsValid || !current()) return null;
        if (!await ask(question) || !current()) return null;
        var confirmed = await write(question.Number);
        return confirmed is { Applied: true, Question: null } ? confirmed : null;
    }

    bool IsValid => Number != Guid.Empty && Kept is { Count: > 0 }
        && Kept.All(file => file is not null && !string.IsNullOrWhiteSpace(file.Path) && !string.IsNullOrWhiteSpace(file.Reason))
        && Remaining is not null && Remaining.All(file => file is not null && !string.IsNullOrWhiteSpace(file.Path)
            && file.Kind is "added" or "modified" or "deleted");

    public string Action => Remaining.Count > 0
        ? T.Of("跳過並寫入其餘項目", "Skip and write the rest")
        : T.Of("保留原檔並略過刪除", "Keep originals and skip deletion");

    // Only the text shown in the confirmation uses Windows separators.
    static string Native(string path) => path.Replace('/', '\\');
    public string KeptText => string.Join("\n\n", Kept.Select(item => $"{Native(item.Path)}\n{item.Reason}"));
    public string RemainingText(Func<PendingWrite, string> label) =>
        string.Join("\n", Remaining.Select(item => $"{label(item)}　{Native(item.Path)}"));
}

internal sealed record KeptOriginal(string Path, string Reason);
internal sealed record PendingWrite(string Path, string Kind);
