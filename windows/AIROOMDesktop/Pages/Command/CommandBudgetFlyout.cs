using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>Changes a room's limit, 0 for none. One below what is used pauses the room at its next call.</summary>
internal sealed class CommandBudgetFlyout
{
    readonly CommandBudgetBox box = new();
    readonly TextBlock explanation = new() { Style = CommandLook.Style("StudioCaption") };
    int used, limit;

    public CommandBudgetFlyout(Func<int, Task<bool>> apply)
    {
        box.Words = value => value == 0 ? T.Of("無上限", "No limit") : T.Of("次呼叫", "calls");
        // Not the default button: Enter in the number only takes the number.
        var button = new Button { Content = T.Of("套用", "Apply"), Style = CommandLook.Style("StudioPrimaryButton"), HorizontalAlignment = HorizontalAlignment.Right };
        box.Changed += () => button.IsEnabled = box.Value is not null;
        button.Click += async (_, _) => { if (box.Value is { } value && await apply(value)) Flyout!.Hide(); };
        Flyout = new Flyout
        {
            Placement = FlyoutPlacementMode.BottomEdgeAlignedLeft,
            Content = new StackPanel
            {
                Width = 270, Spacing = 12,
                Children = { new TextBlock { Text = T.Of("預算", "Budget"), Style = CommandLook.Style("StudioBodyStrong") }, box, explanation, button },
            },
        };
        AutomationProperties.SetName(Flyout.Content, T.Of("預算", "Budget"));
        Flyout.Opening += (_, _) => { box.Set(limit); Explain(); };
    }

    public Flyout Flyout { get; }

    public void Show(int used, int limit)
    {
        (this.used, this.limit) = (used, limit);
        if (Flyout.IsOpen) Explain();
    }

    void Explain() => explanation.Text = T.Of($"已用 {used} 次。指揮官每收到一則訊息、每開始一個任務，各算一次。", $"{used} used. Each message to the commander and each task start counts once.");
}
