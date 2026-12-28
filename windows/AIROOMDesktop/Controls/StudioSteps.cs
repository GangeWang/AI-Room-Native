using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Controls;

/// <summary>Numbered steps in a row: those behind are tinted, the current one more, those ahead are gray.</summary>
public sealed partial class StudioSteps : UserControl
{
    readonly StudioWrapPanel row = new() { Spacing = 6 };
    IReadOnlyList<string> steps = [];
    int current;

    public StudioSteps()
    {
        IsTabStop = false;
        Content = row;
        ActualThemeChanged += (_, _) => Draw();
        Loaded += (_, _) => Draw();
    }

    public void Show(IReadOnlyList<string> steps, int current)
    {
        if (current == this.current && steps.SequenceEqual(this.steps)) return;
        (this.steps, this.current) = (steps, current);
        Draw();
    }

    void Draw()
    {
        row.Children.Clear();
        for (var index = 0; index < steps.Count; index++)
        {
            var label = new TextBlock
            {
                Text = $"{index + 1} {steps[index]}", Style = (Style)Application.Current.Resources["StudioCaption"], TextWrapping = TextWrapping.NoWrap, Margin = new Thickness(9, 2, 9, 3),
                Foreground = StudioTheme.Brush(this, index <= current ? "StudioInkBrush" : "StudioMutedBrush"),
            };
            if (index == current)
            {
                label.FontWeight = Microsoft.UI.Text.FontWeights.Bold;
                label.FontFamily = (Microsoft.UI.Xaml.Media.FontFamily)Application.Current.Resources["StudioStrongFont"];
            }
            row.Children.Add(new StackPanel
            {
                Orientation = Orientation.Horizontal, Spacing = 6,
                Children =
                {
                    new Grid
                    {
                        Children =
                        {
                            new Border { CornerRadius = new CornerRadius(11), Background = StudioTheme.Brush(this, index <= current ? "StudioAmberBrush" : "StudioWellBrush"), Opacity = index == current ? 0.42 : index < current ? 0.17 : 1 },
                            label,
                        },
                    },
                    // Between two steps, at the end of the first, so that a line never begins with one.
                    new FontIcon { Glyph = "\uE76C", FontSize = 9, Foreground = StudioTheme.Brush(this, "StudioMutedBrush"), Visibility = index < steps.Count - 1 ? Visibility.Visible : Visibility.Collapsed },
                },
            });
        }
        if (current >= 0 && current < steps.Count)
            AutomationProperties.SetName(this, T.Of($"第 {current + 1} 步，共 {steps.Count} 步：{steps[current]}", $"Step {current + 1} of {steps.Count}: {steps[current]}"));
    }
}
