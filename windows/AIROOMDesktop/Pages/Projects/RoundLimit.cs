namespace AIROOM.Desktop.Pages.Projects;

/// Host holds the evidence. Keep the opaque number and the row indices
/// together until the dialog is dismissed, or the project changes.
internal sealed class RoundLimit
{
    public sealed record Panel(string Title, string Message, string Backup, string[] Choices, bool Uncertain,
        string Primary, string? Secondary, string Cancel, bool Conflicted = false, bool? CanUseRound = null)
    {
        // The host omits Secondary if file protections prevent even the
        // baseline update. Show the backup and warning with only Close.
        public bool CancelOnly => Conflicted && string.IsNullOrEmpty(Secondary);
        public string PrimaryLabel => CancelOnly ? "" : Primary;
        public Selection? WholePrimary => Uncertain && !CancelOnly && (!Conflicted || CanUseRound == true)
            ? new(Conflicted ? "useRound" : "keep", []) : null;
        public Selection? WholeSecondary => Uncertain && !string.IsNullOrEmpty(Secondary)
            ? new(Conflicted ? "useProposal" : "withdraw", []) : null;
    }
    public sealed record Prompt(bool Ready, Guid? Number, Panel? Panel);
    public sealed record Selection(string Action, int[] Indices);
    bool active;
    public enum Stage { Checking, Applying }
    Func<Stage?>? visible;
    public Stage? Progress => visible?.Invoke();
    public event Action? ProgressChanged;

    public async Task<bool> Run(Func<bool> current, Func<Task<Prompt?>> query, Func<Panel, Task<Selection?>> choose,
        Func<Guid, Selection, Task<bool>> submit, Func<Guid, Task> cancel, Func<Task<bool>> resume)
    {
        // Use the same page and project check as the dialog. A host refresh
        // must not show an earlier project's progress or block this request.
        async Task<T> Track<T>(Stage stage, Func<Task<T>> operation)
        {
            visible = () => current() ? stage : null;
            try
            {
                ProgressChanged?.Invoke();
                return await operation();
            }
            finally
            {
                visible = null;
                ProgressChanged?.Invoke();
            }
        }

        if (active || !current()) return false;
        active = true;
        try
        {
            while (current())
            {
                var reply = await Track(Stage.Checking, query);
                if (reply is { Ready: true, Number: null, Panel: null }) return current() && await resume();
                if (reply is not { Ready: false, Number: Guid number } || number == Guid.Empty) return false;
                bool sent = false;
                try
                {
                    if (!current() || reply.Panel is not { Choices.Length: > 0 } panel) return false;
                    if (panel.Conflicted && !panel.Uncertain) return false;
                    var answer = await choose(panel);
                    if (answer == null || !current()) return false;
                    if (panel.Uncertain)
                    {
                        if (answer.Indices.Length != 0 || string.IsNullOrEmpty(answer.Action) ||
                            (answer.Action != panel.WholePrimary?.Action && answer.Action != panel.WholeSecondary?.Action)) return false;
                    }
                    else if (answer.Action != "reduce" || answer.Indices.Length == 0 ||
                        answer.Indices.Any(i => i < 0 || i >= panel.Choices.Length) ||
                        answer.Indices.Distinct().Count() != answer.Indices.Length) return false;
                    sent = true;
                    if (!await Track(Stage.Applying, () => submit(number, answer))) return false;
                }
                finally { if (!sent) await cancel(number); }
            }
            return false;
        }
        finally { active = false; }
    }
}
