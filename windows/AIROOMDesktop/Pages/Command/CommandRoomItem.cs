using AIROOM.Desktop.Controls;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>A room in the list: its name, how it stands, its folder and how much waits for the owner.</summary>
internal sealed partial class CommandRoomItem : UserControl
{
    readonly TextBlock title = new() { Style = CommandLook.Style("StudioBodyStrong"), TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis };
    readonly TextBlock about = new() { Style = CommandLook.Style("StudioCaption"), TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis };
    readonly Ellipse dot = new() { Width = 7, Height = 7, VerticalAlignment = VerticalAlignment.Center };
    readonly TextBlock count = new() { Style = CommandLook.Style("StudioCaption"), FontWeight = FontWeights.Bold };
    readonly Border waiting;
    RoomRow? room;

    public CommandRoomItem()
    {
        IsTabStop = false;
        waiting = new Border { CornerRadius = new CornerRadius(9), Padding = new Thickness(8, 0, 8, 1), VerticalAlignment = VerticalAlignment.Center, Child = count };
        Grid.SetColumn(waiting, 1);
        Grid.SetColumn(about, 1);
        Content = new StackPanel
        {
            Spacing = 2,
            Children =
            {
                new Grid { ColumnSpacing = 8, ColumnDefinitions = { new(), new() { Width = GridLength.Auto } }, Children = { title, waiting } },
                new Grid { ColumnSpacing = 6, ColumnDefinitions = { new() { Width = GridLength.Auto }, new() }, Children = { dot, about } },
            },
        };
        // The list item itself says all of this.
        AutomationProperties.SetAccessibilityView(this, AccessibilityView.Raw);
        Loaded += (_, _) => Paint();
        ActualThemeChanged += (_, _) => Paint();
    }

    public static string Words(RoomRow room) => $"{room.Title}，{CommandLook.Room(room.Status, room.IsBranched).Text}，{room.Folder}"
        + (room.Approvals == 0 ? "" : T.Of($"，{room.Approvals} 張核准卡", $", {room.Approvals} approvals waiting"));

    public void Show(RoomRow next)
    {
        if (next == room) return;
        room = next;
        title.Text = next.Title;
        about.Text = $"{CommandLook.Room(next.Status, next.IsBranched).Text} · {next.Folder}";
        count.Text = next.Approvals.ToString();
        waiting.Visibility = CommandLook.When(next.Approvals > 0);
        Paint();
    }

    void Paint()
    {
        if (room is null) return;
        dot.Fill = StudioTheme.Brush(this, CommandLook.Mark(CommandLook.Room(room.Status, room.IsBranched).Tone));
        count.Foreground = StudioTheme.Brush(this, "StudioOrangeTextBrush");
        waiting.Background = new SolidColorBrush(StudioColors.WithAlpha(StudioColors.Orange, 46));
    }
}
