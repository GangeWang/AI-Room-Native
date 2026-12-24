using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Pages.Members;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages;

/// <summary>The team, and everything about one member. Changes save as they are made. The page is
/// opened with the member to show first; without one it shows the first.</summary>
public sealed partial class MembersPage : HostPage
{
    readonly Dictionary<string, MemberTile> tiles = [];
    MemberEditing editing = null!;
    Button? addTile;
    /// <summary>A new member whose card has not arrived yet: the answer comes before the page's next line.</summary>
    string? expected;

    public MembersPage() => InitializeComponent();

    protected override string ViewName => "members";

    protected override void Opened()
    {
        editing = new MemberEditing(Station) { Id = Target.Key };
        Header.Title = T.Of("團隊與人物卡", "Team & Member Cards");
        Header.Description = T.Of("人物形象與個性在這裡設定；登入資料由官方 CLI 管理。",
            "Customize each member's appearance and persona. Authentication remains with the official CLI.");
        CardPanel.Attach(editing, AdjustAvatar);
        ArtworkPanel.Attach(editing, AdjustAvatar);
        MemoryPanel.Attach(editing);
        LifePanel.Attach(editing);
        View.Changed += OnHostLeft;
    }

    protected override void Left()
    {
        View.Changed -= OnHostLeft;
        _ = editing.Flush();
    }

    internal override Task Flush() => editing.Flush();

    void OnHostLeft(IReadOnlySet<string> parts) { if (!View.IsCurrent) editing.HostLeft(); }

    protected override void Show(Changes changes)
    {
        var cards = View.Entries<MemberCard>("cards");
        if (cards.Count == 0) return;
        var facts = MemberFacts.Of(View);
        if (cards.Any(card => card.Id == expected)) (editing.Id, expected) = (expected!, null);
        var shown = cards.FirstOrDefault(card => card.Id == editing.Id) ?? cards[0];
        editing.Id = shown.Id;
        ShowTiles(cards, facts);
        CardPanel.Show(shown, facts);
        ArtworkPanel.Show(shown, facts);
        MemoryPanel.Show(shown, facts, Of("memories"), Of("proposals"));
        LifePanel.Show(shown, facts);

        List<MemoryItem> Of(string list) => [.. View.Entries<MemoryItem>(list).Where(memory => memory.Member == shown.Id)];
    }

    void ShowTiles(IReadOnlyList<MemberCard> cards, MemberFacts facts)
    {
        addTile ??= MemberTile.ForNew(() => _ = AddMember());
        addTile.IsEnabled = facts.CanEdit;
        foreach (var gone in tiles.Keys.Except(cards.Select(card => card.Id)).ToArray()) tiles.Remove(gone);
        List<UIElement> order = [];
        foreach (var card in cards)
        {
            if (!tiles.TryGetValue(card.Id, out var tile)) tiles[card.Id] = tile = new MemberTile(Station.Art, () => Select(card.Id));
            tile.Show(card, card.Id == editing.Id);
            order.Add(tile);
        }
        order.Add(addTile);
        if (Tiles.Children.SequenceEqual(order)) return;
        Tiles.Children.Clear();
        foreach (var tile in order) Tiles.Children.Add(tile);
    }

    void Select(string id)
    {
        expected = null;
        if (id == editing.Id) return;
        // Sent in the order they are asked for, so there is no need to wait for the answer.
        _ = editing.Flush();
        editing.Id = id;
        Show(new Changes(null));
    }

    async Task AddMember()
    {
        if (await AddMemberForm.Show(XamlRoot, Station, MemberFacts.Of(View)) is not { } added) return;
        await editing.Flush();
        expected = added;
        if (View.IsCurrent) Show(new Changes(null));
    }

    async void AdjustAvatar()
    {
        if (View.Entries<MemberCard>("cards").FirstOrDefault(card => card.Id == editing.Id) is { } card)
            await AvatarCropForm.Show(XamlRoot, editing, card);
    }
}
