using AIROOMCore;

namespace AIROOMApp.ViewModels;

/// <summary>
/// Password export/import for moving AIROOM to another machine. CLI sign-ins
/// and API keys are never part of the file; program paths and the work folder
/// from the file are dropped on import, and schedules and idle chat arrive
/// switched off so nothing fires unattended on the new machine.
/// </summary>
public sealed partial class WorkbenchModel
{
    /// <summary>Importing replaces everything, so it waits for a fully idle app.</summary>
    public bool CanRestore =>
        Persistence is not null && !flowRunning && !roomRunning && !roundtableRunning
        && BusyAgents.Count == 0 && !liveActive && !ObsMayOwnOutput
        && App.CommandRooms?.IsPreparing != true && App.CommandWork?.IsBusy != true;

    public bool ExportPortable(string path, string password)
    {
        if (Persistence is null) return false;
        try
        {
            File.WriteAllBytes(path, Persistence.ExportPortable(password));
            StatusMessage = $"匯出完成: {path}";
            return true;
        }
        catch (Exception error)
        {
            StatusMessage = $"匯出失敗: {error.Message}";
            return false;
        }
    }

    /// <summary>Decrypts an export to look at; nothing changes.</summary>
    public PortableExport OpenPortable(string path, string password)
    {
        if (Persistence is null) throw WorkspaceError.Missing("%APPDATA%\\AIROOMNative");
        return Persistence.OpenPortable(path, password);
    }

    public string? ImportPortable(PortableExport export, string? confirmedUnverifiedBackup = null)
    {
        try
        {
            if (Persistence is null || !CanRestore) return null;
            lock (stateWriteGate)
            {
                Adopt(Persistence.ImportPortable(export, CapturePendingDrafts(), confirmedUnverifiedBackup));
            }
            StatusMessage = "匯入完成，原本的資料已先備份。排程、成員閒聊與每日開場已暫停。";
        }
        catch (UnverifiedSafetyBackup invalid)
        {
            StatusMessage = invalid.Message;
            return invalid.BackupPath;
        }
        catch (Exception error)
        {
            StatusMessage = $"匯入失敗: {error.Message}";
        }
        return null;
    }

    /// <summary>Replaces the live state with the imported one: schedules and idle
    /// chat arrive off (they were paused for the import), the desk starts clean.</summary>
    void Adopt(SavedState incoming)
    {
        ChatDrafts.Clear();
        ChatAttachments.Clear();
        queuedSends.Clear();
        DeskUndoable.Clear();
        DeskChanges.Clear();
        Archive = incoming;
        StorageAvailable = true;
        Desk ??= DeskWorkspaceOrNull();
        pendingDraftTopics.Clear();
        foreach (var topic in incoming.Conversations.Where(topic => !topic.Archived))
            LoadTopicDraft(topic.Agent, topic);
        if (Archive.Rooms?.Any(room => room.IsLounge) != true) (Archive.Rooms ??= []).Add(new TeamRoom());
        selectedRoomID = Archive.Rooms.First(room => room.IsLounge).Id;
        selectedFlowID = null;
        selectedRoundtableID = null;
        ApplyMemberSettings();
        Persist();
        RunOnDispatcher(() =>
        {
            OnPropertyChanged(nameof(TopicsVersion));
            OnPropertyChanged(nameof(CallUsageText));
            OnPropertyChanged(nameof(AttachmentsVersion));
            OnPropertyChanged(nameof(MemberIDs));
            OnPropertyChanged(nameof(StorageAvailable));
            OnPropertyChanged(nameof(SelectedFlowID));
        });
        BumpRooms();
        BumpAutomation();
        BumpFlows();
        BumpRoundtable();
        RefreshCLIStatuses();
    }
}
