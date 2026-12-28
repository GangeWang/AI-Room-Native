using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>
/// Keeps a text field and one text of a member's card the same, without a save button. What is being
/// typed always wins: the host's text is taken only when it is the answer to the last edit made here,
/// or when nothing was typed. Half-composed Chinese is neither sent nor replaced.
/// </summary>
internal sealed class TypedBox : IPendingEdit
{
    /// <summary>Higher than any edit the host has seen from this window.</summary>
    static int edits;

    readonly TextBox box;
    readonly MemberEditing editing;
    readonly string field;
    readonly string? of;
    readonly DispatcherQueueTimer timer;
    string member = "";
    string last = "";
    /// <summary>The edit whose answer has not come yet. 0: none.</summary>
    int awaited;
    bool isTyped, isComposing;

    /// <param name="of">Which part of the day, or which other member.</param>
    public TypedBox(TextBox box, MemberEditing editing, string field, string? of = null)
    {
        (this.box, this.editing, this.field, this.of) = (box, editing, field, of);
        timer = box.DispatcherQueue.CreateTimer();
        timer.Interval = MemberEditing.Pause;
        timer.IsRepeating = false;
        timer.Tick += (_, _) => _ = Flush();
        box.TextChanged += (_, _) => Changed();
        box.TextCompositionStarted += (_, _) => isComposing = true;
        box.TextCompositionEnded += (_, _) => { isComposing = false; Changed(); if (isTyped) timer.Start(); };
        box.LostFocus += (_, _) => _ = Flush();
        editing.Add(this);
    }

    /// <summary>TextBox ends its lines with a bare carriage return.</summary>
    string Written => box.Text.Replace("\r\n", "\n").Replace('\r', '\n');

    public void Show(string member, TypedText saved)
    {
        if (member != this.member) (this.member, isTyped, awaited) = (member, false, 0);
        else if (isTyped)
        {
            // Left over from a host that stopped.
            if (!isComposing && !timer.IsRunning) timer.Start();
            return;
        }
        else if (isComposing || (awaited != 0 && saved.Edit != awaited)) return;
        awaited = 0;
        if (Written == saved.Text) { last = saved.Text; return; }
        var caret = box.SelectionStart;
        last = saved.Text;
        box.Text = saved.Text;
        box.SelectionStart = Math.Min(caret, box.Text.Length);
    }

    void Changed()
    {
        // Also comes after Show, a little later.
        var now = Written;
        if (now == last) return;
        last = now;
        isTyped = true;
        timer.Stop();
        if (!isComposing) timer.Start();
    }

    public async Task Flush()
    {
        timer.Stop();
        Changed();
        timer.Stop();
        if (!isTyped) return;
        isTyped = false;
        var (whose, edit) = (member, awaited = ++edits);
        var result = await editing.Save("members.text", new { agent = whose, field, of, text = last, edit });
        // After a refusal the field keeps what was typed; the owner has been told.
        if (result == SaveResult.HostLeft && whose == member && awaited == edit) HostLeft();
    }

    public void HostLeft()
    {
        if (awaited == 0) return;
        awaited = 0;
        isTyped = true;
    }
}

/// <summary>The same for a control that is dragged: only the last value of a movement is sent.</summary>
internal sealed class DraggedValue<TValue> : IPendingEdit where TValue : class
{
    readonly DispatcherQueueTimer timer;
    readonly Func<TValue, Task> send;
    TValue? waiting;
    int underway;

    public DraggedValue(DispatcherQueue queue, MemberEditing editing, Func<TValue, Task> send)
    {
        this.send = send;
        timer = queue.CreateTimer();
        timer.Interval = MemberEditing.Pause;
        timer.IsRepeating = false;
        timer.Tick += (_, _) => _ = Flush();
        editing.Add(this);
    }

    /// <summary>While true the control shows what the owner is doing, not what is saved.</summary>
    public bool IsPending => waiting is not null || underway > 0;

    public void Change(TValue value)
    {
        waiting = value;
        timer.Stop();
        timer.Start();
    }

    public async Task Flush()
    {
        timer.Stop();
        if (waiting is not { } value) return;
        waiting = null;
        underway++;
        try { await send(value); } finally { underway--; }
    }

    // A drag that was not confirmed is shown as saved again; the owner sees it move back.
    public void HostLeft() { }
}
