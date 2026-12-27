using AIROOM.Client;
using AIROOM.Desktop.Backend;

namespace AIROOM.Desktop.Pages.Live;

// Display-only data. No OBS password or avatar authorization is sent by the host.
internal sealed record ShowStatus(Guid Run, Guid? Room, string Topic, string[] Hosts, int Delay, int Turns, int Minutes,
    bool Active, int Completed, DateTimeOffset? StartedAt, string Subtitle, string? Speaker, string Summary,
    bool CanEdit, bool CanSave, bool CanStart, bool RoomBusy, bool DuplicatePort);

internal sealed record StageStatus(bool Speech, bool Vts, bool Bodies, bool HasBody, bool Busy, bool Rehearsing,
    string? Launch, string? Warning, string? SpeechProblem, string Subtitle, string? Speaking);

internal sealed record BroadcastStatus(bool Enabled, int Port, bool HasPassword, string Output, bool Notes,
    string Connection, string? Detail, string? Scene, string? Status, string? Warning, bool Pending, bool CanRetry, bool CanConfirm)
{
    public string OutputName => Output switch
    {
        "record" => T.Of("開始錄影", "Start recording"),
        "stream" => T.Of("開始串流", "Start streaming"),
        "streamAndRecord" => T.Of("錄影並串流", "Record and stream"),
        _ => T.Of("不變更輸出", "Leave outputs alone"),
    };
}

internal sealed record VoiceChoice(string Id, string Name, string Language);
internal sealed record StudioOption(string Id, string Name);

internal sealed record HostLook(MemberLook Look, bool Enabled, bool Participating, bool Busy, string? Note,
    string Voice, double Rate, double Pitch, bool Avatar, int Port, bool HasToken, string Connection, string? Detail,
    string Model, string ModelName, StudioOption[] Models, bool Rig, string Mouth, string? Diagnostic,
    StudioOption[] Hotkeys, Dictionary<string, string> Mapping);

internal sealed record LiveState(ShowStatus Show, StageStatus Stage, BroadcastStatus Obs,
    IReadOnlyList<HostLook> Cast, IReadOnlyList<VoiceChoice> Voices)
{
    public IReadOnlyList<HostLook> Enabled => [.. Cast.Where(member => member.Enabled)];
    // Disconnecting an idle studio does not write or forget the saved connection.
    public bool CanDisconnect => !Show.Active && !Stage.Busy && !Obs.Pending;
    public bool CanSetUp => Show.CanEdit && Show.CanSave && CanDisconnect;

    public static LiveState? Read(HostView view)
    {
        if (view.Value<ShowStatus>("show") is not { } show ||
            view.Value<StageStatus>("stage") is not { } stage ||
            view.Value<BroadcastStatus>("obs") is not { } obs) return null;
        return new(show, stage, obs, view.Entries<HostLook>("members"), view.Entries<VoiceChoice>("voices"));
    }
}
