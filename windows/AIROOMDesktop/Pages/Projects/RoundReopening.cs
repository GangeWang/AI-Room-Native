namespace AIROOM.Desktop.Pages.Projects;

/// One question for the whole project view. A cancelled dialog must leave
/// the draft alone, including when the view changes while it is open.
internal sealed class RoundReopening
{
    public sealed record Check(bool Ready, Guid? Number, string? Message);
    public sealed record Answer(Guid Number, string Choice);
    public enum Choice { Cancel, RepeatTasks, UseCurrentFolder }
    bool active;

    public async Task<bool> Run(Func<bool> current, Func<Task<Check?>> check, Func<string, Task<Choice>> ask,
        Func<Answer?, Task<bool>> apply, Func<Guid, Task> cancel)
    {
        if (active || !current()) return false;
        active = true;
        try
        {
            var reply = await check();
            if (reply is { Ready: true, Number: null, Message: null }) return current() && await apply(null);
            if (reply is not { Ready: false, Number: Guid number } || number == Guid.Empty) return false;
            bool sent = false;
            try
            {
                if (!current() || string.IsNullOrWhiteSpace(reply.Message)) return false;
                var choice = (await ask(reply.Message)) switch
                {
                    Choice.RepeatTasks => "repeatTasks",
                    Choice.UseCurrentFolder => "useCurrentFolder",
                    _ => null
                };
                if (choice == null || !current()) return false;
                sent = true;
                return await apply(new(number, choice));
            }
            finally { if (!sent) await cancel(number); }
        }
        finally { active = false; }
    }
}
