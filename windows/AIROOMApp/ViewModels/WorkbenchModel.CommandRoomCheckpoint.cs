using AIROOMCore;

namespace AIROOMApp.ViewModels;

public sealed partial class WorkbenchModel
{
    /// <summary>Commits room changes under the same locks used by backup, restore and autosave.</summary>
    internal sealed class CommandRoomCheckpoint(WorkbenchModel model)
    {
        readonly SavedState archive = model.Archive;

        public void Save(CommandRoomSetupRecord record, bool replace) => Save(record, replace, null, null);

        public void RecordCall(MemberID agent, CallEvent outcome)
        {
            lock (archive) archive.Calls.Record(outcome, agent, DateTimeOffset.Now.ToString("yyyy-MM-dd"));
        }

        public CommandRoomQuotaWait? Quota(Executor executor)
        {
            lock (archive) return CommandRoomQuota.Get(archive.CommandQuotaWaits, executor);
        }

        public void SetQuota(Executor executor, CommandRoomQuotaWait? wait)
        {
            lock (model.stateWriteGate)
            lock (archive)
            {
                if (model.Persistence is not { } store || !model.StorageAvailable || !ReferenceEquals(archive, model.Archive))
                    throw new IOException("目前無法儲存指揮室額度。");
                var previous = archive.CommandQuotaWaits;
                archive.CommandQuotaWaits = CommandRoomQuota.Update(previous, executor, wait);
                try { store.Save(archive); }
                catch { archive.CommandQuotaWaits = previous; throw; }
            }
        }

        public Guid Upgrade(CommandRoomSetupRecord record, string folder)
        {
            var (flow, meeting) = CommandRoomUpgrade.Prepare(record, folder, model.EnabledMemberIDs);
            Save(record with { Project = flow.Id, Status = "finished", UpdatedAt = DateTimeOffset.Now }, true, flow, meeting);
            model.RunOnDispatcher(() =>
            {
                model.SelectedFlowID = flow.Id;
                model.BumpRooms();
                model.BumpFlows();
            });
            return flow.Id;
        }

        void Save(CommandRoomSetupRecord record, bool replace, ProjectFlow? flow, TeamRoom? meeting)
        {
            lock (model.stateWriteGate)
            lock (archive)
            {
                if (model.Persistence is not { } store || !model.StorageAvailable || !ReferenceEquals(archive, model.Archive))
                    throw new IOException("目前無法儲存指揮室。");
                var previous = archive.CommandRooms;
                var oldFlows = archive.ProjectFlows;
                var oldRooms = archive.Rooms;
                archive.CommandRooms = CommandRoomArchive.Checkpoint(previous, record, replace);
                try
                {
                    if (flow is not null && meeting is not null)
                    {
                        archive.ProjectFlows = [flow, .. oldFlows ?? []];
                        archive.Rooms = [.. oldRooms ?? [], meeting];
                    }
                    store.Save(archive);
                }
                catch
                {
                    archive.CommandRooms = previous;
                    archive.ProjectFlows = oldFlows;
                    archive.Rooms = oldRooms;
                    throw;
                }
            }
        }
    }
}
