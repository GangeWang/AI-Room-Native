using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace AIROOM.Desktop.Controls;

/// <summary>Two or three choices side by side, one of them taken. Tab reaches the taken one and the arrow keys change it.</summary>
public sealed partial class StudioSegments : UserControl
{
    bool isShowing;

    public StudioSegments() => InitializeComponent();

    /// <summary>The owner took another one.</summary>
    public event Action<string>? Chosen;

    /// <summary>What a screen reader calls the group.</summary>
    public string Label { set => AutomationProperties.SetName(this, value); }
    public string Choice => Segments.FirstOrDefault(segment => segment.IsChecked == true)?.Tag as string ?? "";

    IEnumerable<RadioButton> Segments => Row.Children.Cast<RadioButton>();

    /// <summary>What there is to choose from. Once, before <see cref="Show"/>.</summary>
    public void Offer(params (string Id, string Title)[] choices)
    {
        Row.Children.Clear();
        foreach (var (id, title) in choices)
        {
            var segment = new RadioButton { Style = (Style)Resources["Segment"], Content = title, Tag = id, IsTabStop = false };
            segment.Checked += (_, _) => Take(segment);
            segment.PreviewKeyDown += OnKey;
            Row.Children.Add(segment);
        }
    }

    public void Show(string choice)
    {
        isShowing = true;
        foreach (var segment in Segments) segment.IsChecked = (string)segment.Tag == choice;
        isShowing = false;
    }

    void Take(RadioButton taken)
    {
        foreach (var segment in Segments) segment.IsTabStop = segment == taken;
        if (!isShowing) Chosen?.Invoke((string)taken.Tag);
    }

    void OnKey(object sender, KeyRoutedEventArgs args)
    {
        var step = args.Key switch { VirtualKey.Left or VirtualKey.Up => -1, VirtualKey.Right or VirtualKey.Down => 1, _ => 0 };
        if (step == 0) return;
        args.Handled = true;
        var next = Row.Children.IndexOf((UIElement)sender) + step;
        if (next < 0 || next >= Row.Children.Count) return;
        var segment = (RadioButton)Row.Children[next];
        segment.IsTabStop = true;
        segment.Focus(FocusState.Keyboard);
        segment.IsChecked = true;
    }
}
