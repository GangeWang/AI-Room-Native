using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>The few kinds of text the cards of a project are made of.</summary>
internal static class ProjectTexts
{
    public static TextBlock Of(string style, string text = "") => new() { Text = text, Style = (Style)Application.Current.Resources[style] };
    public static TextBlock Caption(string text = "") => Of("StudioCaption", text);

    /// <summary>A name in a small row: caption size, but in ink and bold.</summary>
    public static TextBlock Name(string text = "")
    {
        var block = Of("StudioBodyStrong", text);
        (block.FontSize, block.LineHeight) = (12, 17);
        return block;
    }

    /// <summary>File names on one line; the whole list is in the tip.</summary>
    public static TextBlock Files(IReadOnlyList<string> files)
    {
        var block = Caption(string.Join(T.Of("、", ", "), files));
        (block.FontFamily, block.TextWrapping, block.TextTrimming) = (new FontFamily("Consolas, Microsoft JhengHei UI"), TextWrapping.NoWrap, TextTrimming.CharacterEllipsis);
        ToolTipService.SetToolTip(block, string.Join("\n", files));
        return block;
    }
}
