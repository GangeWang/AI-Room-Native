using AIROOMApp.ViewModels;
using AIROOMCore;

namespace AIROOMApp.Services;

/// <summary>Adapts the existing filtered read-only CLI and quota samples to room turns.</summary>
internal sealed class CommandRoomAgentAdapter : ICommandRoomAgents
{
    readonly NativeSettings settings;
    readonly IReadOnlyDictionary<MemberID, Executor> executors;
    readonly IReadOnlyDictionary<Executor, AccountQuota?> quotas;
    readonly CliProcessRunner runner = new();
    readonly WorkbenchModel.CommandRoomCheckpoint archive;

    public CommandRoomAgentAdapter(WorkbenchModel model, WorkbenchModel.CommandRoomCheckpoint archive)
    {
        settings = CoreJson.Deserialize<NativeSettings>(CoreJson.Serialize(model.Archive.Settings));
        settings.WorkspacePath = "";
        this.archive = archive;
        executors = model.EnabledMemberIDs.Where(member => !model.BusyAgents.Contains(member))
            .ToDictionary(member => member, model.ExecutorOf);
        quotas = executors.Values.Distinct().ToDictionary(executor => executor, model.QuotaFor);
        foreach (var (member, executor) in executors)
        {
            var card = model.Card(member);
            runner.SetDefaults(member, executor, card?.DefaultModel ?? "", card?.DefaultEffort ?? "");
        }
    }

    public bool Available(MemberID member)
    {
        if (!executors.TryGetValue(member, out var executor)) return false;
        var quota = quotas.GetValueOrDefault(executor);
        if (archive.Quota(executor) is { } waiting)
        {
            if (!waiting.Recovered(quota)) return false;
            archive.SetQuota(executor, null);
        }
        return !QuotaSignal.Blocks(quota);
    }

    public async Task<CommandRoomAgentReply> AskAsync(MemberID member, string workspace, string prompt,
        CancellationToken cancellation)
    {
        var sent = false;
        runner.Observer = (agent, outcome) =>
        {
            if (outcome == CallEvent.Delivered) sent = true;
            archive.RecordCall(agent, outcome);
        };
        try
        {
            var answer = await runner.RunAsync(agent: member, prompt: prompt, settings: settings, fallbackWorkspace: workspace,
                access: ExecutionAccess.CommandRoomRead, cancellationToken: cancellation).ConfigureAwait(false);
            return new(answer);
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            return new("", "成員已停止。", sent);
        }
        catch (Exception error)
        {
            var quota = QuotaSignal.IsQuotaFailure(error.Message);
            if (quota && executors.TryGetValue(member, out var executor))
            {
                DateTimeOffset? reset;
                try { reset = QuotaSignal.ResetHint(error.Message); }
                catch (ArgumentOutOfRangeException) { reset = null; }
                archive.SetQuota(executor, new(Guid.NewGuid(), member, executor, "指揮室", DateTimeOffset.Now,
                    reset, false, "等候額度恢復。"));
            }
            var rejectedLogin = error.Message.Contains("Failed to authenticate", StringComparison.OrdinalIgnoreCase)
                || error.Message.Contains("Not logged in", StringComparison.OrdinalIgnoreCase);
            return new("", CommandRoomProtocol.Text(error.Message, 1400), sent && !rejectedLogin, quota);
        }
    }
}
