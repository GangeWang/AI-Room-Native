using AIROOM.Desktop.Backend;

namespace AIROOM.Desktop.Pages.Live;

/// <summary>Do not apply a second device change while the first is still using the old setup.</summary>
internal sealed class StageActions(Workstation station)
{
    readonly LiveEdits writes = new();
    public Workstation Station => station;
    public LiveState? Current { get; private set; }
    public event Action? Refresh;
    public bool Editable => Current?.CanSetUp == true && !writes.Pending;
    public bool CanDisconnect => Current?.CanDisconnect == true && !writes.Pending;

    public void Accept(LiveState state)
    {
        Current = state;
        Refresh?.Invoke();
    }

    readonly LiveEdits tuning = new();
    public Task Flush() => Task.WhenAll(writes.Flush(), tuning.Flush());

    public Task<bool> Tune(object change) => Current?.CanSetUp == true
        ? tuning.Track(station.Do("stage.character", change))
        : Task.FromResult(false);

    public async Task<bool> Change(string method, object? fields = null)
    {
        if (!Editable) return false;
        return await Request(station.Do(method, fields));
    }

    public async Task<int?> Match(string agent)
    {
        if (!Editable) return null;
        return await Request(station.Ask<int?>("stage.match", new { agent }));
    }

    public async Task<bool> Disconnect(string method, object? fields = null)
    {
        if (!CanDisconnect) return false;
        return await Request(station.Do(method, fields));
    }

    async Task<T> Request<T>(Task<T> work)
    {
        var result = writes.Track(work);
        Refresh?.Invoke();
        try { return await result; }
        finally { Refresh?.Invoke(); }
    }
}
