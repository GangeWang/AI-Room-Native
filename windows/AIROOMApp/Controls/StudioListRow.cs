using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOMApp.Controls;

internal static class StudioListRow
{
    public static ListViewItem Create(Guid id, string title, string subtitle)
    {
        var item = new ListViewItem
        {
            Tag = id,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Content = new StackPanel
            {
                Spacing = 2,
                Padding = new Thickness(0, 4, 0, 4),
                Children =
                {
                    new TextBlock
                    {
                        Text = title, FontSize = 14, FontWeight = FontWeights.SemiBold,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    },
                    new TextBlock
                    {
                        Text = subtitle, FontSize = 12, Opacity = 0.76,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    },
                },
            },
        };
        AutomationProperties.SetName(item, $"{title}，{subtitle}");
        ToolTipService.SetToolTip(item, title);
        return item;
    }
}
