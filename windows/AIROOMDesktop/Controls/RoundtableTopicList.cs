using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Shapes;

namespace AIROOM.Desktop.Controls;

/// <summary>The topics with their state. Right-click, the menu key or Delete removes one.</summary>
public sealed partial class RoundtableTopicList : UserControl
{
    readonly StackPanel rows = new() { Spacing = 4 };
    readonly KeyedChildren<Button> known;
    readonly Dictionary<Guid, Rectangle> marks = [];
    Guid? selected;

    public RoundtableTopicList()
    {
        IsTabStop = false;
        Content = rows;
        known = new(rows, Make);
        ActualThemeChanged += (_, _) => Paint();
        Loaded += (_, _) => Paint();
    }

    public event Action<Guid>? Chosen;
    public event Action<RoundtableRow>? DeleteAsked;

    public void Show(IReadOnlyList<RoundtableRow> topics, Guid? current)
    {
        selected = current;
        var byId = topics.ToDictionary(topic => topic.Id.ToString());
        known.Show([.. topics.Select(topic => topic.Id.ToString())], (id, button) => Draw(button, byId[id]));
        Paint();
    }

    Button Make(string id)
    {
        var button = new Button
        {
            Style = (Style)Application.Current.Resources["StudioQuietButton"], Padding = new Thickness(0),
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
        };
        button.Click += (_, _) => Chosen?.Invoke(Guid.Parse(id));
        return button;
    }

    void Draw(Button button, RoundtableRow topic)
    {
        if (Equals(button.Tag, topic)) return;
        button.Tag = topic;
        var mark = new Rectangle { RadiusX = 8, RadiusY = 8, Opacity = 0.18 };
        marks[topic.Id] = mark;
        var words = new StackPanel { Spacing = 2, Margin = new Thickness(10, 8, 10, 8) };
        words.Children.Add(new TextBlock { Text = topic.Title, Style = (Style)Application.Current.Resources["StudioBodyStrong"], TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis });
        var state = $"{topic.Kind} · {RoundtableDetail.StatusTitle(topic.Status)}";
        words.Children.Add(new TextBlock { Text = state, Style = (Style)Application.Current.Resources["StudioCaption"], TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis });
        button.Content = new Grid { Children = { mark, words } };
        AutomationProperties.SetName(button, $"{topic.Title}，{state}");
        ToolTipService.SetToolTip(button, topic.Title);

        var delete = new MenuFlyoutItem { Text = T.Of("刪除議題", "Delete topic"), Icon = new FontIcon { Glyph = "\uE74D" } };
        delete.Click += (_, _) => DeleteAsked?.Invoke(topic);
        button.ContextFlyout = new MenuFlyout { Items = { delete } };
        button.KeyboardAccelerators.Clear();
        var key = new KeyboardAccelerator { Key = Windows.System.VirtualKey.Delete, ScopeOwner = button };
        key.Invoked += (_, args) => { args.Handled = true; DeleteAsked?.Invoke(topic); };
        button.KeyboardAccelerators.Add(key);
        button.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
    }

    void Paint()
    {
        foreach (var (id, mark) in marks)
        {
            mark.Fill = StudioTheme.Brush(this, "StudioAmberBrush");
            mark.Visibility = id == selected ? Visibility.Visible : Visibility.Collapsed;
        }
    }
}
