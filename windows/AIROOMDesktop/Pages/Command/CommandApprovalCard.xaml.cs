using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>Something the room must not do without the owner. No button of it is ever a default one, and the
/// answer names what was on the card. A budget card has its own number: with no more budget the room would
/// only stop again. A branch goes back through its own view, where the owner sees what leaves.</summary>
internal sealed partial class CommandApprovalCard : UserControl
{
    RoomApproval? approval;
    RoomState? room;
    bool canEdit, canDeliver;

    public CommandApprovalCard()
    {
        InitializeComponent();
        BudgetLabel.Text = T.Of("新預算", "New budget");
        Budget.Label = BudgetLabel.Text;
        Budget.Words = limit => limit == 0 ? T.Of("無上限", "No limit") : T.Of($"已用 {room?.Used ?? 0}", $"{room?.Used ?? 0} used");
        Budget.Changed += ShowButtons;
        AutomationProperties.SetName(Ring, T.Of("正在處理", "Working"));
    }

    /// <summary>The owner's answer: whether to allow it, and the new limit of a budget.</summary>
    public event Action<RoomApproval, bool, int?>? Decided;
    public event Action? ReviewRequested;

    bool IsBudget => approval?.Kind == "budget";
    bool IsHandBack => approval?.Kind == "handBack";

    /// <param name="isMain">Only one card has the filled button.</param>
    public void Show(RoomApproval next, RoomState state, RoomPerson? from, ArtStore art, bool isMain, bool canEdit, bool canDeliver)
    {
        var isNew = approval is null;
        (approval, room, this.canEdit, this.canDeliver) = (next, state, canEdit, canDeliver);
        Icon.Glyph = IsBudget ? "\uEC4A" : "\uEA18";
        TitleText.Text = next.Title;
        ReasonText.Text = next.Reason;
        From.Visibility = CommandLook.When(from is not null);
        if (from is not null)
        {
            MemberName.Text = from.Name;
            Avatar.Visibility = CommandLook.When(from.Look is not null);
            if (from.Look is { } look) Avatar.Set(art, look, 18, showsStatus: false);
        }
        MessageWell.Visibility = CommandLook.When(next.Message is { Length: > 0 });
        MessageText.Text = next.Message ?? "";
        AutomationProperties.SetName(MessageText, T.Of("成員的說明：", "The member's note: ") + next.Message);
        BudgetRow.Visibility = CommandLook.When(IsBudget);
        if (isNew) Budget.Set(state.Limit == 0 ? 0 : state.Limit + 20);
        RefuseButton.Content = IsHandBack ? T.Of("先不要", "Not Now") : IsBudget ? T.Of("維持暫停", "Stay paused") : T.Of("拒絕", "Reject");
        ToolTipService.SetToolTip(RefuseButton, IsHandBack ? T.Of("指揮室繼續，分支留在 WIP 區。", "The room goes on and the branch stays in the worktree.") : null);
        AcceptButton.Content = IsHandBack ? T.Of("查看並交回…", "Review and Hand Back…") : IsBudget ? T.Of("調高並繼續", "Raise and continue") : T.Of("核准", "Approve");
        AcceptButton.Style = CommandLook.Style(isMain ? "StudioPrimaryButton" : "StudioButton");
        // Several cards have the same words on their buttons.
        AutomationProperties.SetName(RefuseButton, $"{RefuseButton.Content}：{next.Title}");
        AutomationProperties.SetName(AcceptButton, $"{AcceptButton.Content}：{next.Title}");
        ShowButtons();
    }

    void ShowButtons()
    {
        if (approval is null || room is null) return;
        var isFree = canEdit && !approval.IsDeciding;
        Ring.IsActive = approval.IsDeciding;
        Ring.Visibility = CommandLook.When(approval.IsDeciding);
        Budget.IsEnabled = isFree;
        RefuseButton.IsEnabled = isFree;
        AcceptButton.IsEnabled = isFree && (!IsHandBack || canDeliver) && (!IsBudget || Budget.Value is { } limit && (limit == 0 || limit > room.Used));
    }

    void OnRefuse(object sender, RoutedEventArgs args) { if (approval is { } shown) Decided?.Invoke(shown, false, null); }

    void OnAccept(object sender, RoutedEventArgs args)
    {
        if (approval is not { } shown) return;
        if (IsHandBack) ReviewRequested?.Invoke();
        else Decided?.Invoke(shown, true, IsBudget ? Budget.Value : null);
    }
}
