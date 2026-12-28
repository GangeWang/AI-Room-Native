using AIROOM.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;

namespace AIROOM.Pictures;

/// <summary>Check the actual WinUI layout, including rows hidden by fixed footers.</summary>
internal static class ViewportChecks
{
    // Settings is a single scrolling page. Capture the requested panel rather
    // than drawing just the same name and language fields for every sample.
    internal static async Task PositionSettings(FrameworkElement root, string sample)
    {
        if (sample == "settings-restore-question") return;
        if (Find<Frame>(root, "ContentFrame").Content is not Page { Content: ScrollViewer scroll } page)
            throw new InvalidOperationException($"No scrollable settings page for {sample}.");

        var target = sample switch
        {
            "settings-storage-empty" => StoragePanel("Backups"),
            "settings-storage-preview" or "settings-storage-unreadable" =>
                Find<FrameworkElement>(StoragePanel("Backups"), "Preview"),
            "settings-import-preview" => Find<FrameworkElement>(StoragePanel("Portable"), "Preview"),
            _ => Find<FrameworkElement>(page, "Tabs")
        };
        var before = Bounds(scroll, target);
        if (target.Visibility != Visibility.Visible || before.Height <= 0)
            throw new InvalidOperationException($"Missing settings section for {sample}.");
        var y = Math.Clamp(scroll.VerticalOffset + before.Top - 24, 0, scroll.ScrollableHeight);
        scroll.ChangeView(null, y, null, disableAnimation: true);
        for (var i = 0; i < 20 && Math.Abs(scroll.VerticalOffset - y) > 1; i++) await Task.Delay(20);
        scroll.UpdateLayout();
        var after = Bounds(scroll, target);
        if (after.Top < -1 || after.Top + Math.Min(120, after.Height) > scroll.ActualHeight + 1)
            throw new InvalidOperationException($"Could not show the start of {sample}.");
        Log.Write($"Settings position {sample} at {scroll.VerticalOffset:F0}.");

        FrameworkElement StoragePanel(string name) =>
            Find<FrameworkElement>(Find<FrameworkElement>(page, "Storage"), name);
    }

    // Run after saving the PNG. A scroll used to check reachability must not
    // silently turn a preview of the first screen into a preview of the second.
    internal static async Task Verify(FrameworkElement root, string sample)
    {
        if (!sample.StartsWith("project-write-", StringComparison.Ordinal) &&
            sample is not ("desk-compare-blocked" or "desk-compare-english" or "desk-compare-unavailable" or
            "desk-replying" or "empty-live" or "live-before-english" or "live-before-show" or
            "roundtable-preparing" or "roundtable-reveal" or "roundtable-discussing" or "roundtable-confirmed" or
            "projects-writer-none" or "projects-writer-round" or "projects-writer-summary" or "projects-writer-menu" or
            "projects-running-here" or "projects-running-elsewhere" or
            "projects-acceptance" or "projects-change-plan" or
            "projects-quota" or "schedules-list" or "schedules-empty")) return;

        var page = Find<Frame>(root, "ContentFrame").Content as FrameworkElement
            ?? throw new InvalidOperationException($"No page in {sample}.");
        switch (sample)
        {
            case "projects-running-here":
            case "projects-running-elsewhere":
                VerifyProjectControls(Find<FrameworkElement>(page, "Header"), sample == "projects-running-here");
                VerifyRoundProgress(page);
                break;
            case "desk-compare-blocked":
            case "desk-compare-english":
            case "desk-compare-unavailable":
                bool unavailable = sample == "desk-compare-unavailable";
                var notice = Find<AIROOM.Desktop.Controls.StudioNotice>(page, "ComparisonNotice");
                var comparison = Find<FrameworkElement>(page, "Comparison");
                RequireVisible(page, comparison);
                if (!notice.Text.Contains(unavailable ? "work" : ".env", StringComparison.Ordinal) ||
                    !notice.Text.Contains(sample == "desk-compare-english" ? "Changes are unknown" : "尚未確認變更", StringComparison.Ordinal) ||
                    Find<FrameworkElement>(page, "Changes").Visibility != Visibility.Collapsed)
                    throw new InvalidOperationException("A failed comparison must hide the previous changes and explain why.");
                foreach (var name in new[] { "ShowCopy", "CompareAgain", "UndoCopy", "DiscardCopy", "SendButton" })
                {
                    var button = Find<Button>(page, name);
                    if (unavailable && name == "UndoCopy")
                    {
                        if (button.Visibility != Visibility.Collapsed) throw new InvalidOperationException("Unsafe undo action.");
                        continue;
                    }
                    RequireVisible(page, button);
                    bool enabled = name != "DiscardCopy" || !unavailable;
                    if (name != "SendButton" && button.IsEnabled != enabled)
                        throw new InvalidOperationException($"Unexpected comparison action state for {name}.");
                }
                break;
            case "desk-replying":
                var member = Find<TextBlock>(page, "MemberName");
                if (member.IsTextTrimmed) throw new InvalidOperationException($"{sample}: the member name is cut off.");
                var footer = Find<FrameworkElement>(page, "Footer");
                foreach (var name in new[] { "TermsText", "StopButton", "SendButton" })
                    RequireVisible(footer, Find<FrameworkElement>(page, name));
                break;
            case "empty-live":
            case "live-before-english":
            case "live-before-show":
                var top = Find<ScrollViewer>(page, "TopScroll");
                var header = Find<FrameworkElement>(page, "Header");
                RequireVisible(top, Find<Button>(header, "Start"));
                RequireVisible(top, Find<TextBlock>(header, "Guide"));
                VerifyLiveHint(page, top);
                await Reach(top, Find<NumberBox>(header, "Minutes"));
                break;
            case "roundtable-preparing":
            case "roundtable-reveal":
            case "roundtable-discussing":
            case "roundtable-confirmed":
                await VerifyRoundtable(page, sample);
                break;
            case "schedules-empty":
                if (Find<Button>(page, "ShowSchedulesButton").Visibility != Visibility.Collapsed)
                    throw new InvalidOperationException("Unexpected shortcut with an empty list.");
                break;
            case "schedules-list":
                var jump = Find<Button>(page, "ShowSchedulesButton");
                RequireVisible(page, jump);
                // Exercise the actual shortcut on a recorded sample, not the system's scheduler.
                ((IInvokeProvider)new ButtonAutomationPeer(jump)).Invoke();
                var title = Find<TextBlock>(page, "ListTitle");
                for (var i = 0; i < 50 && Bounds(page, title).Top > 48; i++) await Task.Delay(20);
                RequireVisible(page, title);
                RequireVisible(page, Find<ToggleSwitch>(page, "PauseSwitch"));
                break;
            default:
                var scroller = Find<ScrollViewer>(page, "Scroller");
                var step = Find<FrameworkElement>(page, "NextStep");
                if (sample.StartsWith("projects-writer-", StringComparison.Ordinal))
                    await VerifyWriters(step, scroller, sample);
                else if (sample == "projects-quota")
                {
                    var round = Find<FrameworkElement>(step, "Round");
                    var waits = Find<StackPanel>(round, "Waits");
                    var actions = Find<Panel>((FrameworkElement)waits.Children[0], "Actions");
                    var buttons = actions.Children.OfType<Button>().ToArray();
                    // projects-quota records exactly one replacement. An extra
                    // member button or a disabled offer would leave a dead action.
                    var handover = T.Of("交給 Codex 接手", "Hand to Codex");
                    if (buttons.Length != 3 || buttons.Count(b => b.IsEnabled && Equals(b.Content, handover)) != 1)
                        throw new InvalidOperationException("Expected resume, one enabled handover to Codex and a quota check.");
                    foreach (var action in buttons) await Reach(scroller, action);
                }
                else if (sample == "projects-acceptance")
                {
                    var card = Find<FrameworkElement>(step, "Acceptance");
                    await Reach(scroller, Find<Button>(card, "AcceptButton"));
                    RequireVisible(scroller, Find<Button>(card, "ReturnButton"));
                }
                else if (sample == "projects-change-plan")
                {
                    var revision = Find<FrameworkElement>(Find<FrameworkElement>(step, "Plan"), "Revision");
                    RequireVisible(scroller, Find<TextBlock>(revision, "Heading"));
                    await Reach(scroller, Find<Button>(revision, "Retry"));
                }
                else
                {
                    await VerifyWrite(Find<FrameworkElement>(page, "WriteCard"), scroller, sample);
                }
                break;
        }
        Log.Write($"Verified controls in {sample}.");
    }

    static async Task VerifyWrite(FrameworkElement card, ScrollViewer scroll, string sample)
    {
        const string englishSuffix = "-english";
        bool english = sample.EndsWith(englishSuffix, StringComparison.Ordinal);
        var kind = english ? sample[..^englishSuffix.Length] : sample;
        var restore = Find<Button>(card, "Recover");
        var manual = Find<Button>(card, "Manual");
        bool canRestore = kind is "project-write-interrupted" or "project-write-cleanup" or "project-write-keep";
        bool canChoose = kind is "project-write-first" or "project-write-keep" or "project-write-manual";
        if (restore.Visibility != (canRestore ? Visibility.Visible : Visibility.Collapsed) ||
            manual.Visibility != (canChoose ? Visibility.Visible : Visibility.Collapsed) ||
            (canRestore && !restore.IsEnabled) || (canChoose && !manual.IsEnabled))
            throw new InvalidOperationException($"Wrong write decisions for {sample}.");
        if (canRestore) await Reach(scroll, restore);
        if (canChoose)
        {
            var label = kind == "project-write-keep"
                ? (english ? "Keep written versions…" : "保留已寫入的版本…")
                : (english ? "I handled this manually…" : "我已手動處理…");
            if (!Equals(manual.Content, label)) throw new InvalidOperationException($"Wrong action in {sample}.");
            await Reach(scroll, manual);
        }
        if (kind == "project-write-unreadable" &&
            !Find<TextBlock>(card, "Explanation").Text.Contains(english ? "could not be read" : "無法讀取寫入紀錄", StringComparison.Ordinal))
            throw new InvalidOperationException($"Missing unreadable record warning in {sample}.");
        await Reach(scroll, Find<Button>(card, "Reveal"));
        await Reach(scroll, Find<Button>(card, "Check"));
    }

    static async Task VerifyRoundtable(FrameworkElement page, string sample)
    {
        var scroll = Find<ScrollViewer>(page, "Scroll");
        var topic = Find<FrameworkElement>(page, "Topic");
        // Bring actions into view vertically. A horizontal overflow cannot
        // be recovered by scrolling this page.
        if (sample == "roundtable-confirmed")
        {
            var handoff = Find<FrameworkElement>(topic, "Handoff");
            await Reach(scroll, handoff);
            RequireVisible(handoff, Find<ComboBox>(topic, "Projects"));
            RequireVisible(handoff, Find<Button>(topic, "HandoffButton"));
        }
        if (sample == "roundtable-discussing")
        {
            var talk = Find<FrameworkElement>(topic, "Talk");
            var heading = Find<TextBlock>(talk, "Heading");
            await Reach(scroll, heading);
            foreach (var action in new[] { "CompareButton", "MinutesButton" })
            {
                var button = Find<FrameworkElement>(talk, action);
                RequireVisible(talk, button);
                RequireVisible(scroll, button);
            }
            if (heading.IsTextTrimmed) throw new InvalidOperationException("Deliberation heading is trimmed.");
        }
        if (sample == "roundtable-reveal")
            await Reach(scroll, Find<Button>(topic, "RevealButton"));

        var members = Find<Panel>(topic, "Members");
        RequireVisible(topic, members);
        var rows = members.Children.OfType<Panel>().ToArray();
        var badges = rows.SelectMany(r => r.Children.OfType<AIROOM.Desktop.Controls.StudioBadge>()).ToArray();
        if (rows.Length != 2 || badges.Length != 3) throw new InvalidOperationException("Missing roundtable role or status.");
        foreach (var badge in badges) RequireVisible(members, badge);
        var counts = Find<TextBlock>(topic, "Counts");
        RequireVisible(topic, counts);
        if (counts.IsTextTrimmed) throw new InvalidOperationException("Roundtable counts are trimmed.");
        if (sample == "roundtable-preparing") RequireVisible(topic, Find<Button>(topic, "StopButton"));
    }

    // A centered control can fit its assigned rectangle while its template
    // still paints the title or the instructions underneath a fixed footer.
    static void VerifyLiveHint(FrameworkElement page, ScrollViewer top)
    {
        var empty = Find<AIROOM.Desktop.Controls.StudioEmptyState>(page, "Empty");
        var lower = Bounds(page, Find<ScrollViewer>(page, "BottomScroll")).Top;
        var upper = Bounds(page, top).Bottom;
        foreach (var expected in new[] { empty.Title, empty.Description })
        {
            if (string.IsNullOrWhiteSpace(expected)) throw new InvalidOperationException("Missing live instructions.");
            var text = FindLine(empty, expected) ?? throw new InvalidOperationException("No live hint in template.");
            var area = Bounds(page, text);
            RequireVisible(page, text);
            if (text.IsTextTrimmed || area.Top < upper - 1 || area.Bottom > lower + 1)
                throw new InvalidOperationException($"Live hint {area.Top:F0}..{area.Bottom:F0} outside {upper:F0}..{lower:F0}.");
        }

        static TextBlock? FindLine(DependencyObject item, string expected)
        {
            if (item is TextBlock text && text.Text == expected) return text;
            for (var i = 0; i < VisualTreeHelper.GetChildrenCount(item); i++)
                if (FindLine(VisualTreeHelper.GetChild(item, i), expected) is { } found) return found;
            return null;
        }
    }

    // A small screen opens at the round title. Show the actual decision
    // being reviewed in the picture, and still check all its actions below.
    internal static async Task PositionWriting(FrameworkElement root, string sample)
    {
        var page = (FrameworkElement)Find<Frame>(root, "ContentFrame").Content;
        var card = sample.StartsWith("project-write-", StringComparison.Ordinal)
            ? Find<FrameworkElement>(page, "WriteCard")
            : WritingCard(Find<FrameworkElement>(page, "NextStep"), sample);
        // Keep the warning in view on read-only or automatic recovery screens.
        if (card.Name == "WriteCard" && Find<Button>(card, "Manual").Visibility != Visibility.Visible) return;
        var actions = Find<Panel>(card, "Actions");
        var scroll = Find<ScrollViewer>(page, "Scroller");
        var bottom = Bounds(scroll, actions).Bottom;
        if (bottom <= scroll.ActualHeight) return;
        var y = Math.Min(scroll.ScrollableHeight, scroll.VerticalOffset + bottom - scroll.ActualHeight + 16);
        scroll.ChangeView(null, y, null, disableAnimation: true);
        for (var i = 0; i < 20 && Math.Abs(scroll.VerticalOffset - y) > 1; i++) await Task.Delay(20);
        scroll.UpdateLayout();
        RequireVisible(scroll, actions);
    }

    static FrameworkElement WritingCard(FrameworkElement step, string sample)
    {
        var summary = sample is "projects-writer-summary" or "projects-writer-menu";
        var waits = summary ? Find<StackPanel>(step, "SummaryWaits")
                            : Find<StackPanel>(Find<FrameworkElement>(step, "Round"), "Waits");
        return waits.Children.OfType<FrameworkElement>().Single();
    }

    static async Task VerifyWriters(FrameworkElement step, ScrollViewer scroller, string sample)
    {
        var card = WritingCard(step, sample);
        var actions = Find<Panel>(card, "Actions").Children.OfType<Button>().ToArray();
        var none = sample == "projects-writer-none";
        if (actions.Length != (none ? 2 : 3))
            throw new InvalidOperationException($"Unexpected number of writing actions in {sample}.");
        if (none && !Find<TextBlock>(card, "PromiseText").Text.Contains("沒有人可代寫", StringComparison.Ordinal))
            throw new InvalidOperationException("The unavailable writer was not explained.");
        if (!none)
        {
            var button = actions[1];
            string expected = sample switch
            {
                "projects-writer-menu" => "Delegate summary",
                "projects-writer-summary" => "請 Codex 代寫總結",
                _ => "請 Codex 代寫本輪報告"
            };
            if (!button.IsEnabled || !Equals(button.Content, expected))
                throw new InvalidOperationException($"Expected {expected} in {sample}, got {button.Content}.");
            if (sample == "projects-writer-menu" && (button.Flyout is not MenuFlyout menu ||
                !menu.Items.OfType<MenuFlyoutItem>().Select(item => item.Text).SequenceEqual(["Codex", "Jun"])))
                throw new InvalidOperationException("Wrong candidates in the writing menu.");
        }
        foreach (var action in actions) await Reach(scroller, action);
    }

    static void VerifyRoundProgress(FrameworkElement page)
    {
        var next = Find<FrameworkElement>(page, "NextStep");
        var round = Find<FrameworkElement>(next, "Round");
        var done = Bounds(round, Find<TextBlock>(round, "DoneText"));
        var picker = Bounds(round, Find<FrameworkElement>(round, "Parallel"));
        if (done.Width <= 0 || picker.Width <= 0 ||
            (done.Left < picker.Right && picker.Left < done.Right && done.Top < picker.Bottom && picker.Top < done.Bottom))
            throw new InvalidOperationException($"Overlapping project progress and parallel setting: {done}, {picker}.");
    }

    static void VerifyProjectControls(FrameworkElement header, bool here)
    {
        foreach (var name in new[] { "StopButton", "PauseButton", "Activity" })
        {
            var element = Find<FrameworkElement>(header, name);
            if (here) RequireVisible(header, element);
            else if (element.Visibility != Visibility.Collapsed)
                throw new InvalidOperationException($"{name} belongs to a different project.");
        }
        var link = Find<FrameworkElement>(header, "OtherProject");
        if (!here)
        {
            RequireVisible(header, Find<Button>(header, "ShowRunning"));
            RequireVisible(header, Find<TextBlock>(header, "RunningText"));
        }
        else if (link.Visibility != Visibility.Collapsed)
            throw new InvalidOperationException("Unexpected link to the open project.");
    }

    static T Find<T>(FrameworkElement root, string name) where T : FrameworkElement =>
        root.FindName(name) as T ?? throw new InvalidOperationException($"Missing {name} in {root.Name}.");

    static Rect Bounds(FrameworkElement parent, FrameworkElement child) =>
        child.TransformToVisual(parent).TransformBounds(new Rect(0, 0, child.ActualWidth, child.ActualHeight));

    static async Task Reach(ScrollViewer scroll, FrameworkElement button)
    {
        var bounds = Bounds(scroll, button);
        if (bounds.Bottom > scroll.ActualHeight)
        {
            double target = Math.Min(scroll.ScrollableHeight, scroll.VerticalOffset + bounds.Top - 8);
            scroll.ChangeView(null, target, null, disableAnimation: true);
            for (var i = 0; i < 20 && Math.Abs(scroll.VerticalOffset - target) > 1; i++) await Task.Delay(20);
            scroll.UpdateLayout();
            var name = string.IsNullOrEmpty(button.Name) ? "quota action" : button.Name;
            Log.Write($"Scrolled to {name} at {scroll.VerticalOffset:F0}.");
        }
        RequireVisible(scroll, button);
    }

    static void RequireVisible(FrameworkElement parent, FrameworkElement child)
    {
        var bounds = Bounds(parent, child);
        if (child.Visibility != Visibility.Visible || bounds.Width <= 0 || bounds.Height <= 0 ||
            bounds.Left < -1 || bounds.Top < -1 || bounds.Right > parent.ActualWidth + 1 || bounds.Bottom > parent.ActualHeight + 1)
            throw new InvalidOperationException($"{child.Name} at {bounds} is clipped by {parent.Name} " +
                $"({parent.ActualWidth:F0} x {parent.ActualHeight:F0}).");
    }
}
