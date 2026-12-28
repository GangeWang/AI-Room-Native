using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Controls;

/// <summary>A file or folder that members do not get. `DeskFolders.Withheld` in AIROOMHostKit.</summary>
public sealed record WithheldFile(string Path, bool IsDirectory, string Reason, bool CanRelease, bool IsReleased);
public sealed record WithheldSet(bool IsLooking, string? Problem, IReadOnlyList<WithheldFile> Files);

/// <summary>What a work copy of a folder leaves out, so that a missing file is never silent. The owner can
/// release those that were only held back for what is in them. Port of the Mac's WithheldFilesNotice.</summary>
public sealed partial class WithheldFiles : UserControl
{
    readonly StudioDisclosure summary = new();
    readonly StackPanel rows = new() { Spacing = 2 }, details, looking;
    readonly TextBlock explanation = new() { Style = (Style)Application.Current.Resources["StudioCaption"] };
    readonly TextBlock lookingText = new() { Style = (Style)Application.Current.Resources["StudioCaption"], VerticalAlignment = VerticalAlignment.Center };
    readonly TextBlock problem = new() { Style = (Style)Application.Current.Resources["StudioCaption"] };
    IReadOnlyList<WithheldFile> shown = [];
    bool canChange;

    public WithheldFiles()
    {
        IsTabStop = false;
        details = new StackPanel { Spacing = 6, Margin = new Thickness(18, 4, 0, 0), Children = { new ScrollViewer { MaxHeight = 150, Content = rows, Padding = new Thickness(0, 0, 14, 0) }, explanation } };
        looking = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { new ProgressRing { Width = 14, Height = 14, MinWidth = 14, MinHeight = 14 }, lookingText } };
        Content = new StackPanel { Children = { looking, problem, summary, details } };
        summary.Toggled += () => details.Visibility = summary.IsOpen ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>The owner gives a file to members after all, or takes it back.</summary>
    public event Action<string, bool>? ReleaseChanged;

    /// <summary>Without a set, or with nothing in it, the control takes no room.</summary>
    public void Show(WithheldSet? set, bool canRelease)
    {
        var files = set is { IsLooking: false, Problem: null } ? set.Files : [];
        Visibility = set is null || !set.IsLooking && set.Problem is null && files.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        looking.Visibility = set is { IsLooking: true } ? Visibility.Visible : Visibility.Collapsed;
        lookingText.Text = T.Of("正在檢查資料夾裡有哪些檔不能給成員…", "Checking which files members won't get…");
        problem.Visibility = set?.Problem is null ? Visibility.Collapsed : Visibility.Visible;
        problem.Text = T.Of("無法檢查這個資料夾：", "Can't check this folder: ") + set?.Problem;
        summary.Visibility = files.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        details.Visibility = files.Count > 0 && summary.IsOpen ? Visibility.Visible : Visibility.Collapsed;
        if (files.SequenceEqual(shown) && canRelease == canChange) return;
        (shown, canChange) = (files, canRelease);
        int kept = files.Count(file => !file.IsReleased), releasable = files.Count(file => file.CanRelease), released = files.Count - kept;
        summary.Text = T.Of($"副本會略過 {kept} 項，成員看不到它們", $"Copies leave out {kept} items; members won't see them") + (releasable == 0 ? ""
            : released == 0 ? T.Of($"（其中 {releasable} 個可以放行）", $" ({releasable} can be released)")
            : T.Of($"（其中 {releasable} 個可以放行，已放行 {released} 個）", $" ({releasable} can be released, {released} released)"));
        summary.Ink = kept > 0 ? "StudioWarningTextBrush" : "StudioMutedBrush";
        explanation.Text = T.Of("放行是依檔案內容記住的：檔案一改就要重新放行，而且只影響之後建立的副本。機密檔名（.env、金鑰…）一律不給。",
            "A release is tied to the file's content: change the file and it must be released again. It applies to copies made from now on. Sensitive names (.env, keys…) are never given.");
        rows.Children.Clear();
        foreach (var file in files) rows.Children.Add(Row(file));
    }

    Grid Row(WithheldFile file)
    {
        var caption = (Style)Application.Current.Resources["StudioCaption"];
        var path = new TextBlock
        {
            Text = file.Path + (file.IsDirectory ? "/" : ""), Style = caption, FontFamily = new FontFamily("Consolas, Microsoft JhengHei UI"), TextWrapping = TextWrapping.NoWrap,
            TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center,
        };
        ToolTipService.SetToolTip(path, file.Path);
        var reason = new TextBlock { Text = Reason(file.Reason), Style = caption, VerticalAlignment = VerticalAlignment.Center };
        var row = new Grid
        {
            ColumnSpacing = 8, MinHeight = 24,
            ColumnDefinitions = { new() { Width = GridLength.Auto }, new() { Width = new GridLength(1, GridUnitType.Star) }, new() { Width = GridLength.Auto }, new() { Width = GridLength.Auto } },
        };
        FrameworkElement end;
        if (file.CanRelease)
        {
            var give = T.Of("照樣給成員", "Give anyway");
            var box = new CheckBox { Content = new TextBlock { Text = give, Style = caption }, IsChecked = file.IsReleased, IsEnabled = canChange, MinWidth = 0, MinHeight = 24, Padding = new Thickness(6, 3, 0, 0) };
            AutomationProperties.SetName(box, $"{give}：{file.Path}");
            box.Click += (_, _) =>
            {
                // The mark changes when the host says so.
                box.IsChecked = file.IsReleased;
                ReleaseChanged?.Invoke(file.Path, !file.IsReleased);
            };
            end = box;
        }
        else
        {
            var never = T.Of("這類檔案一律不給成員", "Never given to members");
            end = new FontIcon { Glyph = "\uE72E", FontSize = 12 };
            ToolTipService.SetToolTip(end, never);
            AutomationProperties.SetName(end, never);
        }
        FrameworkElement[] parts = [new FontIcon { Glyph = file.IsDirectory ? "\uE8B7" : "\uE8A5", FontSize = 12, Width = 14 }, path, reason, end];
        for (var index = 0; index < parts.Length; index++)
        {
            Grid.SetColumn(parts[index], index);
            row.Children.Add(parts[index]);
        }
        return row;
    }

    static string Reason(string reason) => reason switch
    {
        "sensitivePath" => T.Of("機密檔名或資料夾", "Sensitive name or folder"),
        "secretContent" => T.Of("內容像金鑰或密碼", "Looks like a key or password"),
        "tooLargeToScan" => T.Of("太大無法檢查", "Too large to check"),
        _ => T.Of("相依套件或工具資料夾", "Dependencies or tool folder"),
    };
}
