using System.Net;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Xunit;

namespace AIROOM.Client.Tests;

/// <summary>One synthetic VTS endpoint. Only an OS-assigned IPv4 loopback port is used.</summary>
internal sealed class BodyAvatarPeer : IDisposable
{
    readonly TcpListener listener = new(IPAddress.Loopback, 0);
    readonly CancellationToken deadline;
    public BodyAvatarPeer(CancellationToken deadline)
    {
        this.deadline = deadline;
        listener.Start();
    }

    public int Port => ((IPEndPoint)listener.LocalEndpoint).Port;
    public bool Pending => listener.Pending();
    public void Dispose() => listener.Stop();

    public async Task<WebSocket> Accept()
    {
        var stream = await listener.AcceptSocketAsync(deadline);
        var channel = new NetworkStream(stream, ownsSocket: true);
        try
        {
            var header = new List<byte>();
            byte[] next = new byte[1];
            while (header.Count < 16384)
            {
                await channel.ReadExactlyAsync(next, deadline);
                header.Add(next[0]);
                if (header.Count >= 4 && header[^4] == 13 && header[^3] == 10 && header[^2] == 13 && header[^1] == 10) break;
            }
            var key = Encoding.ASCII.GetString(header.ToArray()).Split("\r\n")
                .Single(line => line.StartsWith("Sec-WebSocket-Key:", StringComparison.OrdinalIgnoreCase)).Split(':')[1].Trim();
            var challenge = Encoding.ASCII.GetBytes(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
            // RFC 6455 fixes the upgrade response to SHA-1.
            var accept = Convert.ToBase64String(SHA1.HashData(challenge));
            await channel.WriteAsync(Encoding.ASCII.GetBytes("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n" +
                $"Connection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n"), deadline);
            return WebSocket.CreateFromStream(channel, isServer: true, subProtocol: null, Timeout.InfiniteTimeSpan);
        }
        catch
        {
            await channel.DisposeAsync();
            throw;
        }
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
