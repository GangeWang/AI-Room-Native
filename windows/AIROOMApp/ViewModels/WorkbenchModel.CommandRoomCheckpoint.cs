using AIROOMCore;

namespace AIROOMApp.ViewModels;

public sealed partial class WorkbenchModel
{
    /// <summary>Commits room changes under the same locks used by backup, restore and autosave.</summary>
    internal sealed class CommandRoomCheckpoint(WorkbenchModel model)
    {
        readonly SavedState archive = model.Archive;

        public void Save(CommandRoomSetupRecord record, bool replace)
        {
            lock (model.stateWriteGate)
            lock (archive)
            {
                if (model.Persistence is not { } store || !model.StorageAvailable || !ReferenceEquals(archive, model.Archive))
                    throw new IOException("目前無法儲存指揮室。");
                var previous = archive.CommandRooms;
                archive.CommandRooms = CommandRoomArchive.Checkpoint(previous, record, replace);
                try { store.Save(archive); }
                catch
                {
                    archive.CommandRooms = previous;
                    throw;
                }
            }
        }
    }
}
