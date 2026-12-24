using AIROOM.Client;
using AIROOM.Desktop.Backend;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>A change the owner made that is sent a moment after they stop.</summary>
internal interface IPendingEdit
{
    /// <summary>Sends it now, if there is one.</summary>
    Task Flush();
    /// <summary>The host is being restarted: what it had not confirmed has to be sent again.</summary>
    void HostLeft();
}

internal enum SaveResult { Saved, Refused, HostLeft }

/// <summary>The member the page shows, and the way every part of the page changes them.</summary>
internal sealed class MemberEditing(Workstation station)
{
    static readonly TimeSpan Moment = TimeSpan.FromMilliseconds(400);
    readonly List<IPendingEdit> pending = [];

    public Workstation Station { get; } = station;
    public string Id { get; set; } = "";
    /// <summary>How long after the last key a text is saved.</summary>
    public static TimeSpan Pause => Moment;

    public void Add(IPendingEdit edit) => pending.Add(edit);
    public void Remove(IPendingEdit edit) => pending.Remove(edit);

    /// <summary>Before anything that depends on what was typed, and before leaving a member.</summary>
    public Task Flush() => Task.WhenAll(pending.ToArray().Select(edit => edit.Flush()));
    public void HostLeft() { foreach (var edit in pending) edit.HostLeft(); }

    /// <summary>One deliberate action. What was typed before it is saved first.</summary>
    public async Task<bool> Do(string call, object with)
    {
        await Flush();
        return await Station.Do(call, with);
    }

    /// <summary>For edits that are sent by themselves. A host that has just stopped is not worth a warning: the edit is sent again.</summary>
    public async Task<SaveResult> Save(string call, object with)
    {
        try { await Station.Host.Call(call, with); return SaveResult.Saved; }
        catch (HostException error) when (error.Code == HostException.Gone) { return SaveResult.HostLeft; }
        catch (HostException error) { Station.Refuse(Workstation.Words(error)); return SaveResult.Refused; }
    }
}
