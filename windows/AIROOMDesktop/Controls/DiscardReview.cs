namespace AIROOM.Desktop.Controls;

/// <summary>A refused copy may offer a single, separate irreversible action.</summary>
internal sealed record DiscardReview(Guid Number, string Message)
{
    internal sealed record Reply(bool Discarded, string? Notice, DiscardReview? Question);

    public string Warning => Message + "\n\n" + T.Of(
        "要永久刪除這份工作副本及其中所有檔案嗎？刪除後無法還原。原資料夾不受影響。",
        "Permanently delete this task copy and all its files? This cannot be undone. The original folder is untouched.");

    public static async Task<Reply?> Run(Func<bool> current, Func<Guid?, bool?, Task<Reply?>> submit,
        Func<DiscardReview, Task<bool>> confirm)
    {
        if (!current()) return null;
        var first = await submit(null, null);
        if (first is { Discarded: true, Question: null }) return first;
        if (first is not { Discarded: false, Question: { } question }
            || question.Number == Guid.Empty || string.IsNullOrWhiteSpace(question.Message)) return null;
        bool erase = current() && await confirm(question) && current();
        var reply = await submit(question.Number, erase);
        return erase && reply is { Discarded: true, Question: null } ? reply : null;
    }
}
