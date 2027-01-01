using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

internal static class RoundReopeningDialog
{
    public static Task<bool> Resume(ProjectState state, XamlRoot root) =>
        state.Project is { Step: "executing" } flow ? RoundLimitDialog.Run(state, flow.Id, root) :
        Run(state, root, "finishTasks", null, answer => state.Do("resume", project => new { project, reopening = answer }));

    public static Task<bool> Return(ProjectState state, XamlRoot root, string note) =>
        Run(state, root, "revise", note, answer => state.Do("return", project => new { project, note, reopening = answer }));

    public static Task<bool> AddTask(ProjectState state, XamlRoot root, string text) =>
        Run(state, root, "addTask", text, answer => state.Do("send", project => new { project, text, purpose = "task", reopening = answer }));

    static Task<bool> Run(ProjectState state, XamlRoot root, string action, string? text, Func<RoundReopening.Answer?, Task<bool>> apply)
    {
        if (state.Project is not { } opened) return Task.FromResult(false);
        if (opened.Step != "acceptance" || opened.LacksSummary) return apply(null);
        var report = state.Result;
        bool Current() => state.HasCurrentView && state.CanRun && state.WriteRecovery is null && state.Project?.Id == opened.Id
            && ReferenceEquals(state.Result, report);
        return state.Reopening.Run(Current, () => state.Ask<RoundReopening.Check>("checkReopening", project => new { project, action, text }),
            message => Ask(root, message), apply, number => state.Station.Do("projects.cancelReopening", new { number }));
    }

    static async Task<RoundReopening.Choice> Ask(XamlRoot root, string message)
    {
        var dialog = new ContentDialog
        {
            XamlRoot = root, Title = T.Of("要重跑這一輪的任務嗎？", "Run the tasks in this round again?"),
            Content = new ScrollViewer { MaxHeight = 320, Content = new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap } },
            PrimaryButtonText = T.Of("重跑本輪任務", "Run tasks again"),
            SecondaryButtonText = T.Of("沿用目前資料夾", "Use current folder"),
            CloseButtonText = T.Of("取消", "Cancel"),
            DefaultButton = ContentDialogButton.Close
        };
        return (await dialog.ShowAsync()) switch
        {
            ContentDialogResult.Primary => RoundReopening.Choice.RepeatTasks,
            ContentDialogResult.Secondary => RoundReopening.Choice.UseCurrentFolder,
            _ => RoundReopening.Choice.Cancel
        };
    }
}
