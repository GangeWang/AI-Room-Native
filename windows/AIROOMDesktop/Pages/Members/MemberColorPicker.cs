using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>The member's color: a few to choose from, any other, or back to the one they came with.</summary>
internal sealed partial class MemberColorPicker : UserControl
{
    static readonly string[] Offered = ["#d9692f", "#7b6fd6", "#3c66d9", "#2b8a98", "#a35bdb", "#c2456b", "#3f8a5c", "#b8862b", "#5e6b7a"];

    readonly Dictionary<string, Ellipse> marks = [];
    readonly Border customFace = new() { Width = 40, Height = 16, CornerRadius = new CornerRadius(8) };
    readonly ColorPicker picker = new()
    {
        IsAlphaEnabled = false, IsMoreButtonVisible = false, IsColorChannelTextInputVisible = false, IsHexInputVisible = true, ColorSpectrumShape = ColorSpectrumShape.Box,
    };
    readonly DropDownButton custom;
    readonly Button original = new() { Style = (Style)Application.Current.Resources["StudioSmallButton"], Height = 32 };
    MemberEditing editing = null!;
    DraggedValue<string> drag = null!;
    MemberCard? card;
    bool isShowing;

    public MemberColorPicker()
    {
        custom = new DropDownButton { Content = customFace, Padding = new Thickness(8, 4, 8, 4), Height = 32 };
    }

    public void Attach(MemberEditing editing)
    {
        this.editing = editing;
        drag = new DraggedValue<string>(DispatcherQueue, editing, color => Save(card?.Id, color));
        // The first circle lines up with the label, not its larger button.
        var row = new StudioWrapPanel { Spacing = 6, Margin = new Thickness(-6, 0, 0, 0) };
        foreach (var color in Offered) row.Children.Add(Swatch(color));
        custom.Flyout = new Flyout { Content = picker };
        custom.Flyout.Closed += (_, _) => _ = drag.Flush();
        picker.ColorChanged += (_, args) => { if (!isShowing) drag.Change($"#{args.NewColor.R:x2}{args.NewColor.G:x2}{args.NewColor.B:x2}"); };
        AutomationProperties.SetName(custom, T.Of("自訂顏色", "Custom color"));
        ToolTipService.SetToolTip(custom, T.Of("自訂顏色", "Custom color"));
        original.Content = T.Of("用回原本顏色", "Use the original color");
        original.Click += (_, _) => _ = Save(card?.Id, "");
        row.Children.Add(custom);
        row.Children.Add(original);
        Content = new StackPanel
        {
            Spacing = 6,
            Children = { new TextBlock { Text = T.Of("代表色", "Color"), Style = (Style)Application.Current.Resources["StudioBodyStrong"] }, row },
        };
    }

    public void Show(MemberCard card, bool canEdit)
    {
        this.card = card;
        IsEnabled = canEdit;
        foreach (var (color, mark) in marks)
        {
            var isChosen = string.Equals(color, card.Color, StringComparison.OrdinalIgnoreCase);
            mark.Opacity = isChosen ? 1 : 0;
            AutomationProperties.SetItemStatus((Button)mark.Tag, isChosen ? T.Of("使用中", "In use") : "");
        }
        original.Visibility = card.Color.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        customFace.Background = MemberColors.Brush(card.Look);
        if (drag.IsPending || custom.Flyout.IsOpen) return;
        isShowing = true;
        picker.Color = MemberColors.Of(card.Look);
        isShowing = false;
    }

    Button Swatch(string color)
    {
        // The mark is ink, not the color: a chosen color has to be seen without telling colors apart.
        var mark = new Ellipse { Width = 28, Height = 28, StrokeThickness = 2, Opacity = 0 };
        void Paint() => mark.Stroke = StudioTheme.Brush(mark, "StudioInkBrush");
        mark.Loaded += (_, _) => Paint();
        mark.ActualThemeChanged += (_, _) => Paint();
        var face = new Ellipse { Width = 20, Height = 20, Fill = new SolidColorBrush(StudioColors.ParseHex(color)) };
        var button = new Button { Style = (Style)Application.Current.Resources["StudioIconButton"], Content = new Grid { Children = { face, mark } } };
        AutomationProperties.SetName(button, T.Of($"代表色 {color}", $"Color {color}"));
        button.Click += (_, _) => _ = Save(card?.Id, color);
        mark.Tag = button;
        marks[color] = mark;
        return button;
    }

    async Task Save(string? agent, string color)
    {
        if (agent is not null) await editing.Save("members.color", new { agent, value = color });
    }
}
