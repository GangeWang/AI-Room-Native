using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

internal static class RoundLimitDialog
{
    public static Task<bool> Run(ProjectState state, Guid id, XamlRoot root)
    {
        bool Current() => state.HasCurrentView && state.CanRun && !state.IsBusy && state.WriteRecovery is null
            && state.Project is { CanContinue: true, Step: "executing" } opened && opened.Id == id;
        return state.Limit.Run(Current,
            () => state.Ask<RoundLimit.Prompt>("reviewLimit", project => new { project }),
            panel => Choose(panel, root, Current),
            (number, choice) => state.Do("resolveLimit", project => new { project, number, action = choice.Action, indices = choice.Indices }),
            number => state.Station.Do("projects.cancelLimit", new { number }),
            () => state.Do("resume"));
    }

    static async Task<RoundLimit.Selection?> Choose(RoundLimit.Panel panel, XamlRoot root, Func<bool> current)
    {
        var body = new StackPanel { Spacing = 8 };
        body.Children.Add(new TextBlock { Text = panel.Message, TextWrapping = TextWrapping.Wrap });
        body.Children.Add(new TextBlock { Text = panel.Backup, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
        var files = new ListView
        {
            ItemsSource = panel.Choices,
            MaxHeight = 210,
            SelectionMode = panel.Uncertain ? ListViewSelectionMode.None : ListViewSelectionMode.Multiple
        };
        ScrollViewer.SetHorizontalScrollBarVisibility(files, ScrollBarVisibility.Auto);
        ScrollViewer.SetHorizontalScrollMode(files, ScrollMode.Enabled);
        body.Children.Add(files);
        var dialog = new ContentDialog
        {
            Title = panel.Title,
            Content = new ScrollViewer { Content = body, MaxHeight = 420 },
            PrimaryButtonText = panel.PrimaryLabel,
            SecondaryButtonText = panel.Secondary ?? "",
            CloseButtonText = panel.Cancel,
            DefaultButton = ContentDialogButton.Close,
            IsPrimaryButtonEnabled = panel.WholePrimary is not null,
            IsSecondaryButtonEnabled = panel.WholeSecondary is not null
        };
        if (!panel.Uncertain)
            files.SelectionChanged += (_, _) => dialog.IsPrimaryButtonEnabled = files.SelectedItems.Count > 0;
        var result = await Dialogs.Show(dialog, root, current);
        if (result == ContentDialogResult.Primary)
        {
            if (panel.Uncertain) return panel.WholePrimary;
            return new("reduce", files.SelectedItems.Cast<string>().Select(item => Array.IndexOf(panel.Choices, item)).ToArray());
        }
        return result == ContentDialogResult.Secondary ? panel.WholeSecondary : null;
    }
}
