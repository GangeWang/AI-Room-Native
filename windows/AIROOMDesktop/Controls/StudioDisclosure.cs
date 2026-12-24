using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Controls;

/// <summary>One line that opens and closes what is below it. The page shows or hides that part itself.</summary>
public sealed partial class StudioDisclosure : UserControl
{
    readonly FontIcon arrow = new() { FontSize = 10, VerticalAlignment = VerticalAlignment.Center };
    readonly TextBlock label = new() { Style = (Style)Application.Current.Resources["StudioCaption"], VerticalAlignment = VerticalAlignment.Center };
    readonly Button button;
    bool isOpen;

    public StudioDisclosure()
    {
        IsTabStop = false;
        var row = new Grid { ColumnSpacing = 8, ColumnDefinitions = { new() { Width = GridLength.Auto }, new() { Width = new GridLength(1, GridUnitType.Star) } }, Children = { arrow, label } };
        Grid.SetColumn(label, 1);
        button = new Button
        {
            Style = (Style)Application.Current.Resources["StudioQuietButton"], Content = row, Padding = new Thickness(6, 3, 8, 3), Margin = new Thickness(-6, 0, 0, 0),
            MinHeight = 24, HorizontalContentAlignment = HorizontalAlignment.Left, HorizontalAlignment = HorizontalAlignment.Left,
        };
        button.Click += (_, _) => { IsOpen = !IsOpen; Toggled?.Invoke(); };
        Content = button;
        Loaded += (_, _) => Paint();
        ActualThemeChanged += (_, _) => Paint();
        Show();
    }

    public event Action? Toggled;

    public string Text { get => label.Text; set { label.Text = value; Show(); } }
    public bool IsOpen { get => isOpen; set { isOpen = value; Show(); } }
    /// <summary>Words that matter more than a hint.</summary>
    public bool IsStrong
    {
        set
        {
            if (!value) return;
            label.FontWeight = Microsoft.UI.Text.FontWeights.Bold;
            label.FontFamily = (Microsoft.UI.Xaml.Media.FontFamily)Application.Current.Resources["StudioStrongFont"];
            Ink = "StudioInkBrush";
        }
    }
    /// <summary>The name of the brush for the words.</summary>
    public string Ink { get => ink; set { ink = value; Paint(); } }
    string ink = "StudioMutedBrush";

    void Paint() => label.Foreground = arrow.Foreground = StudioTheme.Brush(this, ink);

    void Show()
    {
        arrow.Glyph = isOpen ? "\uE70D" : "\uE76C";
        AutomationProperties.SetName(button, $"{Text}，{(isOpen ? T.Of("已展開", "expanded") : T.Of("已收合", "collapsed"))}");
    }
}
