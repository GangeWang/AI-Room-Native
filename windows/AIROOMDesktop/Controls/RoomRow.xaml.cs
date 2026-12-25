using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;

namespace AIROOM.Desktop.Controls;

/// <summary>One line of a room where several members talk: everyone on the left, told apart by face and color,
/// with the emojis of the others below. Used again for other lines while the list scrolls.</summary>
public sealed partial class RoomRow : UserControl
{
    public static readonly DependencyProperty CellProperty = DependencyProperty.Register(nameof(Cell), typeof(MessageCell), typeof(RoomRow),
        new PropertyMetadata(null, (sender, args) => ((RoomRow)sender).Follow((MessageCell?)args.OldValue, (MessageCell?)args.NewValue)));

    RoomMessage? shown;
    bool isPointerOver;

    public RoomRow()
    {
        InitializeComponent();
        PointerEntered += (_, _) => ShowCopy(true);
        PointerExited += (_, _) => ShowCopy(false);
        PointerCanceled += (_, _) => ShowCopy(false);
        ActualThemeChanged += (_, _) => { if (shown is { } line) Paint(line); };
    }

    public MessageCell? Cell { get => (MessageCell?)GetValue(CellProperty); set => SetValue(CellProperty, value); }

    void Follow(MessageCell? old, MessageCell? next)
    {
        if (old is not null) old.Changed -= Draw;
        if (next is null) return;
        next.Changed += Draw;
        Draw();
    }

    void Draw()
    {
        if (Cell is not { Entry: RoomMessage line, Setting: RoomSetting setting } cell) return;
        // What the parts of a message show now. A line of the app in between has not touched them.
        var before = shown is { Kind: RoomMessageKind.Owner or RoomMessageKind.Member } ? shown : null;
        shown = line;
        Note.Visibility = When(line.Kind == RoomMessageKind.Note);
        Alone.Visibility = When(line.Kind == RoomMessageKind.Reaction);
        Message.Visibility = When(line.Kind is RoomMessageKind.Owner or RoomMessageKind.Member);
        switch (line.Kind)
        {
            case RoomMessageKind.Note: NoteText.Text = line.Body; break;
            case RoomMessageKind.Reaction:
                AloneAvatar.Visibility = When(line.Look is not null);
                if (line.Look is { } look) AloneAvatar.Set(setting.Art, look, 20, showsStatus: false);
                AloneText.Text = Reacted(line.Name, line.Body);
                break;
            default: DrawMessage(line, before, setting); break;
        }
        if (!cell.IsArriving) return;
        cell.IsArriving = false;
        StudioMotion.RevealMessage(Message.Visibility == Visibility.Visible ? Card : Note);
    }

    void DrawMessage(RoomMessage line, RoomMessage? before, RoomSetting setting)
    {
        Avatar.Visibility = When(line.Look is not null);
        OwnerIcon.Visibility = When(line.Look is null);
        if (line.Look is { } look && (look != before?.Look || line.IsWorking != before.IsWorking)) Avatar.Set(setting.Art, look, 33, line.IsWorking);
        Paint(line);
        Speaker.Text = line.Name;
        MinutesBadge.Text = T.Of("會議紀要", "Minutes");
        MinutesBadge.Visibility = When(line.IsMinutes);
        (State.Text, State.Tone) = line.State switch
        {
            MessageState.Replying => (T.Of("回覆中", "Replying"), StudioTone.Amber),
            MessageState.Interrupted => (T.Of("已中斷", "Interrupted"), StudioTone.Warning),
            MessageState.Failed => (T.Of("沒有完成", "Not finished"), StudioTone.Danger),
            _ => ("", StudioTone.Neutral),
        };
        State.Visibility = When(line.State != MessageState.Done);
        ToolTipService.SetToolTip(State, line.State is MessageState.Interrupted or MessageState.Failed
            ? T.Of("本次回覆未完成，不會進入其他成員的上下文。", "Unconfirmed response; excluded from other agents' context.") : null);
        var at = line.At.ToLocalTime();
        Time.Text = at.ToString("t");
        ToolTipService.SetToolTip(Time, at.ToString("f"));
        if (line.Body != before?.Body || Body.Inlines.Count == 0)
        {
            Body.Inlines.Clear();
            Body.Inlines.Add(RichText.Render(line.Body));
        }
        Body.Visibility = When(line.Body.Length > 0);
        if (before is null || !line.Pictures.SequenceEqual(before.Pictures))
        {
            Pictures.Children.Clear();
            foreach (var picture in line.Pictures) Pictures.Children.Add(new RoomPictureButton(picture, setting, line.Pictures.Count == 1 ? 320 : 160));
        }
        Pictures.Visibility = When(line.Pictures.Count > 0);
        if (before is null || !line.Reactions.SequenceEqual(before.Reactions))
        {
            Reactions.Children.Clear();
            foreach (var reaction in line.Reactions) Reactions.Children.Add(Chip(reaction, setting));
        }
        Reactions.Visibility = When(line.Reactions.Count > 0);
        var copy = T.Of("複製訊息", "Copy message");
        AutomationProperties.SetName(CopyButton, copy);
        ToolTipService.SetToolTip(CopyButton, copy);
    }

    void Paint(RoomMessage line)
    {
        Strip.Fill = line.Look is { } look && StudioColors.ParseHex(look.Color) is var color && color != default ? new SolidColorBrush(color)
            : line.Look is null ? StudioTheme.Brush(this, "StudioWarningBrush") : new SolidColorBrush(StudioColors.Orange);
        // The minutes stand out: they are what is left of a meeting.
        Card.BorderBrush = StudioTheme.Brush(this, line.IsMinutes ? "StudioAmberBrush" : "StudioBorderBrush");
    }

    static string Reacted(string name, string emoji) => T.Of($"{name} 回應了 {emoji}", $"{name} reacted {emoji}");

    static Border Chip(RoomReaction reaction, RoomSetting setting)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, Children = { new TextBlock { Text = reaction.Emoji, FontSize = 14, VerticalAlignment = VerticalAlignment.Center } } };
        if (reaction.Look is { } look)
        {
            var face = new StudioAvatar { VerticalAlignment = VerticalAlignment.Center };
            face.Set(setting.Art, look, 16, showsStatus: false);
            row.Children.Add(face);
        }
        var chip = (Border)Microsoft.UI.Xaml.Markup.XamlReader.Load("""
            <Border xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Padding="8,2" CornerRadius="13" BorderThickness="1"
                    Background="{ThemeResource StudioElevatedBrush}" BorderBrush="{ThemeResource StudioHairlineBrush}" />
            """);
        chip.Child = row;
        var words = Reacted(reaction.Name, reaction.Emoji);
        ToolTipService.SetToolTip(chip, words);
        AutomationProperties.SetName(row.Children[0], words);
        return chip;
    }

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;

    void ShowCopy(bool isOver)
    {
        isPointerOver = isOver;
        CopyButton.Opacity = isOver || CopyButton.FocusState == FocusState.Keyboard ? 1 : 0;
    }

    void OnCopyFocus(object sender, RoutedEventArgs args) => ShowCopy(isPointerOver);

    void OnCopy(object sender, RoutedEventArgs args)
    {
        if (shown is not { } line) return;
        var package = new DataPackage();
        package.SetText(line.Body.Replace("\n", "\r\n"));
        Clipboard.SetContent(package);
    }
}

/// <summary>A picture in a message. A click shows it large.</summary>
public sealed partial class RoomPictureButton : UserControl
{
    public RoomPictureButton(RoomPicture picture, RoomSetting setting, double widest)
    {
        IsTabStop = false;
        var ring = new ProgressRing { Width = 20, Height = 20, MinWidth = 20, MinHeight = 20, Margin = new Thickness(20) };
        var button = new Button
        {
            Style = (Style)Application.Current.Resources["StudioQuietButton"], Content = ring, Padding = new Thickness(0), CornerRadius = new CornerRadius(10),
            MinHeight = 0, HorizontalContentAlignment = HorizontalAlignment.Left,
        };
        AutomationProperties.SetName(button, T.Of($"打開圖片「{picture.FileName}」", $"Open picture “{picture.FileName}”"));
        ToolTipService.SetToolTip(button, picture.Prompt ?? picture.FileName);
        button.Click += (_, _) => setting.Open(picture);
        Content = button;
        Show();

        async void Show()
        {
            var source = await setting.Pictures.Of(picture.Id);
            button.Content = source is not null
                ? new Border { CornerRadius = new CornerRadius(10), Child = new Image { Source = source, MaxWidth = widest, MaxHeight = widest, Stretch = Stretch.Uniform } }
                : MissingPicture.Words();
        }
    }
}

/// <summary>Stands where a picture was that cannot be read any more.</summary>
internal static class MissingPicture
{
    public static StackPanel Words() => new()
    {
        Orientation = Orientation.Horizontal, Spacing = 6, Margin = new Thickness(10),
        Children =
        {
            new FontIcon { Glyph = "\uE91B", FontSize = 14 },
            new TextBlock { Text = T.Of("圖片無法讀取", "Image unavailable"), Style = (Style)Application.Current.Resources["StudioCaption"] },
        },
    };
}
