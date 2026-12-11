using System.IO.Pipes;
using System.Security.AccessControl;
using AIROOMCore;

namespace AIROOMApp.Services;

/// <summary>
/// AI Room's end of the bodies' local pipe. It only hands each body its
/// settings and says who holds the floor; it never speaks or moves for
/// anyone. The pipe lives in this user's namespace (the default ACL already
/// keeps other users out), and a body must present the show's random secret
/// before it gets anything. Windows counterpart of the macOS AF_UNIX hub.
/// </summary>
public sealed class LiveBodyHub : IDisposable
{
    readonly Dictionary<MemberID, LiveBodyConfig> configs;
    readonly Dictionary<MemberID, PipeLink> links = [];
    readonly object gate = new();
    NamedPipeServerStream? listener;
    volatile bool closed;
    MemberID? floor;

    public string PipeName { get; }
    public string Secret { get; }

    public Action<MemberID, string, bool>? OnSpeech;
    public Action<MemberID, string>? OnToken;
    public Action<MemberID, string>? OnStatus;

    public LiveBodyHub(IReadOnlyDictionary<MemberID, LiveBodyConfig> bodyConfigs)
    {
        configs = bodyConfigs.ToDictionary(pair => pair.Key, pair => pair.Value);
        Secret = Guid.NewGuid().ToString() + Guid.NewGuid().ToString();
        PipeName = "airoom-body-" + Guid.NewGuid().ToString("N")[..8];
        _ = Task.Run(AcceptLoop);
    }

    public HashSet<MemberID> Connected
    {
        get
        {
            lock (gate) return [.. links.Keys];
        }
    }

    public MemberID? Floor => floor;

    public void SetFloor(MemberID? member)
    {
        floor = member;
        List<PipeLink> all;
        lock (gate) all = [.. links.Values];
        foreach (var link in all)
        {
            _ = link.Send(new LiveBodyMessage { Kind = LiveBodyMessage.KindFloor, Granted = link.Member == member });
        }
    }

    public void Stop()
    {
        lock (gate)
        {
            if (closed) return;
            closed = true;
            SetFloor(null);
            foreach (var link in links.Values) link.Close();
            links.Clear();
        }
        try { listener?.Dispose(); } catch { }
    }

    public void Dispose() => Stop();

    async Task AcceptLoop()
    {
        while (!closed)
        {
            NamedPipeServerStream server;
            try
            {
                var security = new PipeSecurity();
                var identity = System.Security.Principal.WindowsIdentity.GetCurrent();
                security.AddAccessRule(new PipeAccessRule(identity.User!,
                    PipeAccessRights.FullControl, AccessControlType.Allow));
                security.AddAccessRule(new PipeAccessRule("SYSTEM",
                    PipeAccessRights.ReadWrite, AccessControlType.Allow));
                security.AddAccessRule(new PipeAccessRule("Administrators",
                    PipeAccessRights.ReadWrite, AccessControlType.Allow));
                server = NewRestrictedPipe(PipeName, security);
            }
            catch
            {
                return; // the show is shutting down or the name is gone
            }
            listener = server;
            try
            {
                await server.WaitForConnectionAsync();
            }
            catch
            {
                server.Dispose();
                return;
            }
            var link = new PipeLink(server);
            _ = Task.Run(async () =>
            {
                try
                {
                    await link.ReadLoop(message => Received(message, link));
                }
                catch { }
                Dropped(link);
            });
        }
    }

    void Received(LiveBodyMessage message, PipeLink link)
    {
        lock (gate)
        {
            if (closed) return;
            if (message.Kind == LiveBodyMessage.KindHello)
            {
                var member = configs.FirstOrDefault(pair => pair.Key.RawValue == message.Member).Key;
                if (message.Secret != Secret || message.Member is null
                    || member.RawValue != message.Member
                    || !configs.TryGetValue(member, out var config))
                {
                    link.Close();
                    return;
                }
                if (links.TryGetValue(member, out var existing) && existing != link) existing.Close();
                links[member] = link;
                link.Member = member;
                _ = link.Send(new LiveBodyMessage { Kind = LiveBodyMessage.KindConfig, Config = config });
                _ = link.Send(new LiveBodyMessage { Kind = LiveBodyMessage.KindFloor, Granted = floor == member });
                return;
            }
            // Everything else must come from an introduced body, about itself.
            if (message.Member is null || link.Member is null
                || !links.TryGetValue(link.Member.Value, out var known) || known != link)
            {
                return;
            }
            switch (message.Kind)
            {
                case LiveBodyMessage.KindSpeech:
                    OnSpeech?.Invoke(link.Member.Value, message.Text ?? "", message.Done ?? false);
                    break;
                case LiveBodyMessage.KindToken:
                    if (message.Token is { Length: > 0 } token) OnToken?.Invoke(link.Member.Value, token);
                    break;
                case LiveBodyMessage.KindStatus:
                    if (message.Text is { } text) OnStatus?.Invoke(link.Member.Value, text.Length > 300 ? text[..300] : text);
                    break;
            }
        }
    }

    void Dropped(PipeLink link)
    {
        lock (gate)
        {
            if (link.Member is { } member && links.TryGetValue(member, out var known) && known == link)
            {
                links.Remove(member);
            }
        }
    }

    sealed class PipeLink
    {
        readonly NamedPipeServerStream pipe;
        readonly StreamReader reader;
        readonly SemaphoreSlim sendGate = new(1, 1);
        volatile bool closed;

        public PipeLink(NamedPipeServerStream pipe)
        {
            this.pipe = pipe;
            reader = new StreamReader(pipe);
        }

        public MemberID? Member { get; set; }

        public async Task Send(LiveBodyMessage message)
        {
            await sendGate.WaitAsync();
            try
            {
                if (!closed)
                    await pipe.WriteAsync(System.Text.Encoding.UTF8.GetBytes(message.Line()).AsMemory());
            }
            catch (IOException) { }
            catch (ObjectDisposedException) { }
            finally { sendGate.Release(); }
        }

        public async Task ReadLoop(Action<LiveBodyMessage> handle)
        {
            while (!closed)
            {
                var line = await reader.ReadLineAsync();
                if (line is null) return;
                // A body sends short lines; anything huge is not a body.
                if (line.Length > 1_000_000) { Close(); return; }
                if (LiveBodyMessage.Parse(line) is { } message) handle(message);
            }
        }

        public void Close()
        {
            closed = true;
            try { pipe.Disconnect(); } catch { }
            try { pipe.Dispose(); } catch { }
        }
    }

    /// <summary>The PipeSecurity-taking constructor is internal; reflection
    /// reaches it so the pipe stays restricted to this user. Without it the
    /// plain constructor's default ACL (current user plus administrators)
    /// still applies.</summary>
    static NamedPipeServerStream NewRestrictedPipe(string pipeName, PipeSecurity security)
    {
        var constructor = typeof(NamedPipeServerStream).GetConstructor(
        [
            typeof(string), typeof(PipeDirection), typeof(int), typeof(PipeTransmissionMode), typeof(PipeOptions),
            typeof(int), typeof(int), typeof(PipeSecurity), typeof(PipeAccessRights),
        ]);
        if (constructor is not null)
        {
            return (NamedPipeServerStream)constructor.Invoke(
            [
                pipeName, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous,
                4_096, 4_096, security, PipeAccessRights.ReadWrite,
            ]);
        }
        return new NamedPipeServerStream(pipeName, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
    }
}
