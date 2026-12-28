namespace AIROOM.Desktop.Controls;

/// <summary>A topic being written. It outlives the page, so that a look at another page does not lose
/// the material; Start and Cancel end it.</summary>
internal sealed class RoundtableDraft
{
    public static RoundtableDraft Current { get; private set; } = new();
    public static void End() => Current = new();

    public string Title = "", Material = "", Folder = "", Kind = "proposals";
    /// <summary>Paths the host has looked at and accepted.</summary>
    public List<string> Files { get; } = [];
    /// <summary>Those the owner took out; everyone else takes part.</summary>
    public HashSet<string> Left { get; } = [];
    public string Lead = "";
    public bool PeerReview = true;
}
