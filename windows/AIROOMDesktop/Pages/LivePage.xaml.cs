using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Pages.Live;
using AIROOM.Desktop.Pages.Lounge;
using Microsoft.UI.Xaml;

namespace AIROOM.Desktop.Pages;

/// <summary>The live room follows the host even when the owner is editing the stage.</summary>
public sealed partial class LivePage : HostPage
{
    LiveState? state;
    RoomSetting transcript = null!;
    PictureViewer? viewer;
    IReadOnlyDictionary<string, MemberLook> looks = new Dictionary<string, MemberLook>();
    bool onStage;

    public LivePage() => InitializeComponent();
    protected override string ViewName => "live";

    protected override void Opened()
    {
        Empty.Title = T.Of("還沒開播", "Off air");
        Empty.Description = T.Of("選擇主持成員，輸入主題後就能開始直播。", "Choose your hosts and enter a topic to start.");
        Tabs.Label = T.Of("直播間分頁", "Live room tabs");
        Tabs.Offer(("show", T.Of("直播", "Live")), ("stage", T.Of("舞台設定", "Stage settings")));
        Tabs.Show("show");
        Tabs.Chosen += choice => SelectStage(choice == "stage");
        transcript = new RoomSetting(Station.Art, new Thumbnails(Station.Host, 640), OpenPicture);
        Footer.Open(Station, Messages.GoToEnd);
        Header.Open(Station);
        Studio.Open(Station);
    }

    internal void SelectStage(bool selected)
    {
        if (selected == onStage) return;
        var previous = onStage ? 1 : 0;
        onStage = selected;
        Tabs.Show(selected ? "stage" : "show");
        // Bind the initial switch values before the panel becomes visible.
        // Never present uninitialised controls while the first reset is pending.
        if (selected && state is not null) Studio.Update(state);
        if (!selected) { Studio.HideSecrets(); _ = Studio.Flush(); }
        Air.Visibility = When(!selected);
        Studio.Visibility = When(selected && state is not null);
        StudioMotion.RevealTab(selected ? Studio : Air, previous, selected ? 1 : 0);
    }

    internal bool HasContent => state is not null;
    internal void ExpandSummary() => Footer.ExpandSummary();

    protected override void Show(Changes changes)
    {
        if (LiveState.Read(View) is not { } now) return;
        var was = state;
        state = now;
        viewer?.Allow(canDraw: false, canSave: now.Show.CanSave);
        Header.Update(now);
        Footer.Update(now);
        FitPanels(Air.ActualHeight);
        if (onStage)
        {
            Studio.Update(now);
            Studio.Visibility = Visibility.Visible;
        }
        if (changes.Any("members")) looks = now.Cast.ToDictionary(member => member.Look.Id, member => member.Look);
        var changedSpeakers = changes.Any("members") || was?.Stage.Speaking != now.Stage.Speaking;
        if (changes.Any("entries") || changedSpeakers || was?.Show.Room != now.Show.Room)
        {
            var rows = View.Entries("entries");
            EmptyArea.Visibility = When(rows.Count == 0);
            Messages.Visibility = When(rows.Count != 0);
            Messages.Show(now.Show.Room?.ToString() ?? "", rows,
                raw => RoomTranscript.Read(raw, looks, agent => now.Stage.Speaking == agent),
                transcript, changedSpeakers);
        }
    }

    async void OpenPicture(RoomPicture picture)
    {
        if (viewer is not null || state is null) return;
        viewer = new PictureViewer(Station, picture, canDraw: false, canSave: state.Show.CanSave);
        try { await viewer.Show(XamlRoot); }
        finally { viewer = null; }
    }

    // The host list can wrap without resizing the window. Use the actual gap
    // between the two panels. Keep the text at full size even in a short gap.
    void OnEmptySpace(object sender, SizeChangedEventArgs args) =>
        Empty.Glyph = args.NewSize.Height >= 128 ? "\uE714" : "";

    void OnAvailableSpace(object sender, SizeChangedEventArgs args) => FitPanels(args.NewSize.Height);

    void FitPanels(double height)
    {
        if (height <= 0) return;
        // A stopped show has no composer. Reuse that space for the OBS stop
        // warning or wrapped host list. Reserve at least one row for speech.
        var live = state?.Show.Active == true;
        Header.Compact(live && height < 520);
        var footer = live ? Math.Min(310, Math.Max(120, height * .48)) : Math.Max(60, height * .28);
        BottomScroll.MaxHeight = footer;
        TopScroll.MaxHeight = live ? Math.Max(96, height - footer - 80) : Math.Max(120, height * .64);
    }

    internal override Task Flush() => Task.WhenAll(Header.Flush(), Studio.Flush());
    protected override void Left()
    {
        Studio.HideSecrets();
        Footer.Close();
        _ = Flush();
    }
}
