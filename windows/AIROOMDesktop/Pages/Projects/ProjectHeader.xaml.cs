using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>Which project this is, how far it is, and the switch for the work that is going on.</summary>
public sealed partial class ProjectHeader : UserControl
{
    ProjectState state = null!;

    public ProjectHeader() => InitializeComponent();

    public void Open(ProjectState state)
    {
        this.state = state;
        ResumeButton.Content = T.Of("繼續", "Resume");
        PauseButton.Content = T.Of("暫停", "Pause");
        ToolTipService.SetToolTip(PauseButton, T.Of("做完正在做的任務後，不再派新任務", "Finish the current task, then stop dispatching"));
        StopButton.Content = T.Of("中止", "Stop");
        ShowRunning.Content = T.Of("前往執行中的專案", "View running project");
    }

    public void Show()
    {
        if (state.Project is not { } project) return;
        TitleText.Text = project.Title;
        ToolTipService.SetToolTip(TitleText, project.Title);
        FolderText.Text = SavedText.Native(project.Folder);
        ToolTipService.SetToolTip(FolderText, FolderText.Text);
        CountText.Text = T.Of($"第 {project.Segment} 段 · 呼叫 {project.Calls} 次", $"Segment {project.Segment} · {project.Calls} calls");
        var isExecuting = project.Step == "executing" && state.WriteRecovery is null;
        ResumeButton.Visibility = When(isExecuting && (state.IsRunningHere ? project.IsPaused : project.CanContinue));
        ResumeButton.IsEnabled = state.CanRun && !state.IsBusy;
        ResumeButton.Style = (Style)Application.Current.Resources[state.OnlyWaitsForResume ? "StudioPrimaryButton" : "StudioButton"];
        PauseButton.Visibility = When(isExecuting && !project.IsPaused && state.IsRunningHere);
        StopButton.Visibility = When(state.IsRunningHere);
        OtherProject.Visibility = When(state.IsRunning && state.Running is not null && !state.IsRunningHere);
        if (state.Running is { } running && !state.IsRunningHere)
        {
            RunningText.Text = T.Of($"「{running.Title}」正在執行", $"Running project: {running.Title}");
            ToolTipService.SetToolTip(RunningText, RunningText.Text);
        }
        Steps.Show(state.Steps, state.StepIndex);
        ShowActivity();
    }

    internal void ShowActivity()
    {
        var words = state.Limit.Progress switch
        {
            RoundLimit.Stage.Checking => T.Of("正在檢查本輪副本…", "Checking this round’s files…"),
            RoundLimit.Stage.Applying => T.Of("正在處理本輪副本…", "Updating this round’s files…"),
            _ => state.Activity
        };
        Activity.Visibility = When(words is not null);
        if (words is not null && ActivityText.Text != words) ActivityText.Text = words;
    }

    async void OnResume(object sender, RoutedEventArgs args) => await RoundReopeningDialog.Resume(state, XamlRoot);
    async void OnPause(object sender, RoutedEventArgs args) => await state.Do("pause");
    async void OnStop(object sender, RoutedEventArgs args) => await state.Do("stop");

    void OnShowRunning(object sender, RoutedEventArgs args)
    {
        if (state.HasCurrentView && state.IsRunning && state.Running is { } current && !state.IsRunningHere)
            this.OpenProject(current.Id);
    }

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;
}
