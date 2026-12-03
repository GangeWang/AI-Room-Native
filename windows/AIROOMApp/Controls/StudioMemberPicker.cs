using AIROOMApp.ViewModels;
using AIROOMCore;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;

namespace AIROOMApp.Controls;

/// <summary>Avatar toggles with the member's name and native keyboard selection.</summary>
public sealed class StudioMemberPicker : ContentControl
{
    readonly List<(MemberID Member, ToggleButton Button)> members = [];

    public StudioMemberPicker(WorkbenchModel model)
    {
        var panel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        foreach (var member in model.EnabledMemberIDs)
        {
            var name = model.MemberName(member);
            var card = model.Card(member);
            var (art, crop) = model.AvatarOrPortrait(card);
            var avatar = new StudioAvatar();
            avatar.Set(member, name, card?.Color, 34, art, crop, null, null, false, showsStatus: false);
            var check = new Border
            {
                Background = (Brush)Application.Current.Resources["StudioPrimaryFillBrush"],
                CornerRadius = new CornerRadius(7),
                Width = 14,
                Height = 14,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Bottom,
                Child = new TextBlock
                {
                    Text = "✓", FontSize = 10, HorizontalAlignment = HorizontalAlignment.Center,
                    Foreground = (Brush)Application.Current.Resources["StudioPrimaryTextBrush"],
                },
            };
            var portrait = new Grid
            {
                HorizontalAlignment = HorizontalAlignment.Center,
                Children = { avatar, check },
            };
            var label = new TextBlock
            {
                Text = name,
                FontSize = 12,
                TextAlignment = TextAlignment.Center,
                TextTrimming = TextTrimming.CharacterEllipsis,
                MaxLines = 1,
            };
            var button = new ToggleButton
            {
                IsChecked = true,
                Width = 78,
                Padding = new Thickness(6),
                Content = new StackPanel { Spacing = 4, Children = { portrait, label } },
            };
            var brushes = Application.Current.Resources;
            button.Resources["ToggleButtonBackgroundChecked"] = brushes["StudioSurfaceBrush"];
            button.Resources["ToggleButtonBackgroundCheckedPointerOver"] = brushes["StudioElevatedBrush"];
            button.Resources["ToggleButtonBackgroundCheckedPressed"] = brushes["StudioWellBrush"];
            button.Resources["ToggleButtonForegroundChecked"] = brushes["StudioInkBrush"];
            button.Resources["ToggleButtonForegroundCheckedPointerOver"] = brushes["StudioInkBrush"];
            button.Resources["ToggleButtonForegroundCheckedPressed"] = brushes["StudioInkBrush"];
            AutomationProperties.SetName(button, name);
            ToolTipService.SetToolTip(button, name);
            void OnSelectionChanged(object sender, RoutedEventArgs args)
            {
                var selected = button.IsChecked == true;
                check.Visibility = selected ? Visibility.Visible : Visibility.Collapsed;
                avatar.Opacity = selected ? 1 : 0.58;
                SelectionChanged?.Invoke(this, EventArgs.Empty);
            }
            button.Checked += OnSelectionChanged;
            button.Unchecked += OnSelectionChanged;
            members.Add((member, button));
            panel.Children.Add(button);
        }
        Content = new ScrollViewer
        {
            Content = panel,
            MaxWidth = 344,
            HorizontalAlignment = HorizontalAlignment.Left,
            HorizontalScrollMode = ScrollMode.Enabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollMode = ScrollMode.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
        };
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
    }

    public event EventHandler? SelectionChanged;
    public List<MemberID> SelectedMembers =>
        members.Where(item => item.Button.IsChecked == true).Select(item => item.Member).ToList();
}
