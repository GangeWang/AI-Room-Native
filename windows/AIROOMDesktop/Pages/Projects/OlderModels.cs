using AIROOM.Desktop.Controls;

namespace AIROOM.Desktop.Pages.Projects;

// The records of OlderProjects in AIROOMHostKit.
public sealed record OlderRow(Guid Id, string Title, string Phase);
public sealed record OlderProject(Guid Id, string Title, string Folder, string Phase, string PhaseName, string Task, bool CanEditTask, string Report, string Review,
    IReadOnlyList<ChangedFile> Files, int Count);
public sealed record OlderPerson(string Id, string Name);
public sealed record OlderLine(Guid Id, string Name, string Body);
public sealed record OlderWorkflow(string Step, int StepIndex, IReadOnlyList<OlderPerson> Participants, string? Leader, string Proposal, bool WasRejected,
    IReadOnlyList<OlderLine> Discussion);
public sealed record KeptText(string Text);
