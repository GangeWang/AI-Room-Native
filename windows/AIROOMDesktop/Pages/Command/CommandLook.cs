using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>The words and tones for a room's saved states, and the few ways its parts are written.</summary>
internal static class CommandLook
{
    public static readonly FontFamily Code = new("Consolas, Microsoft JhengHei UI");

    public static (string Text, StudioTone Tone) Room(string status, bool isBranched) => status switch
    {
        "preparing" => (isBranched ? T.Of("準備中", "Preparing") : T.Of("還沒開始", "Not started"), StudioTone.Neutral),
        "running" => (T.Of("進行中", "Running"), StudioTone.Violet),
        "paused" => (T.Of("已暫停", "Paused"), StudioTone.Warning),
        "finished" => (T.Of("已完成", "Finished"), StudioTone.Moss),
        _ => (T.Of("已結束", "Ended"), StudioTone.Neutral),
    };

    public static (string Text, StudioTone Tone) Task(string status) => status switch
    {
        "queued" => (T.Of("排隊中", "Queued"), StudioTone.Neutral),
        "running" => (T.Of("執行中", "Running"), StudioTone.Violet),
        "waitingQuota" => (T.Of("等額度", "Waiting for quota"), StudioTone.Warning),
        "done" => (T.Of("完成", "Done"), StudioTone.Moss),
        "failed" => (T.Of("失敗", "Failed"), StudioTone.Danger),
        "interrupted" => (T.Of("已中斷", "Interrupted"), StudioTone.Warning),
        _ => (T.Of("已中止", "Cancelled"), StudioTone.Neutral),
    };

    public static (string Text, StudioTone Tone) Decision(string decision) => decision switch
    {
        "approved" => (T.Of("已核准", "Approved"), StudioTone.Moss),
        "rejected" => (T.Of("已拒絕", "Rejected"), StudioTone.Danger),
        _ => (T.Of("已失效", "Expired"), StudioTone.Neutral),
    };

    public static string Budget(int used, int limit) => limit == 0
        ? T.Of($"已用 {used} 次（無上限）", $"{used} calls (no limit)")
        : T.Of($"已用 {used}／{limit} 次", $"{used} of {limit} calls");

    /// <summary>The name of the brush for a mark of this tone.</summary>
    public static string Mark(StudioTone tone) => tone == StudioTone.Neutral ? "StudioSlateBrush" : $"Studio{tone}Brush";

    public static Style Style(string key) => (Style)Application.Current.Resources[key];
    public static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;

    public static StackPanel Label(string glyph, string text) => new()
    {
        Orientation = Orientation.Horizontal, Spacing = 6,
        Children = { new FontIcon { Glyph = glyph, FontSize = 12 }, new TextBlock { Text = text } },
    };

    /// <summary>A button with an icon beside its words has no name of its own.</summary>
    public static void Name(Button button, string glyph, string text, string? tip = null)
    {
        button.Content = Label(glyph, text);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, text);
        ToolTipService.SetToolTip(button, tip);
    }
}
