using System.Text.Json.Nodes;

namespace AIROOMCore;

public interface ICommandRoomConversation : IDisposable
{
    Task<CommandRoomAgentReply> SendAsync(string prompt, CancellationToken cancellation);
}

public sealed record CommandRoomConversationBinding(MemberID Member, Executor Executor, string Binary = "",
    string Model = "", string Effort = "");

public interface ICommandRoomExecution : ICommandRoomAgents
{
    Executor ExecutorFor(MemberID member);
    CommandRoomConversationBinding BindingFor(MemberID member) => new(member, ExecutorFor(member));
    string NameFor(MemberID member);
    bool HasTools(MemberID member);
    Task<ICommandRoomConversation> OpenAsync(MemberID member, string folder, string server,
        Func<string, JsonObject, CancellationToken, Task<JsonObject>> tools, CancellationToken cancellation);
}

/// <summary>One persistent Claude Code or Codex session connected to the app-owned room tools.</summary>
public sealed class CommandRoomConversation : ICommandRoomConversation
{
    readonly CommandRoomToolLink link;
    readonly LiveAgentSession session;
    readonly object gate = new();
    readonly List<string> reply = [];
    string? note;
    int closed;

    public CommandRoomConversation(Executor executor, string binary, string folder, string companion, string server,
        string model, string effort, Func<string, JsonObject, CancellationToken, Task<JsonObject>> tools)
    {
        link = new(tools);
        session = new(executor == Executor.Codex ? LiveAgentSession.Kind.Codex : LiveAgentSession.Kind.Claude,
            binary, folder, link.Launch(companion, server), model, effort);
        session.OnReply = text =>
        {
            lock (gate) reply.Add(CommandRoomProtocol.Text(text, 8000));
        };
        session.OnNote = text =>
        {
            lock (gate) note = CommandRoomProtocol.Text(text, 1000);
        };
        session.OnExit = text =>
        {
            lock (gate) note ??= text;
        };
        try { session.Start(); }
        catch { Dispose(); throw; }
    }

    public async Task<CommandRoomAgentReply> SendAsync(string prompt, CancellationToken cancellation)
    {
        PrivacyGuard.ValidatePrompt(prompt);
        if (cancellation.IsCancellationRequested || Volatile.Read(ref closed) != 0)
            return new("", "會話已中止。", Sent: false);
        lock (gate) { reply.Clear(); note = null; }
        var success = await session.SendAndWaitAsync(prompt, 240, cancellation).ConfigureAwait(false);
        if (!success) Dispose();
        lock (gate)
        {
            if (success) return new(string.Join("\n\n", reply));
            var error = note ?? (cancellation.IsCancellationRequested ? "會話已中止。" : "會話中斷或回覆逾時。");
            var sent = !error.Contains("Failed to authenticate", StringComparison.OrdinalIgnoreCase)
                && !error.Contains("Not logged in", StringComparison.OrdinalIgnoreCase);
            return new("", error, sent, QuotaSignal.IsQuotaFailure(error));
        }
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref closed, 1) != 0) return;
        link.Dispose();
        session.Dispose();
    }
}
