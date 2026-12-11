namespace AIROOMCore;

public sealed record CommandRoomUpgradeDraft(ProjectFlow Project, TeamRoom Meeting);

public static class CommandRoomUpgrade
{
    public static CommandRoomUpgradeDraft Prepare(CommandRoomSetupRecord room, string work, IReadOnlyList<MemberID> enabled)
    {
        if (room.Project is not null || room.Delivery is not null || !Directory.Exists(work))
            throw new IOException("這間指揮室目前無法升級成專案。");
        var members = room.Members.Append(room.Commander).Where(enabled.Contains).Distinct().ToList();
        if (members.Count < 2) throw new IOException("專案至少需要兩位已啟用的成員。");
        var flow = new ProjectFlow { Title = room.Title[..Math.Min(80, room.Title.Length)], Folder = work,
            Members = members, ReviewLevel = ReviewLevel.Standard, Materials = [room.Goal] };
        var meeting = new TeamRoom { Title = $"專案：{flow.Title}", Participants = members,
            Lounge = new LoungeState { Style = LoungeStyle.Meeting, HandRaise = false },
            ProjectID = flow.Id, ReadFolder = work };
        flow.RoomID = meeting.Id;
        return new(flow, meeting);
    }
}
