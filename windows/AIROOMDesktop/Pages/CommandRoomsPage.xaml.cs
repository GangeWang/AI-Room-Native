using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Pages.Command;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages;

/// <summary>The command rooms: the list on the left, and one room or the form for a new one on the right.
/// Each room is a view of its own, open for as long as it is on the screen.</summary>
public sealed partial class CommandRoomsPage : HostPage
{
    const string NewRoom = "new";
    /// <summary>What was written in a room and not sent. The host has no place for it, so it is kept until the app ends.</summary>
    static readonly Dictionary<string, string> Drafts = [];

    readonly Dictionary<string, ListViewItem> items = [];
    CommandCaller caller = null!;
    CommandRoomForm? form;
    CommandRoomPane? pane;
    HostView? roomView;
    /// <summary>The room the owner is looking at. A change in another one must not put that one in its place.</summary>
    string? chosen;
    bool showsForm, isListing;
    PendingRepository? asked;

    public CommandRoomsPage() => InitializeComponent();

    protected override string ViewName => "command-rooms";

    protected override void Opened()
    {
        caller = new CommandCaller(Station);
        Heading.Text = T.Of("指揮室", "Command Rooms");
        AutomationProperties.SetName(Rooms, Heading.Text);
        Empty.Title = T.Of("交給指揮官", "Hand it to a commander");
        Empty.Description = T.Of("選一個專案資料夾、一位指揮官和幾位成員，寫下目標。指揮官會自己派工，有風險的動作才會停下來問你。",
            "Pick a project folder, a commander and a few members, and write the goal. The commander hands out the work and stops to ask you only before risky actions.");
        showsForm = Target.Key == NewRoom;
        chosen = showsForm || Target.Key.Length == 0 ? null : Target.Key;
    }

    protected override void Left() => CloseRoom();

    protected override void Show(Changes changes)
    {
        if (changes.Any("rooms")) ShowRooms();
        if (form is not null && changes.Any("offer", "canEdit")) form.Show(View.Value<RoomOffer>("offer")!, View.Value<bool>("canEdit"));
        NewButton.IsEnabled = View.Value<bool>("canEdit");
        ShowRight();
        AskAboutRepository(View.Value<PendingRepository>("pending"));
    }

    // The list

    void ShowRooms()
    {
        var rooms = View.Entries<RoomRow>("rooms");
        isListing = true;
        foreach (var gone in items.Keys.Except(rooms.Select(room => room.Id)).ToArray())
        {
            Rooms.Items.Remove(items[gone]);
            items.Remove(gone);
        }
        for (var index = 0; index < rooms.Count; index++)
        {
            var room = rooms[index];
            if (!items.TryGetValue(room.Id, out var item)) items[room.Id] = item = new ListViewItem { Content = new CommandRoomItem(), Tag = room.Id };
            if (index >= Rooms.Items.Count || !ReferenceEquals(Rooms.Items[index], item))
            {
                var focus = item.FocusState;
                Rooms.Items.Remove(item);
                Rooms.Items.Insert(index, item);
                if (focus != FocusState.Unfocused) item.Focus(focus);
            }
            ((CommandRoomItem)item.Content).Show(room);
            AutomationProperties.SetName(item, CommandRoomItem.Words(room));
        }
        if (chosen is not null) chosen = rooms.FirstOrDefault(room => room.Id.Equals(chosen, StringComparison.OrdinalIgnoreCase))?.Id ?? (roomView is { IsCurrent: false } ? chosen : null);
        chosen ??= rooms.Count > 0 ? rooms[0].Id : null;
        isListing = false;
        Mark();
    }

    void Mark()
    {
        isListing = true;
        Rooms.SelectedItem = !showsForm && chosen is not null ? items.GetValueOrDefault(chosen) : null;
        isListing = false;
    }

    void OnChosen(object sender, SelectionChangedEventArgs args)
    {
        if (isListing || Rooms.SelectedItem is not ListViewItem { Tag: string id }) return;
        (chosen, showsForm) = (id, false);
        ShowRight();
    }

    // The right side

    void ShowRight()
    {
        if (showsForm) ShowForm();
        else if (chosen is not null) ShowRoom(chosen);
        else
        {
            CloseRoom();
            Holder.Content = null;
        }
        Empty.Visibility = When(!showsForm && chosen is null);
    }

    void ShowForm()
    {
        CloseRoom();
        if (form is null)
        {
            form = new CommandRoomForm(Station);
            form.Cancelled += () => { form = null; LeaveForm(); };
            form.PutAway += LeaveForm;
            form.Created += Start;
            form.Show(View.Value<RoomOffer>("offer")!, View.Value<bool>("canEdit"));
        }
        if (!ReferenceEquals(Holder.Content, form)) Holder.Content = form;
    }

    void OnNew(object sender, RoutedEventArgs args)
    {
        showsForm = true;
        Mark();
        ShowRight();
    }

    void LeaveForm()
    {
        showsForm = false;
        Mark();
        ShowRight();
        NewButton.Focus(FocusState.Programmatic);
    }

    /// <summary>The new room is shown at once; it says there how starting goes.</summary>
    async void Start(string room)
    {
        (form, showsForm, chosen) = (null, false, room);
        Mark();
        ShowRight();
        await caller.Do("start", new { room });
    }

    void ShowRoom(string id)
    {
        if (pane?.Id == id) return;
        CloseRoom();
        pane = new CommandRoomPane(caller, id, Drafts.GetValueOrDefault(id, ""));
        Holder.Content = pane;
        roomView = Station.Host.Open("command-room", id);
        roomView.Changed += OnRoomChanged;
        if (roomView is { IsCurrent: true, IsGone: false }) pane.Show(roomView, new Changes(null));
    }

    void OnRoomChanged(IReadOnlySet<string> parts)
    {
        if (roomView is { IsCurrent: true, IsGone: false } && parts.Count > 0) pane?.Show(roomView, new Changes(parts));
    }

    void CloseRoom()
    {
        if (pane is not null) Drafts[pane.Id] = pane.Draft;
        if (roomView is not null)
        {
            roomView.Changed -= OnRoomChanged;
            Station.Host.Close(roomView);
        }
        (pane, roomView) = (null, null);
    }

    // A folder without a repository

    /// <summary>Making a repository changes the owner's folder, so it is asked first.</summary>
    async void AskAboutRepository(PendingRepository? pending)
    {
        if (pending == asked) return;
        asked = pending;
        if (pending is null) return;
        if (XamlRoot is null)
        {
            // The answer came before the page was on the screen.
            var shown = new TaskCompletionSource();
            Loaded += (_, _) => shown.TrySetResult();
            await shown.Task;
        }
        if (pending != asked || !NewButton.IsEnabled) return;
        var folder = pending.Folder.Replace('/', '\\');
        var isAgreed = await CommandQuestion.Ask(XamlRoot!, T.Of("這個資料夾還不是 git repo", "This folder is not a git repository yet"),
            T.Of($"AI Room 會在「{folder}」執行 git init，把機密檔寫進 .git/info/exclude（不改 .gitignore），再用其他檔案建立第一筆 commit。機密檔不會進入歷史，資料夾裡的檔案也不會被改動。",
                $"AI Room will run git init in {folder}, list sensitive files in .git/info/exclude (not .gitignore), and make a first commit of the other files. Sensitive files never enter history, and no file in the folder is changed."),
            T.Of("初始化並開始", "Initialise and start"));
        if (pending != asked || !NewButton.IsEnabled) return;
        if (isAgreed) await caller.Do("initialize", new { room = pending.Room, folder = pending.Folder });
        else await caller.Do("leaveUninitialized", new { room = pending.Room });
    }

    /// <summary>In a narrow window the list gives way, and its button is left with the icon.</summary>
    void OnSizeChanged(object sender, SizeChangedEventArgs args)
    {
        var isNarrow = args.NewSize.Width < 940;
        ListColumn.Width = new GridLength((isNarrow ? 200 : 250) + (T.English ? 32 : 0));
        var (name, glyph) = (T.Of("新增指揮室", "New room"), "\uE710");
        CommandLook.Name(NewButton, glyph, name, isNarrow ? name : null);
        if (isNarrow) NewButton.Content = new FontIcon { Glyph = glyph, FontSize = 14 };
    }
}
