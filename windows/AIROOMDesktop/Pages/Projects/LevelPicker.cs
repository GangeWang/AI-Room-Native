using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>How thoroughly members check each other, with what the choice means below.</summary>
public sealed partial class LevelPicker : UserControl
{
    readonly RadioButtons choices = new() { MaxColumns = 3, Margin = new Thickness(0, -8, 0, 0) };
    readonly TextBlock detail = new() { Style = (Style)Application.Current.Resources["StudioCaption"] };
    IReadOnlyList<ReviewLevel> levels = [];

    public LevelPicker()
    {
        IsTabStop = false;
        var title = T.Of("複核程度", "Review level");
        AutomationProperties.SetName(choices, title);
        choices.SelectionChanged += (_, _) => detail.Text = Current?.Detail ?? "";
        Content = new StackPanel
        {
            Spacing = 4,
            Children = { new TextBlock { Text = title, Style = (Style)Application.Current.Resources["StudioBodyStrong"] }, choices, detail },
        };
    }

    ReviewLevel? Current => choices.SelectedIndex >= 0 && choices.SelectedIndex < levels.Count ? levels[choices.SelectedIndex] : null;
    public string Chosen => Current?.Id ?? "standard";

    public void Show(IReadOnlyList<ReviewLevel> levels, string chosen)
    {
        if (!levels.SequenceEqual(this.levels))
        {
            this.levels = levels;
            choices.ItemsSource = levels.Select(level => level.Title).ToList();
        }
        choices.SelectedIndex = Math.Max(0, levels.ToList().FindIndex(level => level.Id == chosen));
    }
}

/// <summary>How many tasks may run side by side. Takes effect at once, also while a round runs.</summary>
public sealed partial class ParallelPicker : UserControl
{
    readonly ComboBox count = new() { ItemsSource = new[] { "1", "2", "3" }, MinWidth = 64, VerticalAlignment = VerticalAlignment.Center };
    ProjectState state = null!;
    bool isShowing;

    public ParallelPicker()
    {
        IsTabStop = false;
        var title = T.Of("同時進行的任務", "Tasks at once");
        AutomationProperties.SetName(count, title);
        count.SelectionChanged += OnChosen;
        var row = new StackPanel
        {
            Orientation = Orientation.Horizontal, Spacing = 10,
            Children = { new TextBlock { Text = title, Style = (Style)Application.Current.Resources["StudioBody"], VerticalAlignment = VerticalAlignment.Center }, count },
        };
        ToolTipService.SetToolTip(row, T.Of("只有不同成員、彼此不依賴、預計修改的檔案不重疊的任務才會同時做；沒寫檔案的任務單獨做。",
            "Only tasks by different members, without dependencies between them and with separate files, run at once."));
        Content = row;
    }

    public void Open(ProjectState state) => this.state = state;

    public void Show()
    {
        if (state.Project is not { } project) return;
        isShowing = true;
        count.SelectedIndex = project.MaxParallel - 1;
        isShowing = false;
    }

    async void OnChosen(object sender, SelectionChangedEventArgs args)
    {
        if (isShowing || count.SelectedIndex < 0) return;
        // What was not kept is not shown as if it were.
        if (!await state.Do("setParallel", project => new { project, count = count.SelectedIndex + 1 })) Show();
    }
}
