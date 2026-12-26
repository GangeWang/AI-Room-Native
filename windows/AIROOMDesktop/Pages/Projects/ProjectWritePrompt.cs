namespace AIROOM.Desktop.Pages.Projects;

/// <summary>Only this prompt can answer its dialog. The host retains the actual
/// journal, revision and snapshots, and makes the final decision.</summary>
internal sealed record ProjectWritePrompt(Guid Project, Guid Ticket, bool Checking, int? Number, string? Journal,
    IReadOnlyList<string> Paths, bool CanRecover, bool CanFinishManually, bool CleanupOnly, string? Problem)
{
    internal sealed record Decision(Guid Project, Guid Ticket, bool Confirmed);

    public bool Allows(Guid? project, bool canRun, bool busy, bool manual) =>
        project == Project && Project != Guid.Empty && Ticket != Guid.Empty && canRun && !busy
        && !Checking && !string.IsNullOrWhiteSpace(Journal) && (manual ? CanFinishManually : CanRecover);

    public Decision? Confirm(ProjectWritePrompt? current, Guid? project, bool canRun, bool busy, bool manual, bool accepted) =>
        accepted && ReferenceEquals(this, current) && Allows(project, canRun, busy, manual)
            ? new(Project, Ticket, true) : null;
}
