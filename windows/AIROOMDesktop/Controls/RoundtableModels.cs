using AIROOM.Desktop.Backend;

namespace AIROOM.Desktop.Controls;

// What the host sends for the roundtable. `RoundtableRows` in AIROOMHostKit.
public sealed record RoundtableRow(Guid Id, string Title, string Kind, string Status);
public sealed record RoundtableOldResult(string Name, string Text);
public sealed record RoundtableOldTopic(Guid Id, string Question, IReadOnlyList<RoundtableOldResult> Results);
public sealed record RoundtableProgress(MemberLook? Look, string Name, bool? Succeeded, bool IsLead);
public sealed record RoundtableHand(string Agent, string Name);
public sealed record RoundtableDetail(
    Guid Id, string Title, string Kind, string Status, string Material, IReadOnlyList<string> Attachments, string Folder,
    bool HasCandidates, bool PeerReview, IReadOnlyList<RoundtableProgress> Members,
    int Completed, int Total, int FindingCount, int Calls, bool IsMissingSome,
    bool? CanContinuePreparing, bool? CanReveal, bool? CanContinueReview, bool? CanSkipReviews,
    string Findings, string? FindingsError, bool CanRecompile,
    bool HasRoom, bool? CanWriteMinutes, string Lead, IReadOnlyList<RoundtableHand> MinutesBy,
    string? PausedReason, bool CanResume, IReadOnlyList<RoundtableHand>? Hands, bool CanPickHand,
    bool CanSpeak, bool IsTalking, string? Adopted, string Conclusion, bool? CanConfirm, string? HandedTo, bool CanHandOff)
{
    public bool IsRevealed => Status is not ("preparing" or "prepared");

    /// <summary>The words of the Mac's topic list.</summary>
    public static string StatusTitle(string status) => status switch
    {
        "preparing" => T.Of("各自準備中", "Preparing"),
        "prepared" => T.Of("待公開", "Ready to reveal"),
        "reviewing" => T.Of("互評與整理問題", "Reviewing"),
        "discussing" => T.Of("審議中", "Deliberating"),
        "conclusion" => T.Of("等你確認結論", "Confirm conclusion"),
        _ => T.Of("已確認", "Confirmed"),
    };
}
public sealed record RoundtableVersion(string Agent, MemberLook? Look, string Name, bool Succeeded, string Text, bool IsAdopted);
public sealed record RoundtableSaid(Guid Id, MemberLook? Look, string Speaker, string Body, bool IsOwn, bool IsReaction, bool IsMinutes, bool IsWorking);
public sealed record RoundtableKindChoice(string Id, string Title, string Detail);
public sealed record RoundtableFormData(bool CanOpen, int MaxFiles, IReadOnlyList<RoundtableKindChoice> Kinds);
public sealed record RoundtableProject(Guid Id, string Title);
