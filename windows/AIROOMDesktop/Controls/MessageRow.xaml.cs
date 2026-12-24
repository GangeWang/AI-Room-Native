using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;

namespace AIROOM.Desktop.Controls;

/// <summary>One message: the owner's on the right in the member's color, a member's on the left with
/// their face. Used again for other messages while the list scrolls.</summary>
public sealed partial class MessageRow : UserControl
{
    /// <summary>As wide as a line stays easy to read, and room that shows whose side it is on.</summary>
    const double CardWidth = 660, SideRoom = 42;

    public static readonly DependencyProperty CellProperty = DependencyProperty.Register(nameof(Cell), typeof(MessageCell), typeof(MessageRow),
        new PropertyMetadata(null, (sender, args) => ((MessageRow)sender).Follow((MessageCell?)args.OldValue, (MessageCell?)args.NewValue)));

    MessageEntry? shown;
    bool isPointerOver;

    public MessageRow()
    {
        InitializeComponent();
        PointerEntered += (_, _) => ShowCopy(true);
        PointerExited += (_, _) => ShowCopy(false);
        PointerCanceled += (_, _) => ShowCopy(false);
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
        if (Cell is not { } cell) return;
        var (entry, before) = (cell.Entry, shown);
        shown = entry;
        if (before?.IsOwn != entry.IsOwn) Arrange(entry.IsOwn);
        if (entry.Look is { } look && (look != before?.Look || entry.IsWorking != before.IsWorking)) Avatar.Set(cell.Setting.Art, look, 34, entry.IsWorking);
        Tint(cell);
        Speaker.Text = entry.Name;
        Model.Text = entry.Model ?? "";
        ModelTag.Visibility = entry.Model is { Length: > 0 } && entry.State == MessageState.Done ? Visibility.Visible : Visibility.Collapsed;
        ToolTipService.SetToolTip(ModelTag, T.Of("這一輪實際使用的模型", "Model actually used for this reply"));
        (State.Text, State.Tone) = entry.State switch
        {
            MessageState.Replying => (T.Of("回覆中", "Replying"), StudioTone.Amber),
            MessageState.Interrupted => (T.Of("已中斷", "Interrupted"), StudioTone.Warning),
            MessageState.Failed => (T.Of("沒有完成", "Not finished"), StudioTone.Danger),
            _ => ("", StudioTone.Neutral),
        };
        State.Visibility = entry.State == MessageState.Done ? Visibility.Collapsed : Visibility.Visible;
        var at = entry.At.ToLocalTime();
        Time.Text = at.ToString("t");
        ToolTipService.SetToolTip(Time, at.ToString("f"));
        Files.Visibility = entry.Attachments is { Count: > 0 } ? Visibility.Visible : Visibility.Collapsed;
        Files.Show(entry.Attachments ?? [], cell.Setting.Pictures);
        if (entry.Body != before?.Body)
        {
            Body.Inlines.Clear();
            Body.Inlines.Add(RichText.Render(entry.Body));
        }
        Body.Visibility = entry.Body.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        var copy = T.Of("複製訊息", "Copy message");
        AutomationProperties.SetName(CopyButton, copy);
        ToolTipService.SetToolTip(CopyButton, copy);
        if (cell.IsArriving)
        {
            cell.IsArriving = false;
            StudioMotion.RevealMessage(Card);
        }
    }

    void Arrange(bool isOwn)
    {
        Avatar.Visibility = isOwn ? Visibility.Collapsed : Visibility.Visible;
        var rest = isOwn ? Before : After;
        (Before.Width, After.Width) = (GridLength.Auto, GridLength.Auto);
        (Before.MinWidth, After.MinWidth) = (0, 0);
        // The card takes what it can up to its width; the other side gets what is left.
        Middle.Width = new GridLength(1000, GridUnitType.Star);
        Middle.MaxWidth = CardWidth;
        rest.Width = new GridLength(1, GridUnitType.Star);
        rest.MinWidth = SideRoom;
    }

    /// <summary>The owner's words carry the color of the member they are for, like a reply slip.</summary>
    void Tint(MessageCell cell) =>
        Wash.Background = cell.Entry.IsOwn ? new SolidColorBrush(StudioColors.WithAlpha(cell.Setting.Accent, 28)) : null;

    void ShowCopy(bool isOver)
    {
        isPointerOver = isOver;
        CopyButton.Opacity = isOver || CopyButton.FocusState == FocusState.Keyboard ? 1 : 0;
    }

    void OnCopyFocus(object sender, RoutedEventArgs args) => ShowCopy(isPointerOver);

    void OnCopy(object sender, RoutedEventArgs args)
    {
        if (Cell is not { } cell) return;
        var package = new DataPackage();
        package.SetText(cell.Entry.Body.Replace("\n", "\r\n"));
        Clipboard.SetContent(package);
    }
}
