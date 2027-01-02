using System.Net;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Xunit;

namespace AIROOM.Client.Tests;

/// <summary>One synthetic VTS endpoint. Only an OS-assigned IPv4 loopback port is used.</summary>
internal sealed class BodyAvatarPeer : IAsyncDisposable
{
    readonly TcpListener listener = new(IPAddress.Loopback, 0);
    readonly CancellationTokenSource lifetime;
    readonly CancellationToken deadline;
    Task<WebSocket>? opening;

    public BodyAvatarPeer(CancellationToken deadline, Task<WebSocket>? firstUpgrade = null)
    {
        this.deadline = deadline;
        listener.Start();
        lifetime = CancellationTokenSource.CreateLinkedTokenSource(deadline);
        opening = firstUpgrade ?? Upgrade(lifetime.Token);
    }

    public int Port => ((IPEndPoint)listener.LocalEndpoint).Port;
    public bool Pending => listener.Pending();

    // The body starts WinHTTP's three-second receive timeout independently of
    // the room pipe. Answer the upgrade before the test resumes to read status.
    // Take only one connection per trigger so an extra retry remains visible.
    public void ExpectConnection()
    {
        if (opening is not null) throw new InvalidOperationException("An upgrade is already scheduled.");
        opening = Upgrade(lifetime.Token);
    }

    public Task<WebSocket> Accept()
    {
        var connection = opening ?? throw new InvalidOperationException("No upgrade was scheduled.");
        opening = null;
        return connection;
    }

    public async ValueTask DisposeAsync()
    {
        try
        {
            lifetime.Cancel();
            if (opening is not { } unclaimed) return;
            // Only Accept reports an upgrade failure. An abandoned handshake
            // must not replace the assertion that caused the room to unwind.
            WebSocket socket;
            try { socket = await unclaimed.ConfigureAwait(false); }
            catch { return; }
            socket.Dispose();
        }
        finally
        {
            listener.Stop();
            lifetime.Dispose();
        }
    }

    async Task<WebSocket> Upgrade(CancellationToken cancellation)
    {
        var stream = await listener.AcceptSocketAsync(cancellation).ConfigureAwait(false);
        var channel = new NetworkStream(stream, ownsSocket: true);
        try
        {
            var key = await ReadUpgradeKey(channel, cancellation).ConfigureAwait(false);
            var challenge = Encoding.ASCII.GetBytes(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
            // RFC 6455 fixes the upgrade response to SHA-1.
            var accept = Convert.ToBase64String(SHA1.HashData(challenge));
            await channel.WriteAsync(Encoding.ASCII.GetBytes("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n" +
                $"Connection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n"), cancellation).ConfigureAwait(false);
            return WebSocket.CreateFromStream(channel, isServer: true, subProtocol: null, Timeout.InfiniteTimeSpan);
        }
        catch
        {
            await channel.DisposeAsync().ConfigureAwait(false);
            throw;
        }
    }

    internal static async Task<string> ReadUpgradeKey(Stream channel, CancellationToken cancellation)
    {
        // WinHTTP waits for HTTP 101 before sending any WebSocket frames.
        var header = new byte[16384];
        int length = 0;
        while (!header.AsSpan(0, length).EndsWith("\r\n\r\n"u8))
        {
            if (length == header.Length) throw new InvalidDataException("VTS upgrade headers too long.");
            int read = await channel.ReadAsync(header.AsMemory(length), cancellation).ConfigureAwait(false);
            if (read == 0) throw new EndOfStreamException("VTS closed during the HTTP upgrade.");
            length += read;
        }
        return Encoding.ASCII.GetString(header, 0, length).Split("\r\n")
            .Single(line => line.StartsWith("Sec-WebSocket-Key:", StringComparison.OrdinalIgnoreCase)).Split(':')[1].Trim();
    }

    public async Task Request(WebSocket socket, string name, object? data, string? expected = null)
    {
        var bytes = new byte[65536];
        while (true)
        {
            int length = 0;
            ValueWebSocketReceiveResult frame;
            do
            {
                Assert.True(length < bytes.Length);
                frame = await socket.ReceiveAsync(bytes.AsMemory(length), deadline);
                Assert.Equal(WebSocketMessageType.Text, frame.MessageType);
                length += frame.Count;
            } while (!frame.EndOfMessage);
            var request = JsonSerializer.Deserialize<JsonElement>(bytes.AsSpan(0, length));
            var kind = request.GetProperty("messageType").GetString();
            // Live pose frames are deliberately fire-and-forget.
            if (kind == "InjectParameterDataRequest") continue;
            Assert.Equal(name + "Request", kind);
            if (expected is not null)
                Assert.True(request.GetProperty("data").GetProperty("authenticationToken").GetString() == expected);
            if (data is null) return;
            var reply = JsonSerializer.SerializeToUtf8Bytes(new
            {
                apiName = "VTubeStudioPublicAPI", apiVersion = "1.0",
                messageType = name + "Response", requestID = request.GetProperty("requestID").GetString(), data
            });
            await socket.SendAsync(reply.AsMemory(), WebSocketMessageType.Text, true, deadline);
            return;
        }
    }

    public async Task SignIn(WebSocket socket, string issued, bool first)
    {
        if (first) await Request(socket, "AuthenticationToken", new { authenticationToken = issued });
        await Request(socket, "Authentication", new { authenticated = true }, issued);
        await Request(socket, "CurrentModel", new { modelLoaded = true, modelID = "a", modelName = "Fixture" });
    }

    public async Task FinishSetup(WebSocket socket)
    {
        await Request(socket, "ParameterCreation", new { });
        await Request(socket, "HotkeysInCurrentModel", new { availableHotkeys = Array.Empty<string>() });
        await Request(socket, "ExpressionState", new { expressions = Array.Empty<string>() });
    }
}
