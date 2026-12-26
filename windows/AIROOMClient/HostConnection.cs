using System.Text.Json;

namespace AIROOM.Client;

/// <summary>One conversation with one host over its two streams, from its greeting until it ends.</summary>
public sealed class HostConnection
{
    private readonly Stream input;
    private readonly Action<JsonElement> received;
    private readonly TaskCompletionSource<string> hello = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private readonly record struct Pending(TaskCompletionSource<JsonElement> Answer, Action? Accepted);
    private readonly Dictionary<int, Pending> calls = [];
    private readonly Lock gate = new();
    private int last;
    private bool ended;

    /// <param name="input">What the host reads.</param>
    /// <param name="output">What the host writes.</param>
    /// <param name="received">Every line that is no answer, in order, on a background thread.</param>
    public HostConnection(Stream input, Stream output, Action<JsonElement> received)
    {
        this.input = input;
        this.received = received;
        Ended = Task.Run(() => Read(output));
    }

    /// <summary>Ends with the host, never with an error.</summary>
    public Task Ended { get; }

    /// <summary>The host's version. Fails when the host speaks another protocol or says nothing.</summary>
    public Task<string> Hello => hello.Task;

    public async Task<T?> Call<T>(string call, object? with = null) =>
        (await Call(call, with).ConfigureAwait(false)).Deserialize<T>(HostWire.Options);

    public Task<JsonElement> Call(string call, object? with = null) => Call(call, with, null);

    // Only the reader knows which frames came after a successful reply.
    // A continuation awaiting the Task may run after several more frames.
    internal Task<JsonElement> Call(string call, object? with, Action? accepted)
    {
        var answer = new TaskCompletionSource<JsonElement>(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (gate)
        {
            if (ended) return Task.FromException<JsonElement>(new HostException(HostException.Gone, ""));
            var id = ++last;
            calls[id] = new Pending(answer, accepted);
            byte[] line = [.. JsonSerializer.SerializeToUtf8Bytes(new { id, call, with = with ?? new object() }, HostWire.Options), (byte)'\n'];
            // The lines must leave in the order of the calls, so this stays inside the lock.
            // The host always reads, whatever it is doing.
            try { input.Write(line); input.Flush(); }
            catch (Exception error) when (error is IOException or ObjectDisposedException)
            {
                calls.Remove(id);
                answer.SetException(new HostException(HostException.Gone, ""));
            }
        }
        return answer.Task;
    }

    private async Task Read(Stream output)
    {
        try
        {
            using var reader = new StreamReader(output, leaveOpen: true);
            while (await reader.ReadLineAsync().ConfigureAwait(false) is { } line)
            {
                using var document = JsonDocument.Parse(line);
                Take(document.RootElement.Clone());
            }
        }
        catch (Exception error) when (error is IOException or JsonException or InvalidOperationException or KeyNotFoundException or FormatException) { }
        finally { Finish(); }
    }

    private void Finish()
    {
        TaskCompletionSource<JsonElement>[] unanswered;
        lock (gate)
        {
            ended = true;
            unanswered = [.. calls.Values.Select(call => call.Answer)];
            calls.Clear();
        }
        hello.TrySetException(new HostException(HostException.Gone, ""));
        foreach (var call in unanswered) call.TrySetException(new HostException(HostException.Gone, ""));
        // Nobody has to look at it.
        _ = hello.Task.Exception;
    }

    private void Take(JsonElement line)
    {
        if (line.TryGetProperty("hello", out var greeting))
        {
            var protocol = greeting.GetProperty("protocol").GetInt32();
            if (protocol == HostWire.Version) hello.TrySetResult(greeting.GetProperty("version").GetString() ?? "");
            else hello.TrySetException(new HostException("protocol", $"{protocol}"));
        }
        else if (line.TryGetProperty("id", out var id))
        {
            // Parse first. If the response is incomplete, Finish must also settle this request.
            var number = id.GetInt32();
            HostException? failure = null;
            JsonElement value = default;
            if (line.TryGetProperty("error", out var error))
                failure = new HostException(error.GetProperty("code").GetString()!, error.GetProperty("message").GetString() ?? "");
            else value = line.GetProperty("ok");
            Pending pending;
            lock (gate)
            {
                if (!calls.Remove(number, out pending)) return;
            }
            if (failure is null)
            {
                pending.Accepted?.Invoke();
                pending.Answer.TrySetResult(value);
            }
            else pending.Answer.TrySetException(failure);
        }
        else if (!line.TryGetProperty("error", out _)) received(line);
    }
}
