using System.Text.Json;

namespace AIROOM.Client;

public enum HostState { Starting, Ready, Restarting, Failed, Ended }

/// <summary>
/// Keeps one host running for one data folder. A host that crashes is started again and gets the open pages
/// back; a call it had not answered fails with <see cref="HostException.Gone"/> and is never repeated, because
/// it may have been carried out. Everything public belongs to one thread, the one <c>post</c> leads to.
/// </summary>
public sealed class HostClient(Func<IHostProcess> launch, string root, Action<Action> post, TimeProvider? time = null)
{
    private readonly TimeProvider time = time ?? TimeProvider.System;
    private readonly Dictionary<(string, string), HostView> views = [];
    private readonly Queue<long> crashes = [];
    private IHostProcess? process;
    private HostConnection? connection;
    private ViewStream? stream;
    private bool wasReady;

    // One reader per connection. Both the Swift host and the sample player
    // acknowledge Open before they emit its first frame. Bind in that order,
    // before handing anything to the interface thread's independent queue.
    private sealed class ViewStream
    {
        private readonly Dictionary<(string, string), HostView> active = [];

        public void Accepted(HostView view, bool opening)
        {
            var key = (view.Name, view.Key);
            if (opening) active[key] = view;
            else if (ReferenceEquals(active.GetValueOrDefault(key), view)) active.Remove(key);
        }

        public HostView? Target(JsonElement line) =>
            line.TryGetProperty("view", out var name)
                ? active.GetValueOrDefault((name.GetString()!, line.GetProperty("key").GetString()!))
                : null;
    }

    /// <summary>Runs once per start, after the greeting and before the folder is opened, on a background thread.</summary>
    public Func<HostConnection, Task>? Prepare { get; init; }
    public HostState State { get; private set; } = HostState.Starting;
    /// <summary>Why <see cref="State"/> is <see cref="HostState.Failed"/>.</summary>
    public HostException? Failure { get; private set; }
    public string Version { get; private set; } = "";
    public event Action? StateChanged;
    /// <summary>What the host says that belongs to no page: its name and its content.</summary>
    public event Action<string, JsonElement>? Said;

    public void Start() => _ = Connect();

    private async Task Connect()
    {
        IHostProcess? started = null;
        HostConnection? connected = null;
        try
        {
            process = started = launch();
            var incoming = stream = new ViewStream();
            connection = connected = new HostConnection(started.Input, started.Output, line =>
            {
                var target = incoming.Target(line);
                post(() => Take(line, incoming, target));
            });
            _ = connected.Ended.ContinueWith(_ => post(() => Lost(started)), TaskScheduler.Default);
            var version = await connected.Hello.ConfigureAwait(false);
            if (Prepare is { } prepare) await prepare(connected).ConfigureAwait(false);
            await connected.Call("start", new { protocol = HostWire.Version, root = root.Replace('\\', '/') }).ConfigureAwait(false);
            post(() =>
            {
                if (process != started) return;
                Version = version;
                foreach (var view in views.Values) Subscribe(view, opening: true);
                wasReady = true;
                Become(HostState.Ready);
            });
        }
        catch (HostException error) when (error.Code == HostException.Gone) { } // `Lost` decides what now.
        catch (Exception error)
        {
            post(() =>
            {
                if (process != started || State == HostState.Ended) return;
                Failure = error as HostException ?? new HostException("launch", error.Message);
                Forget();
                Become(HostState.Failed);
            });
        }
    }

    /// <summary>Starts over after a failure the owner has dealt with.</summary>
    public void Retry()
    {
        if (State != HostState.Failed) return;
        crashes.Clear();
        Failure = null;
        Become(HostState.Starting);
        Start();
    }

    public HostView Open(string view, string key = "")
    {
        if (!views.TryGetValue((view, key), out var opened)) views[(view, key)] = opened = new HostView(view, key);
        else return opened;
        if (State == HostState.Ready) Subscribe(opened, opening: true);
        return opened;
    }

    public void Close(HostView view)
    {
        var key = (view.Name, view.Key);
        if (!ReferenceEquals(views.GetValueOrDefault(key), view)) return;
        views.Remove(key);
        if (State == HostState.Ready) Subscribe(view, opening: false);
    }

    public Task<JsonElement> Call(string call, object? with = null) =>
        State == HostState.Ready && connection is { } open ? open.Call(call, with)
            : Task.FromException<JsonElement>(new HostException(HostException.Gone, ""));

    public async Task<T?> Call<T>(string call, object? with = null) => (await Call(call, with)).Deserialize<T>(HostWire.Options);

    /// <summary>Asks the host to save and end. A reason comes back when something would be lost and <paramref name="force"/> is false.</summary>
    public async Task<string?> Quit(bool force = false)
    {
        if (State != HostState.Ready || connection is not { } open || process is not { } running)
        {
            // A page may be holding edits for the replacement host. Let the owner wait for it.
            if (!force && wasReady && State != HostState.Ended) return HostException.Gone;
            End();
            return null;
        }
        var answer = await open.Call("quit", new { force });
        if (answer.TryGetProperty("reason", out var reason) && reason.ValueKind == JsonValueKind.String) return reason.GetString();
        var ended = open.Ended;
        End();
        if (await Task.WhenAny(ended, Task.Delay(TimeSpan.FromSeconds(5), time)) != ended) running.Kill();
        return null;
    }

    private void End() { Forget(); Become(HostState.Ended); }

    private void Subscribe(HostView view, bool opening)
    {
        if (stream is not { } incoming || connection is not { } open) return;
        _ = Quietly(open.Call(opening ? "open" : "close", new { view = view.Name, key = view.Key },
                              () => incoming.Accepted(view, opening)));
    }

    /// <summary>For calls whose failure shows elsewhere: in the view, or in <see cref="State"/>.</summary>
    private static async Task Quietly(Task task) { try { await task.ConfigureAwait(false); } catch (HostException) { } }

    private void Take(JsonElement line, ViewStream from, HostView? target)
    {
        // Reconnection keeps existing page objects, but replaces the stream.
        if (!ReferenceEquals(stream, from)) return;
        if (target is not null)
        {
            // Closing and reopening a route creates a different object even
            // when its name and key still match the frame waiting in the queue.
            if (ReferenceEquals(views.GetValueOrDefault((target.Name, target.Key)), target)) target.Apply(line);
        }
        else if (line.TryGetProperty("event", out var what)) Said?.Invoke(what.GetString()!, line.GetProperty("with"));
    }

    private void Lost(IHostProcess which)
    {
        if (process != which) return;
        Forget();
        var now = time.GetTimestamp();
        crashes.Enqueue(now);
        while (time.GetElapsedTime(crashes.Peek(), now) > TimeSpan.FromMinutes(1)) crashes.Dequeue();
        foreach (var view in views.Values.ToArray()) view.Outdate();
        // One that keeps crashing would only wear the disk and hide the reason.
        if (crashes.Count > 3)
        {
            Failure = new HostException("crashing", "");
            Become(HostState.Failed);
            return;
        }
        Become(HostState.Restarting);
        Start();
    }

    /// <summary>Closing its input makes a host that still runs save and end.</summary>
    private void Forget()
    {
        var old = process;
        process = null;
        connection = null;
        stream = null;
        if (old is null) return;
        try { old.Input.Dispose(); } catch (IOException) { }
        old.Dispose();
    }

    private void Become(HostState state) { State = state; StateChanged?.Invoke(); }
}
