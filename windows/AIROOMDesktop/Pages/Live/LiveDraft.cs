using System.Globalization;

namespace AIROOM.Desktop.Pages.Live;

/// <summary>One draft per input in this show. Acknowledging an old edit cannot clear new typing.</summary>
internal sealed class LiveDraft
{
    internal enum Source { Host, Viewer }
    internal sealed record Submission(Guid Run, Source From, string Text, string Name);
    public Guid Run { get; private set; }
    public string Name { get; private set; } = "";
    readonly string[] texts = ["", ""];
    readonly Submission?[] pending = new Submission?[2];
    readonly bool[] edited = new bool[2];
    public event Action? Changed;

    public void Bind(Guid run)
    {
        if (Run == run) return;
        Run = run;
        Name = "";
        texts[0] = texts[1] = "";
        Array.Clear(pending);
        Array.Clear(edited);
        Changed?.Invoke();
    }

    public string Text(Source from) => texts[(int)from];

    public void Type(Source from, string value)
    {
        texts[(int)from] = value;
        edited[(int)from] = true;
    }

    public void Rename(string value) => Name = value;

    static bool Fits(string value, int limit) => new StringInfo(value.Trim()).LengthInTextElements <= limit;

    public bool CanSend(Source from) =>
        Run != Guid.Empty && pending[(int)from] is null && !string.IsNullOrWhiteSpace(Text(from)) &&
        (from == Source.Host ? Fits(Text(from), 2000) : Fits(Text(from), 500) && Fits(Name, 32));

    public Submission? Begin(Source from)
    {
        if (!CanSend(from)) return null;
        var submission = new Submission(Run, from, Text(from), from == Source.Viewer ? Name : "");
        pending[(int)from] = submission;
        edited[(int)from] = false;
        Changed?.Invoke();
        return submission;
    }

    public void End(Submission submitted, bool accepted)
    {
        var index = (int)submitted.From;
        if (!ReferenceEquals(pending[index], submitted)) return;
        pending[index] = null;
        if (accepted && !edited[index]) texts[index] = "";
        Changed?.Invoke();
    }
}
