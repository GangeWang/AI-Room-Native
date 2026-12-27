using AIROOMCore;

namespace AIROOMApp.ViewModels;

internal static class DeskUndoNotice
{
    public static string Failure(Exception error, InterfaceLanguage language)
    {
        var en = language == InterfaceLanguage.English;
        if (error is DeskFolderMoveException)
        {
            return en
                ? "Could not undo. Close any windows or apps using the working folder and try again. If this persists, check folder permissions."
                : "無法撤銷。請關閉正在使用工作資料夾的視窗或程式後再試。若仍無法撤銷，請檢查資料夾權限。";
        }
        return en ? $"Could not undo. {error.Message}" : $"無法撤銷：{error.Message}";
    }

    public static string Restored(InterfaceLanguage language) => language == InterfaceLanguage.English
        ? "Restored the files to the start of this round."
        : "已恢復到這一輪開始前的樣子。";
}
