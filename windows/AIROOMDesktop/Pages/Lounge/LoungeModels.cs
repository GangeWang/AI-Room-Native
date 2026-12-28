using AIROOM.Desktop.Backend;

namespace AIROOM.Desktop.Pages.Lounge;

// What the lounge view holds, as `LoungePage` in AIROOMHostKit sends it.
public sealed record LoungeTopic(Guid Id, string Title);
public sealed record LoungeRoom(Guid Id, string Title, string Style, bool HandRaise, bool HostPick, string Phase, string? Reason, bool HasMeeting)
{
    public bool IsMeeting => Style == "meeting";
}
public sealed record LoungeMember(MemberLook Look, bool IsBusy, bool IsEnabled, bool IsPresent);
public sealed record LoungeQuestion(Guid Id, string Agent, string Name, string Text);
public sealed record LoungeHand(string Agent, int Want, string Why, bool CanAdd);
/// <summary>How much of the topic the next member reads.</summary>
public sealed record LoungeShared(int Included, int Total, int Omitted);

/// <summary>Everything about the room but its messages.</summary>
public sealed record LoungeState(LoungeRoom? Room, IReadOnlyList<LoungeTopic> Topics, IReadOnlyList<LoungeMember> Members, LoungeShared Shared,
    string? Activity, bool IsRunning, bool IsLive, bool CanEdit, bool CanSave)
{
    public IEnumerable<LoungeMember> Present => Members.Where(member => member is { IsEnabled: true, IsPresent: true });
    public LoungeMember? Member(string id) => Members.FirstOrDefault(member => member.Look.Id == id);
}
