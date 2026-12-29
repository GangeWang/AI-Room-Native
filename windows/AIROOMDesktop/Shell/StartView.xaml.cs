using System.Text.Json;
using AIROOM.Client;
using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Shell;

/// <summary>What the window shows until the data is open. It asks about the old app's data, reports
/// what was brought, and explains why the data could not be opened.</summary>
public sealed partial class StartView : UserControl
{
    readonly Workstation station;
    Action? first, second;
    /// <summary>True while the owner has to read or choose something, whatever the host does.</summary>
    bool isHolding;

    public StartView(Workstation station)
    {
        this.station = station;
        InitializeComponent();
        FirstButton.Click += (_, _) => first?.Invoke();
        SecondButton.Click += (_, _) => second?.Invoke();
        station.AskAboutOldData = Ask;
        station.Brought += ShowReport;
        station.Host.Said += (what, with) => { if (what == "oldApp.step") ShowStep(with.GetString()); };
        station.Host.StateChanged += Update;
        station.Shell.Changed += _ => Update();
        Update();
    }

    void Update()
    {
        if (isHolding) return;
        if (station.Host.Failure is { } failure && station.Host.State == HostState.Failed) { ShowFailure(failure); return; }
        // A host that crashed comes back in a moment; the pages stay where they are meanwhile.
        if (station.IsOpen || (Visibility == Visibility.Collapsed && station.Host.State is HostState.Restarting or HostState.Starting))
        {
            Visibility = Visibility.Collapsed;
            return;
        }
        Say(T.Of("正在打開本機加密資料……", "Opening your encrypted data…"), T.Of("打開之前不會寫入任何東西。", "Nothing is written until it is open."), busy: true);
    }

    Task<bool> Ask(OldAppLook look)
    {
        var answer = new TaskCompletionSource<bool>();
        void Choose(bool bring)
        {
            isHolding = false;
            if (bring) ShowStep(null); else Update();
            answer.TrySetResult(bring);
        }
        isHolding = true;
        if (look is { IsUnfinished: true, Found: false })
            Say(T.Of("上次的搬移沒有做完", "The last move was not finished"),
                T.Of("舊版的資料夾已經找不到了，沒辦法接著搬。可以把搬到一半的檔案移到資源回收筒，從空白開始。",
                    "The older app's folder is gone, so the move cannot go on. The half-moved files can go to the Recycle Bin, and you start empty."),
                T.Of("移到回收筒並重新開始", "Recycle Them and Start Empty"), () => Choose(false));
        else if (look.IsUnfinished)
            Say(T.Of("上次的搬移沒有做完", "The last move was not finished"),
                T.Of("會從頭再搬一次。舊資料沒有被改動。", "It starts over. The old data was not changed."), T.Of("繼續搬", "Continue"), () => Choose(true));
        else
            Say(T.Of("找到舊版 AI Room 的資料", "Found data from the older AI Room"),
                T.Of("可以把對話、成員、專案和附件搬過來。舊資料只會讀取，不會改動，舊版也還能用。\n\n請先關掉舊版 AI Room。",
                    "Conversations, members, projects and attachments can be brought over. The old data is only read and never changed, and the older app keeps working.\n\nPlease close the older AI Room first."),
                T.Of("搬過來", "Bring it over"), () => Choose(true), T.Of("從空白開始", "Start empty"), () => Choose(false));
        return answer.Task;
    }

    void ShowStep(string? step)
    {
        if (isHolding) return;
        Say(T.Of("正在搬移舊資料……", "Bringing the old data over…"), step switch
        {
            "attachments" => T.Of("附件", "Attachments"),
            "folders" => T.Of("成員資料夾和專案副本", "Members' folders and project copies"),
            "checking" => T.Of("逐項核對", "Checking everything"),
            _ => T.Of("對話、成員和專案", "Conversations, members and projects"),
        }, busy: true);
    }

    void ShowReport(JsonElement report)
    {
        int Count(string name) => report.GetProperty(name).GetInt32();
        isHolding = true;
        Say(T.Of("搬好了", "All brought over"), report.GetProperty("paused").GetBoolean()
                ? T.Of("排程和自動閒聊先暫停，免得新舊兩個 App 同時觸發。確定不用舊版後，再到「排程與自動對話」打開。",
                    "Schedules and idle chat are paused so that both apps cannot start them. Turn them on under Schedules once you no longer use the older app.")
                : T.Of("舊資料還在原來的地方。", "The old data is still where it was."),
            T.Of("開始使用", "Start"), () => { isHolding = false; Update(); });
        var lines = new List<string>
        {
            T.Of($"{Count("topics")} 個話題，{Count("messages")} 則訊息", $"{Count("topics")} topics, {Count("messages")} messages"),
            T.Of($"{Count("members")} 位成員，{Count("memories")} 則記憶", $"{Count("members")} members, {Count("memories")} memories"),
            T.Of($"{Count("rooms")} 個聊天室，{Count("roundtables")} 場圓桌，{Count("projects")} 個專案，{Count("schedules")} 個排程",
                $"{Count("rooms")} rooms, {Count("roundtables")} roundtables, {Count("projects")} projects, {Count("schedules")} schedules"),
            T.Of($"{Count("attachments")} 個附件", $"{Count("attachments")} attachments"),
        };
        if (Count("unreadableAttachments") is > 0 and var lost)
            lines.Add(T.Of($"{lost} 個附件在舊版裡就打不開，沒有搬", $"{lost} attachments could not be opened in the old app either and were left out"));
        if (Count("missingAttachments") is > 0 and var missing)
            lines.Add(T.Of($"{missing} 個附件只剩紀錄，舊版資料夾裡沒有檔案", $"{missing} attachments are mentioned, but their files are not in the old folder"));
        if (Count("backupsLeftBehind") is > 0 and var backups)
            lines.Add(T.Of($"{backups} 份舊備份留在原處，只有舊版打得開", $"{backups} old backups stay where they are; only the older app opens them"));
        foreach (var name in report.GetProperty("notCarried").EnumerateArray())
            lines.Add(T.Of("沒有搬：", "Not carried over: ") + FieldName(name.GetString()!));
        foreach (var line in lines) List.Children.Add(new TextBlock { Text = line, Style = (Style)Application.Current.Resources["StudioBody"] });
        ListPanel.Visibility = Visibility.Visible;
    }

    static string FieldName(string field) => field switch
    {
        "settings.vtsPath" => T.Of("VTube Studio 的位置，請重新選一次", "the location of VTube Studio; please choose it again"),
        "liveStage.obs.captions" => T.Of("OBS 字幕開關", "the OBS captions switch"),
        _ when field.EndsWith("withheldFiles", StringComparison.Ordinal) => T.Of("圓桌裡「哪些檔案沒交給成員」的紀錄", "the roundtable's notes on withheld files"),
        _ => field,
    };

    void ShowFailure(HostException failure)
    {
        var (title, detail) = failure.Code switch
        {
            "folderHasData" => (T.Of("這個資料夾已有資料", "This folder already contains data"),
                T.Of("請保留現有資料，改選空資料夾再試。", "Keep the existing files and choose an empty folder to try again.")),
            "folderInUse" => (T.Of("另一個 AI Room 正在使用這份資料", "Another AI Room is using this data"),
                T.Of("請先關掉它，再按重試。同時打開會互相蓋掉。", "Close it, then try again. Two at once would overwrite each other.")),
            "keyMissing" => (T.Of("找不到打開資料的金鑰", "The key to your data is missing"),
                T.Of("資料還在，但少了 device-key.dpapi。請從備份放回這個檔案，或用密碼匯出檔重新匯入。沒有動到任何資料。",
                    "Your data is there, but device-key.dpapi is not. Put that file back from a backup, or import a password export. Nothing was changed.")),
            "keyLocked" => (T.Of("Windows 不給這把金鑰", "Windows does not give the key back"),
                T.Of($"資料是用另一個 Windows 帳號或另一台電腦加密的，或帳號密碼被從外部重設過（{failure.Detail}）。沒有動到任何資料。",
                    $"The data was encrypted by another Windows account or computer, or the account's password was reset from outside ({failure.Detail}). Nothing was changed.")),
            "keyConflict" => (T.Of("資料夾裡有兩把不同的金鑰", "The folder holds two different keys"),
                T.Of("分不出哪一把才對，所以先停下來。兩個檔案都沒有動。", "It is not clear which one is right, so nothing was opened. Both files are as they were.")),
            "oldAppRunning" => (T.Of("舊版 AI Room 還開著", "The older AI Room is still open"),
                T.Of("搬到一半時舊版又存了檔。請先關掉舊版，再按重試。", "It saved something during the move. Close it, then try again.")),
            "oldAppUnreadable" => (T.Of("舊資料打不開", "The old data does not open"),
                T.Of($"舊資料沒有被改動（{failure.Detail}）。", $"The old data was not changed ({failure.Detail}).")),
            "oldAppIncomplete" => (T.Of("有一部分舊資料讀不懂", "Part of the old data cannot be read"),
                T.Of($"為了不漏掉東西，先不搬（{failure.Detail}）。舊資料沒有被改動。", $"Nothing was moved, so that nothing is lost ({failure.Detail}). The old data was not changed.")),
            "crashing" => (T.Of("核心一直中斷", "The core keeps stopping"),
                T.Of("連續重開了幾次都沒有成功。資料沒有被刪除。", "Restarting it several times did not help. No data was deleted.")),
            "protocol" => (T.Of("程式檔案的版本不一致", "The program files do not match"),
                T.Of("請重新安裝 AI Room。資料沒有被打開。", "Please install AI Room again. Your data was not opened.")),
            _ => (T.Of("核心沒有啟動", "The core did not start"), failure.Detail.Length > 0 ? failure.Detail : failure.Code),
        };
        if (Installation.SuggestShorterFolder(failure.Code, station.HostExecutable) && File.Exists(station.HostExecutable))
            detail += "\n\n" + T.Of("安裝路徑可能太長。請關閉程式，將整個 AIROOM 程式資料夾移到較短的路徑後重試。請勿移動資料目錄。",
                "The installation path may be too long. Close the app and move the entire AIROOM program folder to a shorter path. Leave the data folder in place.");
        Say(title, detail, T.Of("重試", "Try Again"), station.Host.Retry);
    }

    void Say(string title, string detail, string? action = null, Action? run = null, string? other = null, Action? runOther = null, bool busy = false)
    {
        Visibility = Visibility.Visible;
        TitleText.Text = title;
        DetailText.Text = detail;
        Ring.IsActive = busy;
        Ring.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
        List.Children.Clear();
        ListPanel.Visibility = Visibility.Collapsed;
        (first, second) = (run, runOther);
        FirstButton.Content = action;
        FirstButton.Visibility = action is null ? Visibility.Collapsed : Visibility.Visible;
        SecondButton.Content = other;
        SecondButton.Visibility = other is null ? Visibility.Collapsed : Visibility.Visible;
    }
}
