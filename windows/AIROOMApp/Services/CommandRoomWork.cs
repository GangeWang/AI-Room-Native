using AIROOMApp.ViewModels;
using AIROOMCore;

namespace AIROOMApp.Services;

internal sealed class CommandRoomWork(WorkbenchModel model, CommandRoomLocalCheckout checkout, CommandRoomFiles files,
    CommandRoomDelivery delivery)
{
    CancellationTokenSource? cancellation;
    Task? operation;
    readonly Dictionary<Guid, (CommandRoomAgentAdapter Adapter, CommandRoomLiveRuntime Runtime)> sessions = [];
    Guid? activeConversation;
    CommandRoomConversationBinding? activeBinding;
    SavedState sessionArchive = model.Archive;

    public bool CanPost(Guid id) => activeConversation == id;
    public bool IsBusy => cancellation is not null;
    public event Action? Changed;

    public CommandRoomSetupRecord? Room(Guid id) => CommandRoomArchive.Read(model.Archive.CommandRooms, id);
    public bool IsLocal(CommandRoomHistory room)
    {
        if (!model.StorageAvailable || !CommandRoomLocalCheckout.OwnedBranch(room.Id, room.Branch)
            || Room(room.Id) is not { Head: not null } record) return false;
        try { _ = checkout.Locate(record); return true; }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or WorkspaceError or ArgumentException)
        { return false; }
    }

    public Task SendAsync(Guid id, string message)
    {
        ObserveArchive();
        if (CanPost(id) && sessions.TryGetValue(id, out var active) && activeBinding is { } binding)
        {
            if (CommandRoomAgentAdapter.CurrentBinding(model, binding.Member) != binding)
            {
                Cancel();
                throw new IOException("指揮官設定已變更。舊會話正在停止，請用新設定送出。");
            }
            return active.Runtime.PostAsync(message);
        }
        return WithRoomAsync(id, async (room, archive, token) =>
        {
            if (!sessions.TryGetValue(id, out var session))
            {
                var adapter = new CommandRoomAgentAdapter(model, archive);
                session = (adapter, new(adapter, files, files));
                sessions[id] = session;
            }
            else session.Adapter.Refresh(model, archive);
            activeBinding = session.Adapter.BindingFor(room.Commander);
            activeConversation = id;
            try { await session.Runtime.RunAsync(room, message, next => Save(archive, next), token); }
            finally
            {
                activeConversation = null;
                activeBinding = null;
            }
        });
    }

    public Task DecideAsync(Guid id, Guid card, bool approve, int? limit) => WithRoomAsync(id, (room, archive, token) =>
        new CommandRoomRuntime(new CommandRoomAgentAdapter(model, archive), files).DecideAsync(room, card, approve, limit,
            next => Save(archive, next), token));

    public void RecoverInterruptedRooms()
    {
        var archive = new WorkbenchModel.CommandRoomCheckpoint(model);
        foreach (var item in CommandRoomHistory.Read(model.Archive.CommandRooms).Rooms.Where(room => room.Status == "running"))
        {
            if (!IsLocal(item) || Room(item.Id) is not { } record) continue;
            try { archive.Save(CommandRoomRuntime.Recover(record, DateTimeOffset.Now), true); }
            catch (Exception error) { Program.Log($"Command room recovery: {error.Message}"); }
        }
    }

    public async Task<CommandRoomDeliveryPreview> PreviewAsync(Guid id)
    {
        CommandRoomDeliveryPreview? preview = null;
        await WithRoomAsync(id, async (room, _, token) => preview = await delivery.PreviewAsync(room, token));
        return preview ?? throw new IOException("無法準備交付預覽。");
    }

    public Task DeliverAsync(Guid id, CommandRoomDeliveryPreview review, bool push, bool openPR, string title, string body, bool retire) =>
        WithRoomAsync(id, async (room, archive, token) =>
        {
            var result = await delivery.DeliverAsync(room, review, push, openPR, title, body, token);
            var completed = CloseApprovals(room, remoteApproved: true) with
            {
                Delivery = result, Status = "finished", UpdatedAt = DateTimeOffset.Now,
            };
            Save(archive, completed);
            CloseSession(id);
            if (retire && !token.IsCancellationRequested && result.Problems.Count == 0)
            {
                var finalReview = await delivery.PreviewAsync(completed, token);
                if (finalReview.Uncommitted.Length > 0)
                    result = result with { Problems = [.. result.Problems, "工作區已有新變更，已保留檔案。"] };
                else
                    result = CommandRoomRetention.Retain(checkout.Locate(completed), result);
                Save(archive, completed with { Delivery = result, UpdatedAt = DateTimeOffset.Now });
            }
        });

    public Task UpgradeAsync(Guid id) => WithRoomAsync(id, (room, archive, token) =>
    {
        token.ThrowIfCancellationRequested();
        archive.Upgrade(CloseApprovals(room, remoteApproved: false), checkout.Locate(room).Folder);
        CloseSession(id);
        return Task.CompletedTask;
    });

    static CommandRoomSetupRecord CloseApprovals(CommandRoomSetupRecord room, bool remoteApproved) => room with
    {
        Approvals = room.Approvals.Select(raw =>
        {
            var card = CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>(raw);
            return card.Decision is not null ? raw : CommandRoomProtocol.ToRecord(card with
            {
                Decision = remoteApproved && card.Reason == "remote" ? "approved" : "expired",
                DecidedAt = DateTimeOffset.Now,
            });
        }).ToArray(),
    };

    public void Cancel() => cancellation?.Cancel();

    public async Task StopForExitAsync()
    {
        Cancel();
        try { if (operation is { } active) await active; }
        catch (Exception error) { Program.Log($"Command room work on exit: {error.Message}"); }
        finally { ClearSessions(); }
    }

    public void ObserveArchive()
    {
        if (ReferenceEquals(sessionArchive, model.Archive) || IsBusy) return;
        ClearSessions();
        sessionArchive = model.Archive;
    }

    void ClearSessions()
    {
        foreach (var session in sessions.Values) session.Runtime.Dispose();
        sessions.Clear();
    }

    void CloseSession(Guid id)
    {
        if (sessions.Remove(id, out var session)) session.Runtime.Dispose();
    }

    CommandRoomSetupRecord Require(Guid id)
    {
        if (!model.StorageAvailable || Room(id) is not { } room
            || !CommandRoomLocalCheckout.OwnedBranch(id, room.Branch) || room.Head is null || room.Delivery?.Retired == true)
            throw new IOException("這間指揮室只提供紀錄檢視。");
        return room;
    }

    async Task WithRoomAsync(Guid id, Func<CommandRoomSetupRecord, WorkbenchModel.CommandRoomCheckpoint, CancellationToken, Task> run)
    {
        if (IsBusy || App.CommandRooms.IsPreparing) throw new IOException("指揮室已有作業進行中。");
        var room = Require(id);
        using var source = new CancellationTokenSource();
        cancellation = source;
        try
        {
            operation = RunWithRecoveredCommitAsync(room, new(model), run, source.Token);
            Changed?.Invoke();
            await operation;
        }
        finally
        {
            operation = null;
            cancellation = null;
            ObserveArchive();
            Changed?.Invoke();
        }
    }

    async Task RunWithRecoveredCommitAsync(CommandRoomSetupRecord room, WorkbenchModel.CommandRoomCheckpoint archive,
        Func<CommandRoomSetupRecord, WorkbenchModel.CommandRoomCheckpoint, CancellationToken, Task> run, CancellationToken token)
    {
        var current = await files.RecoverCommitAsync(room, next => Save(archive, next), token);
        await run(current, archive, token);
    }

    void Save(WorkbenchModel.CommandRoomCheckpoint archive, CommandRoomSetupRecord room)
    {
        archive.Save(room, true);
        Changed?.Invoke();
    }
}
