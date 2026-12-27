using AIROOMCore;

namespace AIROOMApp.ViewModels;

internal static class WorkspaceNotice
{
    public static string Describe(DeskComparison comparison, InterfaceLanguage language) =>
        comparison.Failure is WorkspaceRecoveryException recovery
            ? Failure(recovery, language)
            : comparison.Describe(language);

    public static string WriteFailure(Exception error, InterfaceLanguage language)
    {
        var reason = Failure(error, language);
        if (error is WorkspaceRecoveryException or WorkspaceCleanupPendingException) return reason;
        return language == InterfaceLanguage.English
            ? $"Could not apply the changes. Check for conflicts. {reason}"
            : $"拒絕寫入，請檢查差異及衝突：{reason}";
    }

    public static string Failure(Exception error, InterfaceLanguage language)
    {
        if (error is WorkspaceError workspace) return workspace.Describe(language);
        if (error is WorkspaceCleanupPendingException)
            return language == InterfaceLanguage.English
                ? "Temporary files from the previous write are still in use. Close any apps using them and try again."
                : error.Message;
        if (error is not WorkspaceRecoveryException recovery) return error.Message;
        return language == InterfaceLanguage.English
            ? $"Recovery required. Move this backup folder to a safe location and check the original files before retrying. {recovery.BackupPath}"
            : $"寫回未完全還原。請先將以下備份資料夾移到安全位置，確認原檔後再試。{recovery.BackupPath}";
    }
}
