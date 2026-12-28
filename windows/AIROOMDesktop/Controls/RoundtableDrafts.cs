namespace AIROOM.Desktop.Controls;

/// <summary>Text belongs to a topic. An acknowledgement belongs to one send,
/// and does not cover anything typed afterwards, even the same words.</summary>
internal sealed class RoundtableDrafts
{
    internal sealed class Pending(Guid topic, string text)
    {
        public Guid Topic { get; } = topic;
        public string Text { get; } = text;
        internal bool Edited { get; set; }
    }

    readonly Dictionary<Guid, string> drafts = [];
    readonly Dictionary<Guid, Pending> waiting = [];

    public string Text(Guid topic) => drafts.GetValueOrDefault(topic, "");

    public void Type(Guid topic, string text)
    {
        if (waiting.TryGetValue(topic, out var sent)) sent.Edited = true;
        if (text.Length == 0) drafts.Remove(topic);
        else drafts[topic] = text;
    }

    public bool CanSend(Guid topic) => !waiting.ContainsKey(topic) && !string.IsNullOrWhiteSpace(Text(topic));

    public Pending? Begin(Guid topic)
    {
        if (!CanSend(topic)) return null;
        return waiting[topic] = new Pending(topic, Text(topic));
    }

    /// <returns>Whether the editor may clear this topic's visible text.</returns>
    public bool Finish(Pending sent, bool accepted)
    {
        if (!ReferenceEquals(waiting.GetValueOrDefault(sent.Topic), sent)) return false;
        waiting.Remove(sent.Topic);
        return accepted && !sent.Edited && drafts.Remove(sent.Topic);
    }
}
