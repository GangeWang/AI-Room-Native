using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>One member's card to look at, from any page: who they are, with the ways to their desk and to editing the card.</summary>
internal static class MemberCardDialog
{
    internal sealed record Card(MemberLook Look, string Persona);
    static readonly TimeSpan Patience = TimeSpan.FromSeconds(5);

    public static async Task Show(XamlRoot root, Workstation station, string memberId)
    {
        var view = station.Host.Open("memberCard", memberId);
        try
        {
            if (await Read(view) is not { } card)
            {
                station.Refuse(T.Of("找不到這張人物卡。", "This member card was not found."));
                return;
            }
            var dialog = new ContentDialog { DefaultButton = ContentDialogButton.None };
            dialog.Resources["ContentDialogPadding"] = new Thickness(0);
            dialog.Resources["ContentDialogMinWidth"] = 470d;
            SidebarTarget? next = null;
            dialog.Content = Content(station.Art, card, dialog.Hide, target => { next = target; dialog.Hide(); });
            await Dialogs.Show(dialog, root);
            if (next is not null && root.Content is UIElement content) MainWindow.Of(content)?.Open(next);
        }
        finally { station.Host.Close(view); }
    }

    /// <summary>Null when there is no such member, or no answer.</summary>
    static async Task<Card?> Read(HostView view)
    {
        if (view.IsCurrent) return view.IsGone ? null : view.Value<Card>("card");
        var answered = new TaskCompletionSource();
        void Look(IReadOnlySet<string> parts) { if (view.IsCurrent) answered.TrySetResult(); }
        view.Changed += Look;
        try { await answered.Task.WaitAsync(Patience); }
        catch (TimeoutException) { return null; }
        finally { view.Changed -= Look; }
        return view.IsGone ? null : view.Value<Card>("card");
    }

    internal static Grid Content(ArtStore art, Card card, Action close, Action<SidebarTarget> open)
    {
        var portrait = new StudioCardPortrait { ShowRelief = true, Height = 230 };
        portrait.Set(art, card.Look);
        var edit = new Button { Content = T.Of("編輯人物卡", "Edit Profile") };
        edit.Click += (_, _) => open(new SidebarTarget.Route("members", card.Look.Id));
        var desk = new Button { Content = T.Of("前往成員工位", "Open Member Desk"), Style = Look("StudioPrimaryButton"), HorizontalAlignment = HorizontalAlignment.Right };
        desk.Click += (_, _) => open(new SidebarTarget.Member(card.Look.Id));
        // Focus starts on what most people came for.
        desk.Loaded += (_, _) => desk.Focus(FocusState.Programmatic);
        var name = new TextBlock { Text = card.Look.Name, Style = Look("StudioDialogTitle"), TextTrimming = TextTrimming.CharacterEllipsis, MaxLines = 2 };
        var program = new TextBlock { Text = card.Look.Executor, Style = Look("StudioSubtitle"), VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(program, 1);
        var words = new StackPanel
        {
            Spacing = 14, Padding = new Thickness(20),
            Children =
            {
                new Grid { ColumnSpacing = 12, ColumnDefinitions = { new(), new() { Width = GridLength.Auto } }, Children = { name, program } },
                new TextBlock
                {
                    Text = card.Persona.Length > 0 ? card.Persona : T.Of("這張人物卡尚未設定個性與分工。", "No persona or role has been configured."),
                    Style = Look("StudioSubtitle"), MaxLines = 4, TextTrimming = TextTrimming.CharacterEllipsis,
                },
                new Grid { Children = { edit, desk } },
            },
        };
        Grid.SetRow(words, 1);
        var shut = new Button
        {
            Content = new FontIcon { Glyph = "\uE711", FontSize = 12 }, Width = 32, Height = 32, Padding = new Thickness(0), CornerRadius = new CornerRadius(16),
            Margin = new Thickness(12), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
        };
        AutomationProperties.SetName(shut, T.Of("關閉", "Close"));
        ToolTipService.SetToolTip(shut, T.Of("關閉（Esc）", "Close (Esc)"));
        shut.Click += (_, _) => close();
        return new Grid
        {
            Width = 470, RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto } },
            Children = { portrait, words, shut },
        };
    }

    static Style Look(string key) => (Style)Application.Current.Resources[key];
}
