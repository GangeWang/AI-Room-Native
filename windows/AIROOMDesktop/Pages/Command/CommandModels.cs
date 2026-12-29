using AIROOM.Desktop.Backend;

namespace AIROOM.Desktop.Pages.Command;

// What the host sends about command rooms: CommandRoomsPage, CommandRoomContent and CommandRoomReview in AIROOMHostKit.

/// <summary>A room in the list. The state is preparing, running, paused, finished or stopped.</summary>
internal sealed record RoomRow(string Id, string Title, string Status, bool IsBranched, string Folder, int Approvals);

/// <summary>Who a new room can have.</summary>
internal sealed record RoomOffer(IReadOnlyList<RoomOffer.Commander> Commanders, IReadOnlyList<RoomOffer.Member> Members, string? SuggestedCommander, IReadOnlyList<string> SuggestedMembers)
{
    internal sealed record Commander(string Id, string Title);
    internal sealed record Member(MemberLook Look, bool UsesTools);
}

/// <summary>A folder that is not a Git repository yet. Its room waits for the owner's word.</summary>
internal sealed record PendingRepository(string Room, string Folder);

internal sealed record RoomState(string Id, string Title, string Goal, string Status, string Commander, string Branch, int Used, int Limit, bool HasEnded, bool IsUpgraded);
internal sealed record RoomControls(bool IsOpen, bool CanPause, bool CanStart, bool IsStarting, bool CanStop, bool CanDeliver, bool CanUpgrade,
    bool CleanupOnly = false);
internal sealed record RoomDelivery(string Branch, string Head, bool IsPushed, string? PullRequest, string? Compare, bool IsRetired, IReadOnlyList<string> Problems);

/// <summary>Someone the room names. A member who is gone has no look.</summary>
internal sealed record RoomPerson(string Id, string Name, MemberLook? Look);
/// <summary>The kind is owner, commander, dispatch, taskResult, approval or system.</summary>
internal sealed record LogLine(string Id, string Kind, string? Author, string Body, DateTimeOffset At, string? TaskStatus);
internal sealed record RoomTask(string Id, string Member, string Status, bool IsFinished, string Instruction, IReadOnlyList<string> Held, IReadOnlyList<string> Expected,
    IReadOnlyList<string> Commits, IReadOnlyList<string> Unclaimed, string Result);
/// <summary>Something that waits for the owner. The answer carries <paramref name="Content"/> back, so it can only be about what was on the screen.</summary>
internal sealed record RoomApproval(string Id, string Content, string Kind, string Title, string Reason, string? Message, string? Member, bool IsDeciding);
internal sealed record RoomDecision(string Id, string Title, string Decision, DateTimeOffset? At);

internal sealed record ReviewCommit(string Hash, string Subject, string Member);
internal sealed record ReviewPlan(string Branch, IReadOnlyList<string> Destinations, IReadOnlyList<ReviewCommit> Commits, IReadOnlyList<string> Files, bool BranchExists,
    IReadOnlyList<string> Uncommitted, string? IgnoredNotice, bool CanPush, bool CanOpenPullRequest, bool CleanupOnly = false,
    bool GitDataOnly = false);
/// <summary>What would be handed back. The number names this one; the host refuses an answer to an older one.</summary>
internal sealed record RoomReview(int Number, ReviewPlan? Plan, string? Problem, string? Changes, bool AsksAboutPushAgain, string Title, string Body, bool IsLoading, bool IsDelivering);
