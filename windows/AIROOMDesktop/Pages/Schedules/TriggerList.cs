using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Schedules;

/// <summary>The last triggers and what became of them, newest first, in aligned columns.</summary>
public sealed partial class TriggerList : Grid
{
    IReadOnlyList<ScheduleRun> runs = [];

    public TriggerList()
    {
        (ColumnSpacing, RowSpacing) = (14, 6);
        for (var column = 0; column < 3; column++) ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        ColumnDefinitions.Add(new ColumnDefinition());
        ActualThemeChanged += (_, _) => Draw();
        Loaded += (_, _) => Draw();
    }

    public void Show(IReadOnlyList<ScheduleRun> runs)
    {
        this.runs = runs;
        Draw();
    }

    void Draw()
    {
        Children.Clear();
        RowDefinitions.Clear();
        foreach (var run in runs)
        {
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var at = run.At.ToLocalTime().ToString("g");
            var (outcome, brush) = run.Outcome switch
            {
                "done" => (T.Of("已完成", "Done"), "StudioMossTextBrush"),
                "skipped" => (T.Of("已跳過", "Skipped"), "StudioMutedBrush"),
                _ => (T.Of("失敗", "Failed"), "StudioWarningTextBrush"),
            };
            Add(at, 0, "StudioMutedBrush");
            Add(outcome, 1, brush, isStrong: true);
            var name = Add(run.Name, 2, "StudioInkBrush");
            (name.MaxWidth, name.TextWrapping, name.TextTrimming) = (220, TextWrapping.NoWrap, TextTrimming.CharacterEllipsis);
            AutomationProperties.SetName(name, $"{at}, {outcome}, {run.Name}, {run.Reason}");
            Add(run.Reason, 3, "StudioMutedBrush");
        }
    }

    TextBlock Add(string text, int column, string brush, bool isStrong = false)
    {
        var resources = Application.Current.Resources;
        var block = new TextBlock { Text = text, Style = (Style)resources["StudioCaption"], Foreground = StudioTheme.Brush(this, brush) };
        if (isStrong) (block.FontFamily, block.FontWeight) = ((Microsoft.UI.Xaml.Media.FontFamily)resources["StudioStrongFont"], Microsoft.UI.Text.FontWeights.Bold);
        SetColumn(block, column);
        SetRow(block, RowDefinitions.Count - 1);
        Children.Add(block);
        return block;
    }
}
