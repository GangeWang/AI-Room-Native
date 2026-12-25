using AIROOM.Desktop.Backend;

namespace AIROOM.Desktop.Controls;

/// <summary>A picture in a room. The bytes stay with the host. <paramref name="Prompt"/> is what Codex really used.</summary>
public sealed record RoomPicture(Guid Id, string FileName, string MediaType, string? Prompt);

/// <summary>An emoji someone answered a message with.</summary>
public sealed record RoomReaction(string Emoji, string Name, MemberLook? Look);

/// <summary>Who a line in a room is from: the owner or a schedule, a member, the app itself, or an emoji that has no message before it.</summary>
public enum RoomMessageKind { Owner, Member, Note, Reaction }

/// <summary>One line of a room where several members talk.</summary>
public sealed record RoomMessage(RoomMessageKind Kind, string Name, MemberLook? Look, string Body, DateTimeOffset At, MessageState State, bool IsWorking,
    bool IsMinutes, IReadOnlyList<RoomPicture> Pictures, IReadOnlyList<RoomReaction> Reactions)
    : MessageEntry(Name, Look, Body, At, State: State, IsWorking: IsWorking);

/// <summary>What every line of a room is drawn with. <paramref name="Open"/> shows a picture large.</summary>
public sealed record RoomSetting(ArtStore Art, Thumbnails Pictures, Action<RoomPicture> Open) : MessageSetting(Art, Pictures, StudioColors.Orange);
