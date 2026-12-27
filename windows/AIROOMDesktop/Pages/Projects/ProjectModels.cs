using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;

namespace AIROOM.Desktop.Pages.Projects;

// The records of ProjectsPage and the types beside it in AIROOMHostKit.
public sealed record RunningProject(Guid Id, string Title);
public sealed record ProjectRow(Guid Id, string Title, string Folder, string Step, bool HasPendingWrite = false);
public sealed record InterruptedDeletion(Guid Id, string Title, string? Copies, bool CanDismiss);
public sealed record ProjectMember(MemberLook Look, bool IsBusy, bool IsEnabled);
public sealed record ReviewLevel(string Id, string Title, string Detail);
public sealed record ProjectInfo(Guid Id, string Title, string Folder, string Step, bool IsPaused, bool CanContinue, bool LacksSummary, int Segment, int Calls, string Level, int MaxParallel,
    IReadOnlyList<string> Members, string? PendingPlanChange = null);

public sealed record PlannedTask(string Title, string Member, string Goal, IReadOnlyList<string> Files);
public sealed record PlannedRound(string Title, string Goal, IReadOnlyList<PlannedTask> Tasks);
public sealed record ProjectPlan(int Version, string? Lead, string Objective, string Scope, IReadOnlyList<string> Deliverables, IReadOnlyList<string> Acceptance,
    IReadOnlyList<PlannedRound> Rounds);
public sealed record ProjectRound(int Number, string Title, string Goal, bool IsPending, int Done, int Total);
public sealed record WritingOffer(Guid Wait, Guid Round, string Step, string Kind, IReadOnlyList<string> Candidates);
public sealed record QuotaWait(string Agent, string Name, bool IsReady, string StoppedAt, DateTimeOffset? ResetAt, string Message,
    bool CanHandOver, bool IsChecking, WritingOffer? Writing = null);
public sealed record DisputedPoint(string Id, string Location, string Request, string Reason, string? LeadNote);
public sealed record DisputedTask(Guid Task, string Title, string Author, string? Reviewer, int Waivers, string? Ruling, IReadOnlyList<DisputedPoint> Points, bool HasReport);
public sealed record RoundResult(int Number, string Report, IReadOnlyList<ChangedFile> Files, int Count, bool IsOpen, int RemainingTasks);
public sealed record TaskCardInfo(Guid Id, string Title, string Member, int Column, string Status, string Label, string? Reviewer, int Returns, int Changes, int Waivers,
    bool IsLeadRuling, string? Failure, bool HasReview, IReadOnlyList<string> Files, string Findings, bool HasReport);
public sealed record RoomMessage(string? Member, string Name, string Body, DateTimeOffset CreatedAt, string? State);
public sealed record MemberAnswer(string Text);
public sealed record FileSides(string Before, string After);
public sealed record CreatedProject(Guid Id);

/// <summary>What the page knows about the project it shows. Only parts that changed are read again.</summary>
public sealed class ProjectState(Workstation station)
{
    HostView? displayed;
    internal bool HasCurrentView => station.IsOpen && displayed is { IsCurrent: true, IsGone: false };
    internal void Leave() => displayed = null;
    public Workstation Station => station;
    public bool CanRun { get; private set; }
    public bool CanEdit { get; private set; }
    public bool CanDelete { get; private set; }
    /// <summary>A project is being worked on, this one or another: there is one at a time.</summary>
    public bool IsRunning { get; private set; }
    public RunningProject? Running { get; private set; }
    public bool IsRunningHere => IsRunning && Running is { } current && current.Id == Project?.Id;
    public bool IsTalking { get; private set; }
    public bool IsBusy => IsRunning || IsTalking;
    public int MaxWaivers { get; private set; }
    public IReadOnlyList<ReviewLevel> Levels { get; private set; } = [];
    public IReadOnlyList<string> Steps { get; private set; } = [];
    public IReadOnlyList<ProjectMember> Members { get; private set; } = [];
    public ProjectInfo? Project { get; private set; }
    public string? Activity { get; private set; }
    public ProjectPlan? Plan { get; private set; }
    public ProjectRound? Round { get; private set; }
    public IReadOnlyList<QuotaWait> Waits { get; private set; } = [];
    public IReadOnlyList<DisputedTask> Disputes { get; private set; } = [];
    public RoundResult? Result { get; private set; }
    internal ProjectWritePrompt? WriteRecovery { get; private set; }
    public string? Summary { get; private set; }
    public IReadOnlyList<TaskCardInfo> Tasks { get; private set; } = [];
    public IReadOnlyDictionary<string, string> Answers { get; private set; } = new Dictionary<string, string>();

    /// <summary>Interrupted, and nothing in the round asks for the owner first: going on is the next step.</summary>
    public bool OnlyWaitsForResume => Project is { Step: "executing", CanContinue: true } && Round is { IsPending: false } && Waits.Count == 0
        && Disputes.All(task => task.Ruling is not null) && Tasks.All(task => task.Status != "failed");

    static readonly string[] StepNames = ["discussion", "leader", "plan", "executing", "acceptance", "completed"];
    public int StepIndex => Array.IndexOf(StepNames, Project?.Step);

    public void Read(HostView view, Changes changes)
    {
        displayed = view;
        (CanRun, CanEdit, CanDelete) = (view.Value<bool>("canRun"), view.Value<bool>("canEdit"), view.Value<bool>("canDelete"));
        (IsRunning, IsTalking, MaxWaivers) = (view.Value<bool>("isRunning"), view.Value<bool>("isTalking"), view.Value<int>("maxWaivers"));
        if (changes.Any("runningProject")) Running = view.Value<RunningProject>("runningProject");
        if (changes.Any("levels")) Levels = view.Value<List<ReviewLevel>>("levels") ?? [];
        if (changes.Any("steps")) Steps = view.Value<List<string>>("steps") ?? [];
        if (changes.Any("members")) Members = view.Entries<ProjectMember>("members");
        if (changes.Any("project")) Project = view.Value<ProjectInfo>("project");
        if (changes.Any("activity")) Activity = view.Value<string>("activity");
        if (changes.Any("plan")) Plan = view.Value<ProjectPlan>("plan");
        if (changes.Any("round")) Round = view.Value<ProjectRound>("round");
        if (changes.Any("waits")) Waits = view.Value<List<QuotaWait>>("waits") ?? [];
        if (changes.Any("disputes")) Disputes = view.Value<List<DisputedTask>>("disputes") ?? [];
        if (changes.Any("writeRecovery")) WriteRecovery = view.Value<ProjectWritePrompt>("writeRecovery");
        if (changes.Any("acceptance")) Result = view.Value<RoundResult>("acceptance");
        if (changes.Any("summary")) Summary = view.Value<string>("summary");
        if (changes.Any("tasks")) Tasks = view.Entries<TaskCardInfo>("tasks");
        if (changes.Any("answers")) Answers = view.Entries("answers").ToDictionary(entry => entry.Key, entry => HostView.Read<MemberAnswer>(entry.Value).Text);
    }

    public ProjectMember? Member(string id) => Members.FirstOrDefault(member => member.Look.Id == id);
    public string Name(string id) => Member(id)?.Look.Name ?? id;

    /// <summary>A call about this project. The failure has been shown when it is false.</summary>
    public Task<bool> Do(string call) => Do(call, project => new { project });
    public Task<bool> Do(string call, Func<Guid, object> with) => Project is { } project ? station.Do("projects." + call, with(project.Id)) : Task.FromResult(false);
    public Task<TAnswer?> Ask<TAnswer>(string call, Func<Guid, object> with) =>
        Project is { } project ? station.Ask<TAnswer>("projects." + call, with(project.Id)) : Task.FromResult<TAnswer?>(default);
}
