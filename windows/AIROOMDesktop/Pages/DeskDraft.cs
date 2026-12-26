namespace AIROOM.Desktop.Pages;

/// <summary>
/// Whose text is in the editor. The page types and tells the host; the host changes the text only when a
/// message went out, another topic was opened or a backup came back. Every change made here has a number, and
/// the host sends the last one it knows along with its text, so an echo of older typing is told apart.
/// </summary>
public sealed class DeskDraft
{
    /// <summary>`DeskPage.Draft` in AIROOMHostKit.</summary>
    public sealed record Known(string Text, int Edit, Guid? After);
    public enum Step { Nothing, Replace, SendAgain }

    Guid? topic, after;
    bool isOpen, wasCutOff, waitingForMessage;
    int heard;

    public string Text { get; private set; } = "";
    /// <summary>The number of the last change made here.</summary>
    public int Edit { get; private set; }

    // Like Swift String.count, count extended grapheme clusters, not UTF-16
    // units. A CRLF pair, a combining accent and a joined emoji each count as one.
    public static bool Fits(string text, int limit)
    {
        if (limit <= 0 || text.Length <= limit) return true;
        var elements = System.Globalization.StringInfo.GetTextElementEnumerator(text);
        while (elements.MoveNext()) if (--limit < 0) return false;
        return true;
    }

    /// <summary>The owner typed. Returns the number to send along.</summary>
    public int Type(string text)
    {
        Text = text;
        return ++Edit;
    }

    /// <summary>The message was taken, so the editor is empty now.</summary>
    public void Sent()
    {
        Text = "";
        waitingForMessage = true;
    }

    /// <summary>The host did not take the last change. What it says next counts again.</summary>
    public void Refused() => Edit = heard;

    /// <summary>The host ended. The next one knows at most what was saved.</summary>
    public void CutOff() => wasCutOff = true;

    /// <summary>What the host has. Replace: show <see cref="Text"/>. SendAgain: tell it <see cref="Text"/>.</summary>
    public Step Hear(Guid? topic, Known known)
    {
        // The submit acknowledgement can arrive before the view containing that message.
        // Any text written in between belongs to the next draft, even if the host then stopped.
        var typedAfterSend = waitingForMessage && Text.Length > 0 && known.After.HasValue;
        var isSame = topic == this.topic && (known.After == after || typedAfterSend);
        if (isOpen && wasCutOff && isSame && known.Text != Text)
        {
            wasCutOff = waitingForMessage = false;
            after = known.After;
            heard = known.Edit;
            return Step.SendAgain;
        }
        // The host has yet to read what was typed since. It will say so with a later number.
        if (isOpen && !wasCutOff && known.Edit < Edit) return Step.Nothing;
        waitingForMessage = false;
        var isAnotherTopic = topic != this.topic;
        (isOpen, wasCutOff, this.topic, after, Edit, heard) = (true, false, topic, known.After, known.Edit, known.Edit);
        if (known.Text == Text && !isAnotherTopic) return Step.Nothing;
        Text = known.Text;
        return Step.Replace;
    }
}
