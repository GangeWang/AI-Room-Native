using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOMApp.Controls;

static class WithheldFilesNotice
{
    internal static Expander? Create(IEnumerable<string> paths)
    {
        var files = paths.Distinct(StringComparer.OrdinalIgnoreCase).Order().ToArray();
        if (files.Length == 0) return null;
        var listed = string.Join(Environment.NewLine, files.Take(20));
        if (files.Length > 20) listed += $"\n其餘 {files.Length - 20} 項";
        return new Expander
        {
            Header = $"副本省略了 {files.Length} 個可能含機密的項目",
            Content = new ScrollViewer
            {
                MaxHeight = 180,
                Content = new TextBlock
                {
                    Text = listed, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true,
                },
            },
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };
    }
}
