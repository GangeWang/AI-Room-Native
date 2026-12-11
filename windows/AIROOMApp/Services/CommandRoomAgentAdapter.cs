using System.Text.Json.Nodes;
using AIROOMApp.ViewModels;
using AIROOMCore;

namespace AIROOMApp.Services;

/// <summary>Maps room members to the app's configured executors and account quota.</summary>
internal sealed class CommandRoomAgentAdapter : ICommandRoomExecution, ICommandRoomWorkspaceWorker
{
    sealed record Member(Executor Executor, string Name, string Model, string Effort);
    WorkbenchModel.CommandRoomCheckpoint archive;
    NativeSettings settings = new();
    IReadOnlyDictionary<MemberID, Member> members = new Dictionary<MemberID, Member>();
    IReadOnlyDictionary<Executor, AccountQuota?> quotas = new Dictionary<Executor, AccountQuota?>();

    public CommandRoomAgentAdapter(WorkbenchModel model, WorkbenchModel.CommandRoomCheckpoint archive)
    {
        this.archive = archive;
        Refresh(model);
    }

    public void Refresh(WorkbenchModel model, WorkbenchModel.CommandRoomCheckpoint? checkpoint = null)
    {
        archive = checkpoint ?? archive;
        settings = CoreJson.Deserialize<NativeSettings>(CoreJson.Serialize(model.Archive.Settings));
        settings.WorkspacePath = "";
        members = model.EnabledMemberIDs.Where(member => !model.BusyAgents.Contains(member)).ToDictionary(member => member, member =>
        {
            var card = model.Card(member);
            return new Member(model.ExecutorOf(member), model.MemberName(member), card?.DefaultModel ?? "", card?.DefaultEffort ?? "");
        });
        quotas = members.Values.Select(member => member.Executor).Distinct().ToDictionary(executor => executor, model.QuotaFor);
    }

    public Executor ExecutorFor(MemberID member) => members.GetValueOrDefault(member)?.Executor ?? member.BuiltInExecutor ?? Executor.Claude;
    public CommandRoomConversationBinding BindingFor(MemberID member)
    {
        var configured = members.GetValueOrDefault(member);
        return new(member, ExecutorFor(member), CommandPlan.ResolveExecutable(ExecutorFor(member), settings) ?? "",
            configured?.Model ?? "", configured?.Effort ?? "");
    }

    public static CommandRoomConversationBinding CurrentBinding(WorkbenchModel model, MemberID member)
    {
        var executor = model.ExecutorOf(member);
        var card = model.Card(member);
        return new(member, executor, CommandPlan.ResolveExecutable(executor, model.Archive.Settings) ?? "",
            card?.DefaultModel ?? "", card?.DefaultEffort ?? "");
    }

    public string NameFor(MemberID member) => members.GetValueOrDefault(member)?.Name ?? member.RawValue;
    public bool HasTools(MemberID member) => ExecutorFor(member) is Executor.Claude or Executor.Codex;

    public bool Available(MemberID member)
    {
        if (!members.TryGetValue(member, out var configured)) return false;
        var executor = configured.Executor;
        if (CommandPlan.ResolveExecutable(executor, settings) is null) return false;
        var quota = quotas.GetValueOrDefault(executor);
        if (archive.Quota(executor) is { } waiting)
        {
            if (!waiting.Recovered(quota)) return false;
            archive.SetQuota(executor, null);
        }
        return !QuotaSignal.Blocks(quota);
    }

    public Task<ICommandRoomConversation> OpenAsync(MemberID member, string folder, string server,
        Func<string, JsonObject, CancellationToken, Task<JsonObject>> tools, CancellationToken cancellation)
    {
        var configured = members[member];
        if (!CommandRoomDraft.CanCommand(configured.Executor))
            throw new IOException("此執行器無法開啟指揮室常駐會話。");
        var binary = CommandPlan.ResolveExecutable(configured.Executor, settings)
            ?? throw NativeCLIError.ExecutableMissing(configured.Executor.ExecutableName());
        var companion = Path.Combine(AppContext.BaseDirectory, "airoom-body.exe");
        if (!File.Exists(companion)) throw new IOException("找不到指揮室工具程式。");
        return Task.Run<ICommandRoomConversation>(() =>
        {
            cancellation.ThrowIfCancellationRequested();
            var session = new CommandRoomConversation(configured.Executor, binary, folder, companion, server,
                configured.Model, configured.Effort, tools);
            if (cancellation.IsCancellationRequested)
            {
                session.Dispose();
                cancellation.ThrowIfCancellationRequested();
            }
            return new ObservedConversation(this, member, configured.Executor, session);
        }, cancellation);
    }

    public bool UsesWorkspace(MemberID member) => ExecutorFor(member) is Executor.Antigravity or Executor.DeepSeek;

    public Task<CommandRoomAgentReply> AskAsync(MemberID member, string workspace, string prompt,
        CancellationToken cancellation) => RunOnceAsync(member, workspace, prompt, ExecutionAccess.CommandRoomRead, cancellation);

    public Task<CommandRoomAgentReply> RunWorkspaceAsync(MemberID member, string workspace, string prompt,
        CancellationToken cancellation) => RunOnceAsync(member, workspace, prompt, ExecutionAccess.CommandRoomWrite, cancellation);

    async Task<CommandRoomAgentReply> RunOnceAsync(MemberID member, string workspace, string prompt,
        ExecutionAccess access, CancellationToken cancellation)
    {
        var configured = members[member];
        var runner = new CliProcessRunner();
        runner.SetDefaults(member, configured.Executor, configured.Model, configured.Effort);
        var sent = false;
        runner.Observer = (agent, outcome) =>
        {
            if (outcome == CallEvent.Delivered) sent = true;
            archive.RecordCall(agent, outcome);
        };
        try
        {
            var answer = await runner.RunAsync(agent: member, prompt: prompt, settings: settings, fallbackWorkspace: workspace,
                access: access, cancellationToken: cancellation).ConfigureAwait(false);
            return new(answer);
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            return new("", "成員已停止。", sent);
        }
        catch (Exception error)
        {
            var quota = QuotaSignal.IsQuotaFailure(error.Message);
            if (quota) RecordQuota(member, configured.Executor, error.Message);
            var rejectedLogin = error.Message.Contains("Failed to authenticate", StringComparison.OrdinalIgnoreCase)
                || error.Message.Contains("Not logged in", StringComparison.OrdinalIgnoreCase);
            return new("", CommandRoomProtocol.Text(error.Message, 1400), sent && !rejectedLogin, quota);
        }
    }

    void RecordQuota(MemberID member, Executor executor, string error)
    {
        DateTimeOffset? reset;
        try { reset = QuotaSignal.ResetHint(error); }
        catch (ArgumentOutOfRangeException) { reset = null; }
        archive.SetQuota(executor, new(Guid.NewGuid(), member, executor, "指揮室", DateTimeOffset.Now,
            reset, false, "等候額度恢復。"));
    }

    sealed class ObservedConversation(CommandRoomAgentAdapter adapter, MemberID member, Executor executor,
        ICommandRoomConversation session) : ICommandRoomConversation
    {
        public async Task<CommandRoomAgentReply> SendAsync(string prompt, CancellationToken cancellation)
        {
            adapter.archive.RecordCall(member, CallEvent.Attempt);
            var reply = await session.SendAsync(prompt, cancellation).ConfigureAwait(false);
            if (reply.Sent) adapter.archive.RecordCall(member, CallEvent.Delivered);
            adapter.archive.RecordCall(member, (reply.Sent, reply.Error) switch
            {
                (false, _) => CallEvent.NotSent,
                (true, null) => CallEvent.Completed,
                _ => CallEvent.Unknown,
            });
            if (reply.QuotaExhausted) adapter.RecordQuota(member, executor, reply.Error ?? "");
            return reply;
        }

        public void Dispose() => session.Dispose();
    }
}
