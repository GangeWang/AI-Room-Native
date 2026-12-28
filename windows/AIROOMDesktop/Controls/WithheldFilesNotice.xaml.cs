using AIROOM.Client;
using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace AIROOM.Desktop.Controls;

/// <summary>What a work copy of a folder will leave out, for wherever a folder is picked, so a
/// missing file is never silent. Files left out for their content can be released by the owner.</summary>
public sealed partial class WithheldFilesNotice : UserControl
{
    sealed record Withheld(string Path, bool IsDirectory, string Reason, string? Digest, bool IsReleasable, bool IsReleased);

    string folder = "";
    bool canEdit;
    int asked;
    List<Withheld> files = [];

    public WithheldFilesNotice() => InitializeComponent();

    /// <summary>Looks through the folder when it is another one than before.</summary>
    public async void Show(Workstation station, string folder, bool canEdit)
    {
        folder = folder.Trim();
        if (folder == this.folder)
        {
            if (canEdit != this.canEdit) { this.canEdit = canEdit; if (files.Count > 0) Draw(station); }
            return;
        }
        (this.folder, this.canEdit) = (folder, canEdit);
        var turn = ++asked;
        ScanningText.Text = T.Of("正在檢查資料夾裡有哪些檔不能給成員…", "Checking which files members won't get…");
        Only(folder.Length > 0 ? Scanning : null);
        if (folder.Length == 0) return;
        // A path that is being typed changes with every letter.
        await Task.Delay(400);
        if (turn != asked) return;
        try
        {
            var found = await station.Host.Call<List<Withheld>>("withheld.survey", new { folder });
            if (turn != asked) return;
            files = found ?? [];
            Draw(station);
        }
        catch (HostException error) when (turn == asked)
        {
            files = [];
            FailureText.Text = T.Of("無法檢查這個資料夾：", "Can't check this folder: ") + Workstation.Words(error);
            Only(Failure);
        }
        catch (HostException) { }
    }

    void Only(FrameworkElement? shown)
    {
        foreach (var part in new FrameworkElement[] { Scanning, Failure, Found }) part.Visibility = part == shown ? Visibility.Visible : Visibility.Collapsed;
        Visibility = shown is null ? Visibility.Collapsed : Visibility.Visible;
    }

    void Draw(Workstation station)
    {
        if (files.Count == 0) { Only(null); return; }
        int kept = files.Count(file => !file.IsReleased), releasable = files.Count(file => file.IsReleasable), released = files.Count - kept;
        Summary.Text = T.Of($"副本會略過 {kept} 項，成員看不到它們", $"Copies leave out {kept} items; members won't see them") + (releasable, released) switch
        {
            (0, _) => "",
            (_, 0) => T.Of($"（其中 {releasable} 個可以放行）", $" ({releasable} can be released)"),
            _ => T.Of($"（其中 {releasable} 個可以放行，已放行 {released} 個）", $" ({releasable} can be released, {released} released)"),
        };
        Explanation.Text = T.Of("放行是依檔案內容記住的：檔案一改就要重新放行，而且只影響之後建立的副本。機密檔名（.env、金鑰…）一律不給。",
            "A release is tied to the file's content: change the file and it must be released again. It applies to copies made from now on. Sensitive names (.env, keys…) are never given.");
        Files.ItemsSource = files.Select(file => new WithheldRow(file.Path + (file.IsDirectory ? "/" : ""), file.IsDirectory, Words(file.Reason), file.IsReleasable, file.IsReleased, canEdit,
            released => _ = Release(station, file, released))).ToList();
        Only(Found);
    }

    async Task Release(Workstation station, Withheld file, bool released)
    {
        var done = await station.Do("withheld.release", new { folder, path = file.Path, reason = file.Reason, digest = file.Digest, released });
        var index = files.IndexOf(file);
        if (index < 0) return;
        if (done) files[index] = file with { IsReleased = released };
        Draw(station);
    }

    static string Words(string reason) => reason switch
    {
        "sensitivePath" => T.Of("機密檔名或資料夾", "Sensitive name or folder"),
        "secretContent" => T.Of("內容像金鑰或密碼", "Looks like a key or password"),
        "tooLargeToScan" => T.Of("太大無法檢查", "Too large to check"),
        "toolFolder" => T.Of("相依套件或工具資料夾", "Dependencies or tool folder"),
        _ => reason,
    };
}

/// <summary>One file or folder that stays behind, ready to draw.</summary>
public sealed record WithheldRow(string Name, bool IsDirectory, string Reason, bool IsReleasable, bool IsReleased, bool CanEdit, Action<bool> Release)
{
    public string Glyph => IsDirectory ? "\uE8B7" : "\uE8A5";
    public Visibility GiveVisibility => IsReleasable ? Visibility.Visible : Visibility.Collapsed;
    public Visibility LockVisibility => IsReleasable ? Visibility.Collapsed : Visibility.Visible;
    public static string GiveLabel => T.Of("照樣給成員", "Give anyway");
    public string GiveName => T.Of($"照樣給成員：{Name}", $"Give anyway: {Name}");
    public static string LockLabel => T.Of("這類檔案一律不給成員", "Never given to members");

    public void Toggle(object sender, RoutedEventArgs args) => Release(((ToggleButton)sender).IsChecked == true);
}
