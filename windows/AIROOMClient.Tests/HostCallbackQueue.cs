using System.Runtime.CompilerServices;
using System.Threading.Channels;
using AIROOM.Client;

namespace AIROOM.Client.Tests;

/// <summary>Drives the simulated UI serially without blocking the workers that deliver host replies.</summary>
internal sealed class HostCallbackQueue(TimeSpan timeout, Func<int> hostCount)
{
    private readonly Channel<Action> queue = Channel.CreateUnbounded<Action>();
    private int taken;

    public void Post(Action action) => queue.Writer.TryWrite(action);

    public async Task RunUntil(HostClient client, Func<bool> until,
        [CallerArgumentExpression(nameof(until))] string? condition = null)
    {
        // One deadline for the whole wait, including unrelated callbacks.
        using var deadline = new CancellationTokenSource(timeout);
        while (!until())
        {
            var action = await Dequeue(client, condition, deadline.Token);
            action();
        }
    }

    public async Task<Action> HoldNextFrame(HostClient client)
    {
        using var deadline = new CancellationTokenSource(timeout);
        return await Dequeue(client, "a queued frame", deadline.Token);
    }

    private async Task<Action> Dequeue(HostClient client, string? condition, CancellationToken deadline)
    {
        try
        {
            var action = await queue.Reader.ReadAsync(deadline);
            taken++;
            return action;
        }
        catch (OperationCanceledException error) when (deadline.IsCancellationRequested)
        {
            throw new TimeoutException(
                $"Waiting for {condition}, state {client.State}, hosts {hostCount()}, " +
                $"callbacks taken {taken}, queued {queue.Reader.Count}. {client.Failure?.Message}", error);
        }
    }
}
