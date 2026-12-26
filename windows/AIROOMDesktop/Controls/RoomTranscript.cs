using System.Text.Json;
using AIROOM.Client;
using AIROOM.Desktop.Backend;

namespace AIROOM.Desktop.Controls;

/// <summary>The lounge and the live room display the same transcript, with
/// different indications of who is at work.</summary>
internal static class RoomTranscript
{
    sealed record Picture(Guid Id, string FileName, string MediaType, string? Prompt);
    sealed record Reaction(string Emoji, string? Agent, string Name);
    sealed record Entry(string Kind, string? Agent, string Name, string Body, DateTimeOffset At, string? State, bool IsMinutes,
        IReadOnlyList<Picture> Pictures, IReadOnlyList<Reaction> Reactions);

    public static RoomMessage Read(JsonElement value, IReadOnlyDictionary<string, MemberLook> looks, Func<string, bool> working)
    {
        // A member who has since been removed keeps the name they spoke under.
        MemberLook? Look(string? agent, string name) => agent is null ? null : looks.GetValueOrDefault(agent) ?? new MemberLook(agent, name, "", "", null, null, null, null, null);

        var entry = HostView.Read<Entry>(value);
        var kind = entry.Kind switch { "owner" => RoomMessageKind.Owner, "note" => RoomMessageKind.Note, "reaction" => RoomMessageKind.Reaction, _ => RoomMessageKind.Member };
        var isWorking = entry.Agent is { } agent && working(agent);
        return new RoomMessage(kind, entry.Name, Look(entry.Agent, entry.Name), entry.Body, entry.At,
            entry.State switch { "replying" => MessageState.Replying, "interrupted" => MessageState.Interrupted, "failed" => MessageState.Failed, _ => MessageState.Done },
            isWorking, entry.IsMinutes, [.. entry.Pictures.Select(picture => new RoomPicture(picture.Id, picture.FileName, picture.MediaType, picture.Prompt))],
            [.. entry.Reactions.Select(reaction => new RoomReaction(reaction.Emoji, reaction.Name, Look(reaction.Agent, reaction.Name)))]);
    }
}
