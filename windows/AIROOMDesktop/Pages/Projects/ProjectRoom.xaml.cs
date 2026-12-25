using System.Collections.ObjectModel;
using System.Text.Json;
using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>What was said in the project's meeting room, with the plans, reports and decisions posted there.</summary>
public sealed partial class ProjectRoom : UserControl
{
    ObservableCollection<MessageCell> cells = [];
    readonly Dictionary<string, JsonElement> versions = [];
    ProjectState state = null!;
    MessageSetting setting = null!;
    IReadOnlyList<MemberLook> looks = [];

    public ProjectRoom() => InitializeComponent();

    public void Open(ProjectState state)
    {
        this.state = state;
        setting = new MessageSetting(state.Station.Art, new Thumbnails(state.Station.Host), StudioColors.Orange);
        EmptyText.Text = T.Of("在這裡說清楚要做什麼、有什麼要求。每位成員會依序回答一次，然後等你。", "Explain the work here. Each member answers once, then waits.");
        AutomationProperties.SetName(Rows, T.Of("會議室", "Room"));
    }

    public void Show(HostView view)
    {
        var entries = view.Entries("messages");
        Empty.Visibility = entries.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        // A line is only ever added or changed; anything else is another conversation.
        var isSame = cells.Count > 0 && entries.Count >= cells.Count && cells.Select(cell => cell.Id).SequenceEqual(entries.Take(cells.Count).Select(entry => entry.Key));
        var next = state.Members.Select(member => member.Look).ToList();
        // A new face or name: every line is read again, and all stay where they are.
        var readAll = !next.SequenceEqual(looks);
        looks = next;
        if (!isSame)
        {
            versions.Clear();
            cells = new(entries.Select(entry => new MessageCell(entry.Key, Read(entry), setting, isArriving: false)));
            Rows.ItemsSource = cells;
            return;
        }
        for (var index = 0; index < entries.Count; index++)
        {
            if (index >= cells.Count) cells.Add(new MessageCell(entries[index].Key, Read(entries[index]), setting, isArriving: true));
            else if (readAll || !versions[entries[index].Key].Equals(entries[index].Value)) cells[index].Entry = Read(entries[index]);
        }
    }

    MessageEntry Read(KeyValuePair<string, JsonElement> entry)
    {
        versions[entry.Key] = entry.Value;
        var message = HostView.Read<RoomMessage>(entry.Value);
        var member = message.Member is { } id ? state.Member(id) : null;
        // Someone who has left the project keeps their name; without a color the avatar shows the initial.
        var look = member?.Look ?? (message.Member is { } gone ? new MemberLook(gone, message.Name, "", "", null, null, null, null, null) : null);
        return new MessageEntry(message.Name, look, message.Body, message.CreatedAt, State: message.State switch
        {
            "replying" => MessageState.Replying,
            "interrupted" => MessageState.Interrupted,
            "failed" => MessageState.Failed,
            _ => MessageState.Done,
        }, IsWorking: message.State == "replying");
    }
}
