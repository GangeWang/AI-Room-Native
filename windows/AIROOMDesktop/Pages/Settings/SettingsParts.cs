using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;

namespace AIROOM.Desktop.Pages.Settings;

// What the settings view holds, as `SettingsPage` in AIROOMHostKit sends it.
sealed record MemberAddress(MemberLook Look, string Address);
public sealed record ProgramLook(string Name, string Command, string Path, bool IsSupported, string? Status, string? StatusWords,
    string Connection, string Note, bool OpensDesktopApp);
public sealed record BackupLook(string Id, DateTimeOffset CreatedAt, long Bytes, bool IsBeforeRestore, bool IsUnverified)
{
    public string Title => SettingsWords.Moment(CreatedAt);
}
sealed record SavedDataLook(int DeskTopics, int DeskMessages, int LoungeTopics, int LoungeMessages, IReadOnlyList<string> MemberNames,
    int Memories, int Roundtables, int Projects, int Schedules, string OwnerName);
sealed record PreviewLook(string Id, string Name, DateTimeOffset? CreatedAt, SavedDataLook? Holds, string? Problem)
{
    public string Title => CreatedAt is { } moment ? SettingsWords.Moment(moment) : Name;
}
sealed record ImportLook(string Id, string Name, DateTimeOffset ExportedAt, SavedDataLook Holds, int Attachments,
    IReadOnlyList<string> Folders, int FolderCount, int MachineSettings);

/// <summary>Words that more than one part of the page uses.</summary>
static class SettingsWords
{
    /// <summary>In the format this Windows is set to.</summary>
    public static string Moment(DateTimeOffset moment) => moment.ToLocalTime().ToString("g");

    /// <summary>The rows both previews have in common, without the last ones.</summary>
    public static List<(string, string)> Facts(SavedDataLook holds) =>
    [
        (T.Of("成員工位", "Desks"), T.Of($"{holds.DeskTopics} 個話題，{holds.DeskMessages} 則訊息", $"{holds.DeskTopics} topics, {holds.DeskMessages} messages")),
        (T.Of("茶歇室", "Lounge"), T.Of($"{holds.LoungeTopics} 個話題，{holds.LoungeMessages} 則發言", $"{holds.LoungeTopics} topics, {holds.LoungeMessages} messages")),
        (T.Of("人物卡", "Member cards"), string.Join(T.Of("、", ", "), holds.MemberNames) + T.Of($"（{holds.Memories} 條記憶）", $" ({holds.Memories} memories)")),
        (T.Of("圓桌與專案", "Roundtables & projects"), T.Of($"{holds.Roundtables} 個圓桌議題，{holds.Projects} 個專案", $"{holds.Roundtables} roundtables, {holds.Projects} projects")),
    ];
}

/// <summary>How the parts of the page ask the host for something.</summary>
static class SettingsCalls
{
    sealed record Done(string? Words);

    /// <summary>Carries it out and tells the result. False when it did not happen; the reason has then been shown.</summary>
    public static async Task<bool> Tell(this Workstation station, UIElement from, string call, object? with = null)
    {
        var window = MainWindow.Of(from);
        if (await station.Ask<Done>(call, with) is not { } done) return false;
        if (done.Words is { Length: > 0 } words) window?.Tell(words);
        return true;
    }

    /// <summary>Null when it worked, else the reason: for a dialog, which shows it itself.</summary>
    public static async Task<(string? Problem, string? Words)> Try(this Workstation station, string call, object with)
    {
        try { return (null, (await station.Host.Call<Done>(call, with))?.Words); }
        catch (HostException error) { return (Workstation.Words(error), null); }
    }

    /// <summary>For what the owner did not ask for, such as looking again when the page opens.</summary>
    public static async void Quietly(this Workstation station, string call)
    {
        try { await station.Host.Call(call); } catch (HostException) { }
    }
}
