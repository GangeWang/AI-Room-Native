using AIROOM.Desktop.Backend;

namespace AIROOM.Desktop.Controls;

/// <summary>A file that belongs to a message. The bytes stay with the host.</summary>
public sealed record AttachmentInfo(Guid Id, string FileName, string Kind, long ByteCount)
{
    public bool IsImage => Kind == "image";
    public string Glyph => Kind switch { "image" => "\uEB9F", "pdf" => "\uEA90", _ => "\uE8A5" };

    public string Size => ByteCount switch
    {
        < 1024 => T.Of($"{ByteCount} 位元組", $"{ByteCount} bytes"),
        < 1024 * 1024 => $"{Math.Round(ByteCount / 1024.0)} KB",
        _ => $"{ByteCount / 1048576.0:0.0} MB",
    };
}

/// <summary>How a message ended, for those that did not simply end.</summary>
public enum MessageState { Done, Replying, Interrupted, Failed }

/// <summary>One message as it is drawn, whoever wrote it. Without a <paramref name="Look"/> it is the owner's.
/// A list whose rows show more has its own kind (<see cref="RoomMessage"/>).</summary>
public record MessageEntry(string Name, MemberLook? Look, string Body, DateTimeOffset At, string? Model = null,
    MessageState State = MessageState.Done, bool IsWorking = false, IReadOnlyList<AttachmentInfo>? Attachments = null)
{
    public bool IsOwn => Look is null;
}

/// <summary>What every message of a list is drawn with: where faces and thumbnails come from, and the
/// color of the owner's own messages.</summary>
public record MessageSetting(ArtStore Art, Thumbnails Pictures, Windows.UI.Color Accent);

/// <summary>A place in the list. The row that shows it listens for a new entry, so a growing reply redraws only itself.</summary>
public sealed class MessageCell(string id, MessageEntry entry, MessageSetting setting, bool isArriving)
{
    MessageEntry entry = entry;

    public string Id { get; } = id;
    public MessageSetting Setting { get; } = setting;
    /// <summary>True until it was drawn once; a new message rises into place.</summary>
    public bool IsArriving { get; set; } = isArriving;
    public event Action? Changed;

    public MessageEntry Entry
    {
        get => entry;
        set { entry = value; Changed?.Invoke(); }
    }

    /// <summary>What a screen reader says for the row.</summary>
    public override string ToString() => $"{entry.Name}, {entry.At.ToLocalTime():t}, {entry.Body}";
}
