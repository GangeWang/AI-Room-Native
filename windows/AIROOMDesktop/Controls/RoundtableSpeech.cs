using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Controls;

/// <summary>Who said it, and what: a version, a peer review or a line of the deliberation. Drawn
/// again only when it changed, so selected text stays selected while others are still writing.</summary>
public sealed partial class RoundtableSpeech : UserControl
{
    object? shown;

    public RoundtableSpeech() => IsTabStop = false;

    public void Show(object key, ArtStore art, MemberLook? look, string name, string body, FrameworkElement? mark = null, bool isWorking = false)
    {
        if (Equals(key, shown)) return;
        shown = key;
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        head.Children.Add(new TextBlock { Text = name, Style = Styles("StudioBodyStrong"), VerticalAlignment = VerticalAlignment.Center });
        if (mark is not null) head.Children.Add(mark);
        if (isWorking)
        {
            var ring = new ProgressRing { Width = 14, Height = 14, MinWidth = 14, MinHeight = 14 };
            AutomationProperties.SetName(ring, T.Of("正在回覆", "Replying"));
            head.Children.Add(ring);
        }
        var text = RichText.Block(body);
        text.Style = Styles("StudioBody");
        text.IsTextSelectionEnabled = true;
        var column = new StackPanel { Spacing = 4, Children = { head, text } };
        Grid.SetColumn(column, 1);

        FrameworkElement face;
        if (look is null) face = new FontIcon { Glyph = "\uE77B", FontSize = 18, Width = 28, Height = 28 };
        else
        {
            var avatar = new StudioAvatar();
            avatar.Set(art, look, 28, showsStatus: false);
            face = avatar;
        }
        face.VerticalAlignment = VerticalAlignment.Top;
        AutomationProperties.SetAccessibilityView(face, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        Content = new Grid
        {
            ColumnSpacing = 10,
            ColumnDefinitions = { new() { Width = new GridLength(28) }, new() { Width = new GridLength(1, GridUnitType.Star) } },
            Children = { face, column },
        };
    }

    static Style Styles(string key) => (Style)Application.Current.Resources[key];
}
