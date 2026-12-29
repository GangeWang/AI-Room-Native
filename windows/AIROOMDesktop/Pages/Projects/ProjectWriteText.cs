namespace AIROOM.Desktop.Pages.Projects;

/// <summary>Describe exactly the operation authorized by the displayed ticket.
/// A replacement can also be rolled back, so the button used matters.</summary>
internal static class ProjectWriteText
{
    public static string Explanation(ProjectWritePrompt prompt)
    {
        if (prompt.Checking) return "";
        if (prompt.CleanupOnly)
            return T.Of("再試一次只會清理紀錄與快照，會保留原始資料夾中後來的修改。",
                "Retrying only retires the record and snapshots. Later edits to the original folder are safe.");
        if (prompt.CanFinishManually && !prompt.OffersManual)
            return T.Of("無法確認這次手動處理的方式。請重新檢查，並確認桌面程式與宿主版本相符。",
                "Unknown manual recovery option. Check again and make sure the desktop and host versions match.");
        if (prompt.OffersManual && prompt.ManualAction == "updateReceipt")
            return T.Of("已核對原檔與本次寫入的內容相符。可以保留這些版本並更新寫入紀錄，或回復到寫入前。",
                "The originals match this write. Keep these versions and update the receipt, or restore the previous files.");
        if (prompt.OffersManual && prompt.ManualAction == "compareFirstWrite")
            return T.Of("本輪第一次寫入的原檔與工作副本相符。請逐一核對下列檔案，再確認已手動處理。",
                "For this first write, the originals match the working copy. Check each file below before confirming manual recovery.");
        if (prompt.CanRecover)
            return T.Of("部分檔案可能已寫入。回復前會逐一比對檔案，若發現你後來的修改，會停止回復並保留紀錄。",
                "Some files may already have changed. Each file is checked first. A later edit stops recovery and keeps the record.");
        if (!prompt.CanFinishManually)
            return T.Of("無法讀取寫入紀錄。請先在檔案總管確認檔案位置與讀取權限，再按「重新檢查」。",
                "The write record could not be read. Check its location and read permissions in File Explorer, then choose Check again.");
        return T.Of("目前無法安全地自動回復。請先核對原始資料夾、檔案權限及下方紀錄。",
            "Automatic recovery is unavailable. Check the original folder, permissions and the record below.");
    }

    public static string ManualButton(ProjectWritePrompt prompt) =>
        prompt.ManualAction == "updateReceipt" ? T.Of("保留已寫入的版本…", "Keep written versions…")
            : T.Of("我已手動處理…", "I handled this manually…");

    public static (string Title, string Note, string Action) Question(ProjectWritePrompt prompt, bool manual)
    {
        if (manual)
        {
            if (!prompt.OffersManual) throw new InvalidOperationException("No manual write decision is available.");
            var archive = T.Of("封存紀錄", "Archive record");
            var title = T.Of("確認已手動處理？", "Confirm manual recovery?");
            return prompt.ManualAction switch
            {
                "updateReceipt" => (T.Of("保留已寫入的版本？", "Keep the written versions?"),
                    T.Of("原檔已符合這次寫入的內容。封存只會更新寫入紀錄，原檔不變。若駁回這一輪再通過修正版，修正版可以取代下列檔案。復原快照會移到 AI Room 回收區。",
                        "The originals match this write. Archiving updates the receipt without changing the files. If you reject this round and accept a revision, it can replace the versions listed below. Recovery snapshots will move to AI Room Trash.")
                    + PathList(prompt.Paths), archive),
                "compareFirstWrite" => (title,
                    T.Of("這是本輪第一次寫入，原檔與工作副本相符。封存不會改動原檔。駁回時會再次比對，之後通過的修正版可以取代相符的檔案。紀錄及復原快照會移到 AI Room 回收區。",
                        "This is the first write for this round. The originals match the working copy. Archiving leaves them untouched. Rejecting this round checks them again. An accepted revision can replace matching files. The record and snapshots will move to AI Room Trash.")
                    + PathList(prompt.Paths), archive),
                "archiveOnly" => (title,
                    T.Of("請先備份並逐一核對原檔與工作副本。尚未確認的版本不會登記為已寫入，之後遇到衝突仍會停止。確認已手動處理後再封存。紀錄和可辨識的復原快照會移到 AI Room 回收區，原檔不變。",
                        "Back up and compare the originals with the working copy first. Unverified versions will not be recorded as written. Conflicts will still block a later write. Archive only after handling the files yourself. The record and identifiable snapshots will move to AI Room Trash. The originals stay untouched."), archive),
                _ => throw new InvalidOperationException("Unknown manual write decision."),
            };
        }
        if (prompt.CleanupOnly) return (T.Of("完成清理？", "Finish cleanup?"),
            T.Of("檔案已回復。只將剩餘紀錄及快照移到 AI Room 回收區，不會再次修改原始檔案。",
                "Files have been restored. Only the remaining record and snapshots move to AI Room Trash. Original files stay untouched."),
            T.Of("完成清理", "Finish cleanup"));
        return (T.Of("回復到寫入前？", "Restore files to before the write?"),
            T.Of("回復本次寫入的檔案並保留工作副本。完成後請重新檢查，再決定是否通過。",
                "Restore the files changed by this write and keep the working copy. Review the round again before accepting it."),
            T.Of("回復", "Restore"));
    }

    static string PathList(IReadOnlyList<string> paths)
    {
        const int limit = 5;
        var list = string.Join("\n", paths.Take(limit).Select(path => path.Replace('/', '\\')));
        return "\n\n" + list + (paths.Count > limit
            ? T.Of("\n其餘路徑請在完整清單查看。", "\nSee the full list for remaining paths.") : "");
    }
}
