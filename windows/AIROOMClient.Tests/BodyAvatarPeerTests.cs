using System.Net;
using System.Net.Sockets;
using System.Net.WebSockets;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class BodyAvatarPeerTests
{
    [Fact]
    public async Task BothUpgradesFinishBeforeTheRoomWaitsAndAnExtraConnectionStaysPending()
    {
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        await using var peer = new BodyAvatarPeer(deadline.Token);
        var address = new Uri($"ws://127.0.0.1:{peer.Port}/");
        for (int attempt = 0; attempt < 2; attempt++)
        {
            if (attempt == 1) peer.ExpectConnection();
            using var client = new ClientWebSocket();
            client.Options.Proxy = null;
            // A room busy with the pipe has not called Accept yet. Wait for the
            // actual HTTP 101 here, without adding a delay or polling a clock.
            await client.ConnectAsync(address, deadline.Token);
            using var server = await peer.Accept();
            Assert.Equal(WebSocketState.Open, server.State);
        }
        using var extra = new TcpClient(AddressFamily.InterNetwork);
        await extra.ConnectAsync(IPAddress.Loopback, peer.Port, deadline.Token);
        Assert.True(peer.Pending);
    }

    [Fact]
    public async Task AnInterruptedUpgradeCannotUseTheKeyBeforeTheHeaderEnds()
    {
        // Deliver an exact EOF without relying on when TCP reports a half-close.
        using var input = new MemoryStream("GET / HTTP/1.1\r\nSec-WebSocket-Key: fixture\r\n"u8.ToArray());
        await Assert.ThrowsAsync<EndOfStreamException>(
            () => BodyAvatarPeer.ReadUpgradeKey(input, CancellationToken.None));
    }

    [Fact]
    public async Task AnUnterminatedUpgradeIsBounded()
    {
        using var input = new MemoryStream(new byte[16385]);
        await Assert.ThrowsAsync<InvalidDataException>(
            () => BodyAvatarPeer.ReadUpgradeKey(input, CancellationToken.None));
        Assert.Equal(16384, input.Position);
    }

    [Fact]
    public async Task AnUnclaimedFailedUpgradeCannotReplaceTheOriginalAssertion()
    {
        var original = new Xunit.Sdk.XunitException("original assertion");
        var failure = Task.FromException<WebSocket>(new EndOfStreamException());
        var reported = await Record.ExceptionAsync(async () =>
        {
            await using var peer = new BodyAvatarPeer(CancellationToken.None, failure);
            throw original;
        });
        Assert.Same(original, reported);
    }

    [Fact]
    public async Task AcceptStillReportsTheUpgradeFailure()
    {
        var failure = new InvalidDataException("invalid upgrade");
        await using var peer = new BodyAvatarPeer(CancellationToken.None, Task.FromException<WebSocket>(failure));
        Assert.Same(failure, await Assert.ThrowsAsync<InvalidDataException>(() => peer.Accept()));
    }

    [Fact]
    public async Task DisposingThePeerClosesAnUnclaimedSuccessfulUpgrade()
    {
        using var channel = new MemoryStream();
        using var socket = WebSocket.CreateFromStream(channel, isServer: true, subProtocol: null, Timeout.InfiniteTimeSpan);
        var peer = new BodyAvatarPeer(CancellationToken.None, Task.FromResult(socket));
        await peer.DisposeAsync();
        Assert.False(channel.CanRead);
    }

    [Fact]
    public async Task DisposingThePeerInterruptsAnUnclaimedIncompleteUpgrade()
    {
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        using var client = new TcpClient(AddressFamily.InterNetwork);
        await using (var peer = new BodyAvatarPeer(deadline.Token))
        {
            await client.ConnectAsync(IPAddress.Loopback, peer.Port, deadline.Token);
            await client.GetStream().WriteAsync("GET / HTTP/1.1\r\n"u8.ToArray(), deadline.Token);
        }
        // The remote end is still open. Disposal must cancel the outstanding
        // accept or read itself, without waiting for the test deadline.
        Assert.False(deadline.IsCancellationRequested);
    }
}
