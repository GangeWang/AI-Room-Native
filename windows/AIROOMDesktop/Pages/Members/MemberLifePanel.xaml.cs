using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>The member's day, habits and teammates, as the owner imagines them.</summary>
internal sealed partial class MemberLifePanel : UserControl
{
    /// <summary>A line with a name on the left and a text that saves while it is typed.</summary>
    sealed record Line(Grid Row, TextBlock Label, TextBox Box, TypedBox Typed);

    readonly Dictionary<string, Line> lines = [];
    MemberEditing editing = null!;
    MemberCard card = null!;
    int quirksMax;
    bool canEdit;

    public MemberLifePanel() => InitializeComponent();

    public void Attach(MemberEditing editing)
    {
        this.editing = editing;
        TitleText.Text = T.Of("日常生活", "Daily life");
        NoteText.Text = T.Of("作息、小習慣和關係是你為角色寫的設定：會顯示成成員狀態、用在閒聊和每日開場；成員會被告知這些不是真實發生的事。",
            "Routine, habits and relations are character settings: shown as status and used for small talk and the daily greeting. Members are told they are not real events.");
        QuirkBox.PlaceholderText = T.Of("例如：轉筆", "e.g. spins a pen");
        AutomationProperties.SetName(QuirkBox, T.Of("新的小習慣", "New habit"));
        QuirkButton.Content = T.Of("加入", "Add");
        RelationsLabel.Text = T.Of("和其他成員的關係", "Relations to teammates");
    }

    public void Show(MemberCard card, MemberFacts facts)
    {
        if (this.card?.Id != card.Id) QuirkBox.Text = "";
        this.card = card;
        (canEdit, quirksMax) = (facts.CanEdit, facts.QuirksMax);
        NowText.Text = T.Of($"現在（{card.Period}）：", $"Now ({card.Period}): ") + (card.Status ?? T.Of("沒有設定", "not set"));
        ShowLines(Routine, "routine", card.Routine.Select(part =>
            (part.Id, $"{part.Title} {part.From}:00–{part.To}:00", part.Example, part.Text)), 140);
        ShowLines(Relations, "relation", card.Relations.Select(other =>
            (other.Id, other.Name, T.Of("例如：老搭檔，常互相吐槽", "e.g. old partners who tease each other"), other.Text)), 140);
        RelationPart.Visibility = When(card.Relations.Count > 0);
        QuirksLabel.Text = T.Of($"小習慣（最多 {quirksMax} 個）", $"Habits (up to {quirksMax})");
        ShowQuirks();
        OnQuirkChanged(QuirkBox, null);
        QuirkBox.IsEnabled = canEdit;
    }

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;

    void ShowLines(StackPanel panel, string field, IEnumerable<(string Id, string Label, string Example, TypedText Text)> wanted, double labelWidth)
    {
        List<string> order = [];
        foreach (var (id, label, example, text) in wanted)
        {
            var key = $"{field}/{id}";
            order.Add(key);
            if (!lines.TryGetValue(key, out var line)) lines[key] = line = NewLine(field, id, labelWidth);
            line.Label.Text = label;
            line.Box.PlaceholderText = example;
            line.Box.IsEnabled = canEdit;
            AutomationProperties.SetName(line.Box, label);
            line.Typed.Show(card.Id, text);
        }
        foreach (var gone in lines.Keys.Where(key => key.StartsWith(field + "/") && !order.Contains(key)).ToArray())
        {
            editing.Remove(lines[gone].Typed);
            lines.Remove(gone);
        }
        UIElement[] rows = [.. order.Select(key => lines[key].Row)];
        if (panel.Children.SequenceEqual(rows)) return;
        panel.Children.Clear();
        foreach (var row in rows) panel.Children.Add(row);
    }

    Line NewLine(string field, string id, double labelWidth)
    {
        var label = new TextBlock
        {
            Style = (Style)Application.Current.Resources["StudioSubtitle"], VerticalAlignment = VerticalAlignment.Center,
            TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis,
        };
        var box = new TextBox();
        Grid.SetColumn(box, 1);
        var row = new Grid { ColumnSpacing = 12, ColumnDefinitions = { new() { Width = new GridLength(labelWidth) }, new() }, Children = { label, box } };
        return new Line(row, label, box, new TypedBox(box, editing, field, id));
    }

    void ShowQuirks()
    {
        Quirks.Visibility = When(card.Quirks.Count > 0);
        if (Quirks.Tag is IReadOnlyList<string> old && old.SequenceEqual(card.Quirks) && Quirks.Children.Count == old.Count)
        {
            foreach (var chip in Quirks.Children.Cast<Border>()) Paint(chip);
            return;
        }
        Quirks.Tag = card.Quirks;
        Quirks.Children.Clear();
        foreach (var quirk in card.Quirks) Quirks.Children.Add(Chip(quirk));

        void Paint(Border chip) => chip.Background = MemberColors.Brush(card.Look, 36);
        Border Chip(string quirk)
        {
            var remove = new Button
            {
                Style = (Style)Application.Current.Resources["StudioIconButton"], Width = 24, Height = 24, IsEnabled = canEdit,
                CornerRadius = new CornerRadius(12), Content = new FontIcon { Glyph = "\uE711", FontSize = 10 },
            };
            AutomationProperties.SetName(remove, T.Of($"刪除小習慣：{quirk}", $"Remove habit: {quirk}"));
            ToolTipService.SetToolTip(remove, T.Of("刪除", "Delete"));
            remove.Click += async (_, _) => await editing.Do("members.removeQuirk", new { agent = card.Id, text = quirk });
            var words = new TextBlock { Text = quirk, Style = (Style)Application.Current.Resources["StudioBody"], VerticalAlignment = VerticalAlignment.Center };
            var chip = new Border
            {
                CornerRadius = new CornerRadius(14), Padding = new Thickness(12, 2, 3, 2),
                Child = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, Children = { words, remove } },
            };
            Paint(chip);
            return chip;
        }
    }

    void OnQuirkChanged(object sender, TextChangedEventArgs? args) =>
        QuirkButton.IsEnabled = canEdit && card is not null && card.Quirks.Count < quirksMax && !string.IsNullOrWhiteSpace(QuirkBox.Text);
    void OnAddQuirk(object sender, RoutedEventArgs args) => AddQuirk();
    void OnQuirkKey(object sender, KeyRoutedEventArgs args)
    {
        if (args.Key != VirtualKey.Enter) return;
        args.Handled = true;
        AddQuirk();
    }

    async void AddQuirk()
    {
        var (agent, text) = (card.Id, QuirkBox.Text.Trim());
        if (!QuirkButton.IsEnabled) return;
        if (await editing.Do("members.addQuirk", new { agent, text }) && agent == card.Id && QuirkBox.Text.Trim() == text) QuirkBox.Text = "";
    }
}
