using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace AIROOM.Desktop.Controls;

/// <summary>The versions beside each other, each scrolling on its own, to adopt one of them.
/// Escape or Enter on Done goes back, as the Mac sheet does.</summary>
public sealed partial class RoundtableCompare : UserControl
{
    const double ColumnMinimum = 260;

    readonly TextBlock heading = new() { Style = (Style)Application.Current.Resources["StudioSectionTitle"], VerticalAlignment = VerticalAlignment.Center };
    readonly Button done = new() { Style = (Style)Application.Current.Resources["StudioPrimaryButton"] };
    readonly Grid columns = new() { ColumnSpacing = 12 };
    readonly ScrollViewer across = new()
    {
        HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollMode = ScrollMode.Auto,
        VerticalScrollBarVisibility = ScrollBarVisibility.Disabled, VerticalScrollMode = ScrollMode.Disabled,
    };
    List<RoundtableVersion> shown = [];

    public RoundtableCompare()
    {
        IsTabStop = false;
        across.Content = columns;
        across.SizeChanged += (_, _) => Fit();
        var top = new Grid
        {
            ColumnDefinitions = { new() { Width = new GridLength(1, GridUnitType.Star) }, new() { Width = GridLength.Auto } },
            Children = { heading, done },
        };
        Grid.SetColumn(done, 1);
        Grid.SetRow(across, 1);
        Content = new Grid
        {
            RowSpacing = 12, Padding = new Thickness(28, 24, 28, 24),
            RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = new GridLength(1, GridUnitType.Star) } },
            Children = { top, across },
        };
        done.Click += (_, _) => Closed?.Invoke();
        var escape = new KeyboardAccelerator { Key = Windows.System.VirtualKey.Escape };
        escape.Invoked += (_, args) => { args.Handled = true; Closed?.Invoke(); };
        KeyboardAccelerators.Add(escape);
        KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
    }

    public event Action? Closed;
    public event Action<string>? Adopted;

    public void Focus() => done.Focus(FocusState.Programmatic);

    public void Show(IReadOnlyList<RoundtableVersion> versions, ArtStore art)
    {
        heading.Text = T.Of("並排比較", "Compare side by side");
        done.Content = T.Of("完成", "Done");
        var succeeded = versions.Where(one => one.Succeeded).ToList();
        if (succeeded.SequenceEqual(shown)) return;
        shown = succeeded;
        columns.Children.Clear();
        columns.ColumnDefinitions.Clear();
        foreach (var version in succeeded)
        {
            columns.ColumnDefinitions.Add(new() { Width = new GridLength(1, GridUnitType.Star) });
            var card = Card(version, art);
            Grid.SetColumn(card, columns.Children.Count);
            columns.Children.Add(card);
        }
        Fit();
    }

    void Fit() => columns.Width = Math.Max(across.ActualWidth, shown.Count * (ColumnMinimum + columns.ColumnSpacing) - columns.ColumnSpacing);

    Border Card(RoundtableVersion version, ArtStore art)
    {
        var top = new Grid
        {
            ColumnSpacing = 8,
            ColumnDefinitions = { new() { Width = GridLength.Auto }, new() { Width = new GridLength(1, GridUnitType.Star) }, new() { Width = GridLength.Auto } },
        };
        if (version.Look is { } look)
        {
            var avatar = new StudioAvatar();
            avatar.Set(art, look, 28, showsStatus: false);
            top.Children.Add(avatar);
        }
        var name = new TextBlock { Text = version.Name, Style = (Style)Application.Current.Resources["StudioBodyStrong"], VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis };
        Grid.SetColumn(name, 1);
        top.Children.Add(name);
        FrameworkElement end;
        if (version.IsAdopted) end = new StudioBadge { Text = T.Of("已採用", "Adopted"), Tone = StudioTone.Moss, Glyph = "\uE73E", VerticalAlignment = VerticalAlignment.Center };
        else
        {
            var adopt = new Button { Content = T.Of("採用此候選", "Adopt this"), Style = (Style)Application.Current.Resources["StudioButton"] };
            AutomationProperties.SetName(adopt, $"{T.Of("採用此候選", "Adopt this")}：{version.Name}");
            adopt.Click += (_, _) => Adopted?.Invoke(version.Agent);
            end = adopt;
        }
        Grid.SetColumn(end, 2);
        top.Children.Add(end);

        var text = RichText.Block(version.Text);
        text.Style = (Style)Application.Current.Resources["StudioBody"];
        text.IsTextSelectionEnabled = true;
        var scroll = new ScrollViewer { Content = text, Padding = new Thickness(0, 0, 12, 0) };
        Grid.SetRow(scroll, 1);
        return new Border
        {
            Style = (Style)Application.Current.Resources["StudioPanel"],
            Child = new Grid
            {
                RowSpacing = 12,
                RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = new GridLength(1, GridUnitType.Star) } },
                Children = { top, scroll },
            },
        };
    }
}
