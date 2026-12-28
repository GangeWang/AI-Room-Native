using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>The same revision actions belong to the plan opinion or to the waiting round's note.
/// Starting as planned and requesting a change share one outstanding operation.</summary>
public sealed partial class PendingRevision : UserControl
{
    readonly PlanRequest request = new();
    ProjectState state = null!;
    ProjectDraft draft = null!;
    ProjectDraft? firstNote;
    Action refresh = null!;
    bool round;

    public PendingRevision() => InitializeComponent();

    internal void Open(ProjectState project, ProjectDraft editor, Action update, ProjectDraft? planNote = null)
    {
        (state, draft, firstNote, refresh) = (project, editor, planNote, update);
        round = planNote is null;
        firstNote?.WatchComposition(refresh);
        draft.WatchComposition(refresh);
        draft.Changed += refresh;
        Heading.Text = T.Of("上次的修改要求還沒完成", "The last plan change is unfinished");
        Retry.Content = T.Of("重試上次修改", "Retry change");
        Restore.Content = T.Of("放回輸入欄", "Edit request");
        Occupied.Text = T.Of("輸入欄已有草稿。清空後才能重試或放回上次的要求。",
            "There is a draft in the field. Clear it to retry or edit the previous request.");
        var prefix = round ? "ProjectRound" : "ProjectPlan";
        AutomationProperties.SetLabeledBy(Original, Heading);
        AutomationProperties.SetAutomationId(Original, prefix + "PendingChange");
        AutomationProperties.SetAutomationId(Retry, prefix + "RetryChange");
        AutomationProperties.SetAutomationId(Restore, prefix + "EditChange");
        AutomationProperties.SetName(Retry, Retry.Content.ToString()!);
        AutomationProperties.SetName(Restore, round
            ? T.Of("放回輸入欄，編輯本輪附言", "Edit request in the round note")
            : T.Of("放回輸入欄，編輯方案意見", "Edit request in the plan feedback field"));
    }

    PlanRequest.Target? Current()
    {
        if (state.Project is not { } project || state.IsRunning || state.WriteRecovery is not null) return null;
        int? version = project.Step switch
        {
            "plan" when !round => state.Plan?.Version,
            "executing" when round && state.Round is { IsPending: true } next => next.Number,
            _ => null,
        };
        return version is { } number ? new(project.Id, project.Segment, number, project.Calls, project.PendingPlanChange) : null;
    }

    PlanRequest.Input Read(ProjectDraft source) => new(Current(), source.LiveEdit,
        state.HasCurrentView && state.CanRun && state.CanEdit && !state.IsBusy,
        draft.IsComposing || firstNote?.IsComposing == true);

    internal void Show()
    {
        var target = Current();
        request.Show(target);
        var text = target?.Pending ?? "";
        Visibility = text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (Original.Text != text) Original.Text = text;
    }

    internal void Update()
    {
        var input = Read(draft);
        Retry.IsEnabled = Restore.IsEnabled = request.Offer(input) is not null;
        Occupied.Visibility = input.Draft?.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    internal bool Ready(ProjectDraft source) => request.Ready(Read(source));

    internal async Task Submit(ProjectDraft source, Func<PlanRequest.Submission, Task<bool>> send)
    {
        var input = Read(source);
        if (await request.Send(input, retry: false, send, refresh)) source.ClearIfUnchanged(input.Draft);
    }

    async void OnRetry(object sender, RoutedEventArgs args)
    {
        if (!IsLoaded || !Retry.IsEnabled) return;
        await request.Send(Read(draft), retry: true, call => state.Station.Do("projects.retryPlanChange", call), refresh);
    }

    void OnRestore(object sender, RoutedEventArgs args)
    {
        if (!IsLoaded || !Restore.IsEnabled) return;
        var input = Read(draft);
        if (request.Offer(input) is { } original && input.Draft is { } edit && draft.Restore(edit, original)) refresh();
    }
}
