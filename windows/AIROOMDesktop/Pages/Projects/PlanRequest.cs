namespace AIROOM.Desktop.Pages.Projects;

/// <summary>The plan or waiting round the owner saw. The host decides whether the complete
/// request is acceptable. Do not trim a retry or cut a draft to a UTF-16 length.</summary>
internal sealed class PlanRequest
{
    internal sealed record Target(Guid Project, int Segment, int Version, int Calls, string? Pending);
    internal readonly record struct Input(Target? Current, ProjectDraftBook.Edit? Draft, bool Writable, bool Composing);
    internal sealed record Submission(Guid Project, string Note);
    Target? shown;
    bool sending;
    bool accepted;

    public void Show(Target? target)
    {
        if (shown == target) return;
        shown = target;
        accepted = false;
    }

    public bool Ready(Input input) => !accepted && !sending && input.Writable && !input.Composing
        && shown is not null && shown == input.Current && shown.Project != Guid.Empty && shown.Project == input.Draft?.Project;

    // Whitespace belongs to the owner too. It is never an empty box for the purposes of restoring a request.
    public string? Offer(Input input) =>
        Ready(input) && input.Draft?.Text.Length == 0 && shown?.Pending is { Length: > 0 } note ? note : null;

    public async Task<bool> Send(Input input, bool retry, Func<Submission, Task<bool>> submit, Action refresh)
    {
        if (!Ready(input)) return false;
        var target = shown!;
        var text = retry ? Offer(input) : input.Draft!.Note;
        if (text is null) return false;
        sending = true;
        try
        {
            refresh();
            var result = await submit(new(target.Project, text));
            // A successful reply can arrive before the next observation. Do not send it twice.
            if (result && ReferenceEquals(shown, target)) accepted = true;
            return result;
        }
        finally
        {
            sending = false;
            refresh();
        }
    }
}
