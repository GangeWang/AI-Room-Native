using System.Text.Json;
using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>What a line of the log needs besides itself.</summary>
internal sealed record LogSetting(ArtStore Art, IReadOnlyDictionary<string, RoomPerson> People, string OwnerName, string Commander)
{
    public string Name(string? id) => id is not null && People.TryGetValue(id, out var person) ? person.Name : "?";
}

/// <summary>A room's shared log, oldest first. It opens at the end and stays there until the reader scrolls up.</summary>
internal sealed partial class CommandLog : UserControl
{
    const double NearEnd = 32;
    readonly StackPanel rows = new() { Spacing = 14 };
    readonly TextBlock empty = new() { Style = CommandLook.Style("StudioSubtitle"), TextAlignment = TextAlignment.Center, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(28, 48, 28, 0) };
    readonly ScrollViewer view;
    readonly KeyedChildren<CommandLogRow> children;
    bool isAtEnd = true;

    public CommandLog()
    {
        IsTabStop = false;
        children = new(rows, _ => new CommandLogRow());
        var column = new CenteredContent { ContentWidth = 860, Margin = new Thickness(20), Children = { rows }, VerticalAlignment = VerticalAlignment.Bottom };
        // The keyboard scrolls it, so it has to be a stop of the Tab key.
        view = new ScrollViewer { Content = column, IsTabStop = true, UseSystemFocusVisuals = true };
        AutomationProperties.SetName(view, T.Of("指揮室紀錄", "Room log"));
        Content = new Grid { Children = { view, empty } };
        empty.Text = T.Of("按「開始」後，AI Room 會建立 WIP 區和分支，再把目標交給指揮官。", "Press Start: AI Room makes the worktree and branch, then hands the goal to the commander.");
        // Only the reader's own move leaves the end; a row that grew does not.
        view.ViewChanged += (_, args) => { if (!args.IsIntermediate) isAtEnd = view.VerticalOffset >= view.ScrollableHeight - NearEnd; };
        column.SizeChanged += (_, _) => Settle();
        view.SizeChanged += (_, _) => Settle();
        view.Loaded += (_, _) => Settle();
    }

    public void Show(IReadOnlyList<KeyValuePair<string, JsonElement>> lines, LogSetting setting, bool readAll)
    {
        empty.Visibility = CommandLook.When(lines.Count == 0);
        var values = lines.ToDictionary(line => line.Key, line => line.Value);
        children.Show([.. values.Keys], (id, row) => row.Show(values[id], setting, readAll));
    }

    /// <summary>For when the owner has just written something.</summary>
    public void GoToEnd() { isAtEnd = true; Settle(); }

    public void TakeKeyboard() => view.Focus(FocusState.Programmatic);

    void Settle() { if (isAtEnd) view.ChangeView(null, view.ScrollableHeight, null, disableAnimation: true); }
}

/// <summary>One line: someone's words with their face, or something that happened with an icon.</summary>
internal sealed partial class CommandLogRow : UserControl
{
    const double Mark = 26;
    /// <summary>The arrow of the Enter key, turned round: down and to the right.</summary>
    const string HandedOn = "\uE751";
    JsonElement shown;
    LogLine? line;
    LogSetting? setting;

    public CommandLogRow()
    {
        IsTabStop = false;
        ActualThemeChanged += (_, _) => Draw();
    }

    public void Show(JsonElement value, LogSetting setting, bool isForced)
    {
        if (line is not null && !isForced && value.Equals(shown)) return;
        (shown, line, this.setting) = (value, HostView.Read<LogLine>(value), setting);
        Draw();
    }

    void Draw()
    {
        if (line is not { } entry || setting is not { } with) return;
        var name = with.Name(entry.Author ?? with.Commander);
        var (_, tone) = CommandLook.Task(entry.TaskStatus ?? "");
        Content = entry.Kind switch
        {
            "owner" => Speaker(OwnerMark(), with.OwnerName, null, entry),
            "commander" => Speaker(Avatar(with, entry.Author ?? with.Commander), name, T.Of("指揮官", "Commander"), entry),
            "dispatch" => Event(HandedOn, "StudioVioletBrush", T.Of($"派給 {name}", $"To {name}"), entry.Body, 6),
            "taskResult" => Event(entry.TaskStatus == "done" ? "\uE930" : "\uE783", CommandLook.Mark(tone), $"{name} · {(entry.TaskStatus is { } status ? CommandLook.Task(status).Text : "")}", entry.Body, 0),
            "approval" => Event("\uEA18", "StudioOrangeBrush", null, entry.Body, 6),
            _ => Event("\uE946", "StudioMutedBrush", null, entry.Body, 0),
        };
    }

    Grid Speaker(FrameworkElement mark, string name, string? tag, LogLine entry)
    {
        var at = entry.At.ToLocalTime();
        var time = Caption(at.ToString("t"), "StudioMutedBrush");
        ToolTipService.SetToolTip(time, at.ToString("f"));
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { Strong(name) } };
        if (tag is not null)
        {
            var words = Caption(tag, "StudioOrangeTextBrush");
            (words.FontWeight, words.FontFamily) = (FontWeights.Bold, (FontFamily)Application.Current.Resources["StudioStrongFont"]);
            head.Children.Add(new Border { Background = Tint("StudioOrangeBrush"), CornerRadius = new CornerRadius(9), Padding = new Thickness(7, 0, 7, 1), Child = words });
        }
        head.Children.Add(time);
        var body = new TextBlock { Style = CommandLook.Style("StudioBody"), IsTextSelectionEnabled = true };
        body.Inlines.Add(RichText.Render(entry.Body));
        return Row(mark, new StackPanel { Spacing = 3, Children = { head, body } }, $"{name}，{at:t}，{entry.Body}");
    }

    Grid Event(string glyph, string brush, string? title, string text, int lines)
    {
        var icon = new FontIcon { Glyph = glyph, FontSize = 14, Foreground = StudioTheme.Brush(this, brush), VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 2, 0, 0) };
        if (glyph == HandedOn) (icon.RenderTransformOrigin, icon.RenderTransform) = (new(0.5, 0.5), new ScaleTransform { ScaleX = -1 });
        var body = Caption(text, "StudioMutedBrush");
        (body.IsTextSelectionEnabled, body.MaxLines, body.TextTrimming, body.TextWrapping) = (true, lines, lines > 0 ? TextTrimming.CharacterEllipsis : TextTrimming.None, TextWrapping.Wrap);
        var words = new StackPanel { Spacing = 2 };
        if (title is not null) words.Children.Add(Strong(title));
        words.Children.Add(body);
        return Row(icon, words, title is null ? text : $"{title}，{text}");
    }

    static Grid Row(FrameworkElement mark, FrameworkElement words, string name)
    {
        Grid.SetColumn(words, 1);
        var row = new Grid { ColumnSpacing = 12, ColumnDefinitions = { new() { Width = new GridLength(Mark) }, new() }, Children = { mark, words } };
        AutomationProperties.SetName(row, name);
        return row;
    }

    static StudioAvatar Avatar(LogSetting with, string id)
    {
        var avatar = new StudioAvatar { VerticalAlignment = VerticalAlignment.Top };
        AutomationProperties.SetAccessibilityView(avatar, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        avatar.Set(with.Art, with.People.GetValueOrDefault(id)?.Look ?? new MemberLook(id, with.Name(id), "", "", null, null, null, null, null), Mark);
        return avatar;
    }

    Border OwnerMark() => new()
    {
        Width = Mark, Height = Mark, CornerRadius = new CornerRadius(Mark / 2), Background = StudioTheme.Brush(this, "StudioWarningBrush"), VerticalAlignment = VerticalAlignment.Top,
        Child = new FontIcon { Glyph = "\uE77B", FontSize = 14, Foreground = StudioTheme.Brush(this, "StudioSurfaceBrush") },
    };

    SolidColorBrush Tint(string brush) => new(StudioColors.WithAlpha(((SolidColorBrush)StudioTheme.Brush(this, brush)).Color, 31));

    TextBlock Strong(string text) => new() { Text = text, Style = CommandLook.Style("StudioCaption"), Foreground = StudioTheme.Brush(this, "StudioInkBrush"), FontWeight = FontWeights.Bold, FontFamily = (FontFamily)Application.Current.Resources["StudioStrongFont"] };
    TextBlock Caption(string text, string brush) => new() { Text = text, Style = CommandLook.Style("StudioCaption"), Foreground = StudioTheme.Brush(this, brush), VerticalAlignment = VerticalAlignment.Center };
}
