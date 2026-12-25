using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>What the member keeps in mind for good, and what they suggested to keep.</summary>
internal sealed partial class MemberMemoryPanel : UserControl
{
    readonly Dictionary<Guid, MemoryRow> rows = [];
    MemberEditing editing = null!;
    MemberCard card = null!;
    IReadOnlyList<MemoryItem> shownProposals = [];
    bool canEdit, isNearlyFull;

    public MemberMemoryPanel()
    {
        InitializeComponent();
        Loaded += (_, _) => Paint();
        ActualThemeChanged += (_, _) => Paint();
    }

    void Paint() => CountText.Foreground = StudioTheme.Brush(this, isNearlyFull ? "StudioWarningTextBrush" : "StudioMutedBrush");

    public void Attach(MemberEditing editing)
    {
        this.editing = editing;
        TitleText.Text = T.Of("長期記憶", "Long-term memory");
        NoteText.Text = T.Of("啟用的記憶會隨人物設定一起送給這位成員（書桌、茶歇室、圓桌、專案）。關掉的條目保留但不送出。",
            "Entries that are on are sent with the persona in every room. Entries that are off are kept but not sent.");
        EmptyText.Text = T.Of("還沒有記憶。可以手寫、從官方 CLI 匯入，或在書桌話題選單請成員提議。",
            "No memories yet. Write one, import from the official CLI, or ask the member to suggest some from a desk topic.");
        NewBox.PlaceholderText = T.Of("寫一條要記住的事，例如：喜歡先看結論再看細節", "Something to remember, e.g. prefers the conclusion first");
        AutomationProperties.SetName(NewBox, T.Of("新的記憶", "New memory"));
        AddButton.Content = T.Of("加入", "Add");
        EnterKey.Submits(NewBox, Add);
    }

    public void Show(MemberCard card, MemberFacts facts, IReadOnlyList<MemoryItem> memories, IReadOnlyList<MemoryItem> proposals)
    {
        if (this.card?.Id != card.Id)
        {
            NewBox.Text = "";
            rows.Clear();
        }
        this.card = card;
        canEdit = facts.CanEdit;
        CountText.Text = T.Of($"{card.MemoriesOn} 條啟用 · {card.MemoryCharacters}/{facts.MemoryLimit} 字", $"{card.MemoriesOn} on · {card.MemoryCharacters}/{facts.MemoryLimit} chars");
        isNearlyFull = card.MemoryCharacters > facts.MemoryLimit * 9 / 10;
        Paint();
        ImportButton.Visibility = When(card.ImportsFrom is not null);
        ImportText.Text = T.Of($"從 {card.ImportsFrom} 匯入", $"Import from {card.ImportsFrom}");
        AutomationProperties.SetName(ImportButton, ImportText.Text);
        ToolTipService.SetToolTip(ImportButton, ImportText.Text);
        ImportButton.IsEnabled = NewBox.IsEnabled = canEdit;
        EmptyText.Visibility = When(memories.Count == 0);
        ShowProposals(proposals);
        ShowMemories(memories);
        OnNewChanged(NewBox, null);
    }

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;

    void ShowProposals(IReadOnlyList<MemoryItem> proposals)
    {
        ProposalBox.Visibility = When(proposals.Count > 0);
        ProposalBox.Background = MemberColors.Brush(card.Look, 26);
        ProposalTitle.Text = T.Of($"{card.Name.Text} 的提議（確認後才會加入）", $"Suggested by {card.Name.Text} (added only when kept)");
        if (shownProposals.SequenceEqual(proposals) && Proposals.Children.Count == proposals.Count) return;
        shownProposals = proposals;
        Proposals.Children.Clear();
        foreach (var proposal in proposals) Proposals.Children.Add(Row(proposal));
    }

    Grid Row(MemoryItem proposal)
    {
        var words = new StackPanel { Spacing = 2 };
        words.Children.Add(new TextBlock { Text = proposal.Text, Style = Look("StudioBody"), IsTextSelectionEnabled = true });
        if (proposal.Note.Length > 0) words.Children.Add(new TextBlock { Text = proposal.Note, Style = Look("StudioCaption") });
        var row = new Grid { ColumnSpacing = 8, ColumnDefinitions = { new(), new() { Width = GridLength.Auto }, new() { Width = GridLength.Auto } } };
        row.Children.Add(words);
        Answer(T.Of("保留", "Keep"), "members.keepProposal", 1);
        Answer(T.Of("不要", "Drop"), "members.dropProposal", 2);
        return row;

        void Answer(string label, string call, int column)
        {
            var button = new Button { Content = label, IsEnabled = canEdit, VerticalAlignment = VerticalAlignment.Top };
            AutomationProperties.SetName(button, $"{label}：{proposal.Text}");
            button.Click += async (_, _) => await editing.Do(call, new { agent = proposal.Member, id = proposal.Id });
            Grid.SetColumn(button, column);
            row.Children.Add(button);
        }
    }

    void ShowMemories(IReadOnlyList<MemoryItem> memories)
    {
        foreach (var gone in rows.Keys.Except(memories.Select(memory => memory.Id)).ToArray()) rows.Remove(gone);
        List<UIElement> order = [];
        foreach (var memory in memories)
        {
            // A row is kept, because one may be being edited.
            if (!rows.TryGetValue(memory.Id, out var row)) rows[memory.Id] = row = new MemoryRow(editing);
            row.Show(memory, canEdit);
            order.Add(row);
        }
        if (Memories.Children.SequenceEqual(order)) return;
        Memories.Children.Clear();
        foreach (var row in order) Memories.Children.Add(row);
    }

    static Style Look(string key) => (Style)Application.Current.Resources[key];

    void OnNewChanged(object sender, TextChangedEventArgs? args) => AddButton.IsEnabled = canEdit && !string.IsNullOrWhiteSpace(NewBox.Text);
    void OnAdd(object sender, RoutedEventArgs args) => Add();

    async void Add()
    {
        var (agent, text) = (card.Id, NewBox.Text);
        if (string.IsNullOrWhiteSpace(text)) return;
        if (await editing.Do("members.addMemory", new { agent, text = text.Replace('\r', '\n') }) && agent == card.Id && NewBox.Text == text) NewBox.Text = "";
    }

    async void OnImport(object sender, RoutedEventArgs args) => await MemoryImportForm.Show(XamlRoot, editing, card);
}
