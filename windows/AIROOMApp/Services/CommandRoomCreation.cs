using AIROOMApp.ViewModels;
using AIROOMCore;

namespace AIROOMApp.Services;

/// <summary>Owns the Windows setup operation and its cancellation across pages.</summary>
internal sealed class CommandRoomCreation(WorkbenchModel model, CommandRoomSetup setup)
{
    CancellationTokenSource? cancellation;
    Task<CommandRoomSetupResult>? active;

    public bool IsPreparing => cancellation is not null;
    public event Action? Changed;

    public Task<CommandRoomRepository> InspectAsync(string folder) => setup.InspectAsync(folder);

    public async Task<CommandRoomSetupResult> CreateAsync(CommandRoomDraft draft, CommandRoomRepository repository)
    {
        if (IsPreparing || App.CommandWork.IsBusy) throw new InvalidOperationException("已有一間指揮室正在作業。");
        if (draft.Members.Except(model.EnabledMemberIDs).Any() || !CommandRoomDraft.CanCommand(model.ExecutorOf(draft.Commander)))
            throw new InvalidOperationException("參與成員已變更，請重新選擇指揮官與成員。");
        using var source = new CancellationTokenSource();
        cancellation = source;
        try
        {
            var checkpoint = new WorkbenchModel.CommandRoomCheckpoint(model);
            active = setup.CreateAsync(draft, repository, checkpoint.Save, source.Token);
            Changed?.Invoke();
            return await active;
        }
        finally
        {
            active = null;
            cancellation = null;
            Changed?.Invoke();
        }
    }

    public void Cancel() => cancellation?.Cancel();

    public async Task StopForExitAsync()
    {
        Cancel();
        if (active is not { } operation) return;
        try { await operation; }
        catch (Exception error) { Program.Log($"Command room checkpoint on exit: {error.Message}"); }
    }
}
