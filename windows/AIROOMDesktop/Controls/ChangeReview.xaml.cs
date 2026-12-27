using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Controls;

/// <summary>A file a member added, changed or deleted.</summary>
public sealed record ChangedFile(string Path, string Kind)
{
    public string Glyph => Kind switch { "added" => "\uE710", "deleted" => "\uE738", _ => "\uE70F" };
    public string KindName => Kind switch { "added" => T.Of("新增", "Added"), "deleted" => T.Of("刪除", "Deleted"), _ => T.Of("修改", "Changed") };
}

/// <summary>What there is to review: files in a task copy, or only a round that can be undone.</summary>
/// <param name="Files">May be fewer than <paramref name="Count"/>.</param>
/// <param name="IsCopy">False for a folder that is edited in place.</param>
public sealed record ChangeSet(IReadOnlyList<ChangedFile> Files, int Count, bool IsCopy, bool CanUndo)
{
    public bool IsEmpty => Count == 0 && !CanUndo;
}

/// <summary>One strip about changed files, with the list folded away, and what can be done with them.
/// The page decides what each button does and asks before anything is lost.</summary>
public sealed partial class ChangeReview : UserControl
{
    ChangeSet shown = new([], 0, false, false);
    Windows.UI.Color accent;

    public ChangeReview()
    {
        InitializeComponent();
        Summary.Toggled += () => Details.Visibility = Summary.IsOpen ? Visibility.Visible : Visibility.Collapsed;
        ActualThemeChanged += (_, _) => Paint();
        Loaded += (_, _) => Paint();
    }

    public event Action? ApplyRequested;
    public event Action? UndoRequested;
    public event Action? DiscardRequested;
    /// <summary>The owner wants to see a file before and after.</summary>
    public event Action<ChangedFile>? FileOpened;

    /// <param name="isMainAction">Applying is the filled button of the page right now.</param>
    public void Show(ChangeSet changes, Windows.UI.Color color, bool isMainAction)
    {
        var hasFiles = changes.IsCopy && changes.Count > 0;
        ApplyButton.Style = (Style)Application.Current.Resources[isMainAction ? "StudioSmallPrimaryButton" : "StudioSmallButton"];
        if (changes.Files.SequenceEqual(shown.Files) && changes with { Files = shown.Files } == shown && color == accent && ApplyButton.Content is not null) return;
        (shown, accent) = (changes, color);
        Icon.Glyph = changes.IsCopy ? "\uE8C8" : "\uE77B";
        Plain.Text = !changes.IsCopy ? T.Of("個人資料夾的改動已直接保存。", "Changes in the personal folder are saved directly.")
            : T.Of("目前沒有列出要寫回的變更。", "No changes are listed to apply.");
        Summary.Text = T.Of($"任務副本有 {changes.Count} 個檔案變更，尚未寫回原資料夾", $"{changes.Count} changed files in the task copy, not yet applied");
        Plain.Visibility = hasFiles ? Visibility.Collapsed : Visibility.Visible;
        Summary.Visibility = hasFiles ? Visibility.Visible : Visibility.Collapsed;
        ApplyButton.Content = T.Of("應用到原資料夾", "Apply to original");
        UndoButton.Content = T.Of("撤銷最近一輪", "Undo last round");
        DiscardButton.Content = T.Of("丟棄工作副本", "Discard copy");
        ToolTipService.SetToolTip(UndoButton, T.Of("恢復到這一輪開始前的樣子；已寫回的原檔案也一起恢復", "Restore the state before this round, including files already applied"));
        ApplyButton.Visibility = DiscardButton.Visibility = hasFiles ? Visibility.Visible : Visibility.Collapsed;
        UndoButton.Visibility = changes.CanUndo ? Visibility.Visible : Visibility.Collapsed;
        if (!hasFiles) Summary.IsOpen = false;
        Details.Visibility = Summary.IsOpen ? Visibility.Visible : Visibility.Collapsed;
        Files.Children.Clear();
        foreach (var file in changes.Files) Files.Children.Add(Row(file, opened => FileOpened?.Invoke(opened)));
        if (changes.Count > changes.Files.Count)
            Files.Children.Add(new TextBlock { Text = $"… +{changes.Count - changes.Files.Count}", Style = (Style)Application.Current.Resources["StudioCaption"], Margin = new Thickness(8, 2, 0, 0) });
        Paint();
    }

    /// <summary>Opens the list, as a click on the line does.</summary>
    public bool IsOpen { set { Summary.IsOpen = value; Details.Visibility = value && Summary.Visibility == Visibility.Visible ? Visibility.Visible : Visibility.Collapsed; } }

    /// <summary>A line about one file that shows it before and after. Used by other lists of files too.</summary>
    internal static Button Row(ChangedFile file, Action<ChangedFile> open)
    {
        var resources = Application.Current.Resources;
        var path = new TextBlock { Text = file.Path, Style = (Style)resources["StudioCaption"], FontFamily = new FontFamily("Consolas, Microsoft JhengHei UI"), TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis };
        var row = new Button
        {
            Style = (Style)resources["StudioQuietButton"], Padding = new Thickness(8, 2, 8, 2), MinHeight = 24, HorizontalAlignment = HorizontalAlignment.Left,
            Content = new StackPanel
            {
                Orientation = Orientation.Horizontal, Spacing = 8,
                Children = { new FontIcon { Glyph = file.Glyph, FontSize = 11 }, new TextBlock { Text = file.KindName, Style = (Style)resources["StudioCaption"] }, path },
            },
        };
        AutomationProperties.SetName(row, T.Of($"{file.KindName}：{file.Path}，看修改前後", $"{file.KindName}: {file.Path}, before and after"));
        ToolTipService.SetToolTip(row, T.Of("看修改前後", "See before and after"));
        row.Click += (_, _) => open(file);
        return row;
    }

    void Paint()
    {
        if (accent == default) return;
        Face.Background = new SolidColorBrush(StudioColors.WithAlpha(accent, 26));
        Icon.Foreground = new SolidColorBrush(accent);
    }

    void OnApply(object sender, RoutedEventArgs args) => ApplyRequested?.Invoke();
    void OnUndo(object sender, RoutedEventArgs args) => UndoRequested?.Invoke();
    void OnDiscard(object sender, RoutedEventArgs args) => DiscardRequested?.Invoke();
}

/// <summary>Dialogs about changed files.</summary>
internal static class ChangeDialogs
{
    internal static async Task<bool> KeepOriginals(XamlRoot root, WriteSelection review)
    {
        var kept = string.Join("\n\n", review.Kept.Select(item => $"{item.Path}\n{item.Reason}"));
        var pending = string.Join("\n", review.Remaining.Select(item => $"{new ChangedFile(item.Path, item.Kind).KindName}　{item.Path}"));
        var next = review.Remaining.Count == 0
            ? T.Of("沒有其他檔案要寫入。", "No other files will be written.")
            : T.Of($"僅寫入以下 {review.Remaining.Count} 項", $"Write only these {review.Remaining.Count} changes") + "\n" + pending;
        var content = new TextBlock
        {
            Text = T.Of("以下原檔會保留。取消會停止整輪寫入。", "These originals will be kept. Cancel to stop the entire write.") +
                "\n\n" + kept + "\n\n" + next,
            TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, MaxWidth = 460
        };
        var dialog = new ContentDialog
        {
            Title = T.Of("要跳過這些受保護的刪除嗎？", "Skip these protected deletions?"),
            Content = new ScrollViewer { MaxHeight = 320, Content = content },
            PrimaryButtonText = review.Action, CloseButtonText = T.Of("取消", "Cancel"), DefaultButton = ContentDialogButton.Close
        };
        return await Dialogs.Show(dialog, root) == ContentDialogResult.Primary;
    }

    /// <summary>A file before and after, side by side.</summary>
    public static async Task ShowSides(XamlRoot root, string path, string before, string after)
    {
        var sides = new Grid
        {
            // As large as the window lets a dialog be, up to this.
            ColumnSpacing = 14, Width = Math.Clamp(root.Size.Width - 120, 320, 820), Height = Math.Clamp(root.Size.Height - 280, 160, 420),
            ColumnDefinitions = { new() { Width = new GridLength(1, GridUnitType.Star) }, new() { Width = new GridLength(1, GridUnitType.Star) } },
        };
        foreach (var (index, title, text) in new[] { (0, T.Of("修改前", "Before"), before), (1, T.Of("修改後", "After"), after) })
        {
            var side = new Grid { RowSpacing = 6, RowDefinitions = { new() { Height = GridLength.Auto }, new() } };
            side.Children.Add(new TextBlock { Text = title, Style = (Style)Application.Current.Resources["StudioBodyStrong"] });
            var well = new Border
            {
                Style = (Style)Application.Current.Resources["StudioWell"], Padding = new Thickness(0),
                Child = new ScrollViewer
                {
                    Padding = new Thickness(12, 10, 12, 10), HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                    Content = new TextBlock { Text = text, FontFamily = new FontFamily("Consolas, Microsoft JhengHei UI"), FontSize = 12, IsTextSelectionEnabled = true },
                },
            };
            AutomationProperties.SetName(well, title);
            Grid.SetRow(well, 1);
            side.Children.Add(well);
            Grid.SetColumn(side, index);
            sides.Children.Add(side);
        }
        var dialog = new ContentDialog { Title = T.Of($"變更審查：{path}", $"Change review: {path}"), Content = sides, CloseButtonText = T.Of("關閉", "Close"), DefaultButton = ContentDialogButton.Close };
        dialog.Resources["ContentDialogMaxWidth"] = 900d;
        await Dialogs.Show(dialog, root);
    }

    /// <summary>Which files of a round that was cut off go back. Null when the owner cancels.</summary>
    public static async Task<IReadOnlyList<string>?> ChooseFiles(XamlRoot root, IReadOnlyList<ChangedFile> files)
    {
        var list = new StackPanel();
        var dialog = new ContentDialog
        {
            Title = T.Of("選擇要撤銷的檔案", "Choose files to undo"),
            Content = new StackPanel
            {
                Spacing = 12, Width = 460,
                Children =
                {
                    new TextBlock
                    {
                        Style = (Style)Application.Current.Resources["StudioSubtitle"],
                        Text = T.Of("這一輪曾中斷，清單也可能包含 App 關閉期間的變更。", "This round was interrupted. The list may include changes made while the app was closed."),
                    },
                    new ScrollViewer { MinHeight = 110, MaxHeight = 300, Content = list },
                },
            },
            PrimaryButtonText = T.Of("撤銷選取的檔案", "Undo selected files"),
            CloseButtonText = T.Of("取消", "Cancel"),
            DefaultButton = ContentDialogButton.Close,
            PrimaryButtonStyle = (Style)Application.Current.Resources["StudioDangerButton"],
            IsPrimaryButtonEnabled = false,
        };
        var chosen = new List<string>();
        foreach (var file in files)
        {
            var action = file.Kind == "added" ? T.Of("刪除", "Remove") : T.Of("還原", "Restore");
            var box = new CheckBox { Content = new TextBlock { Text = $"{action} · {file.Path}", TextWrapping = TextWrapping.Wrap } };
            box.Checked += (_, _) => { chosen.Add(file.Path); dialog.IsPrimaryButtonEnabled = true; };
            box.Unchecked += (_, _) => { chosen.Remove(file.Path); dialog.IsPrimaryButtonEnabled = chosen.Count > 0; };
            list.Children.Add(box);
        }
        return await Dialogs.Show(dialog, root) == ContentDialogResult.Primary ? chosen : null;
    }
}
