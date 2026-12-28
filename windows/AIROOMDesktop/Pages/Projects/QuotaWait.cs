namespace AIROOM.Desktop.Pages.Projects;

public sealed record WritingOffer(Guid Wait, Guid Round, string Step, string Kind, IReadOnlyList<string> Candidates);
public sealed record TaskOffer(Guid Ticket, IReadOnlyList<string> Candidates);

public sealed record QuotaWait(string Agent, string Name, bool IsReady, string StoppedAt, DateTimeOffset? ResetAt, string Message,
    bool CanHandOver, bool IsChecking, WritingOffer? Writing = null, TaskOffer? Handoff = null)
{
    internal sealed record Assignment(Guid Project, string From, string To, Guid Ticket);

    // Bind each button to the project and ticket it displayed. An update to the
    // same member's quota can replace the tasks without changing the names.
    internal IReadOnlyList<Assignment> Assignments(Guid? project)
    {
        if (project is not Guid id || id == Guid.Empty || !CanHandOver || Writing is not null ||
            Handoff is not { Candidates.Count: > 0 } offer || offer.Ticket == Guid.Empty) return [];
        return [.. offer.Candidates.Select(to => new Assignment(id, Agent, to, offer.Ticket))];
    }
}
