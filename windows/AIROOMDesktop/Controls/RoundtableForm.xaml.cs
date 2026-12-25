using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace AIROOM.Desktop.Controls;

/// <summary>A new topic: kind, material, files, folder, members and lead. Ctrl+Enter starts, Escape cancels.</summary>
public sealed partial class RoundtableForm : UserControl
{
    sealed record Checked(IReadOnlyList<string> Accepted, string? Problem);
    sealed record Suggested(string? Folder);

    Workstation station = null!;
    RoundtableFormData data = new(false, 0, []);
    IReadOnlyList<MemberLook> members = [];
    static RoundtableDraft Draft => RoundtableDraft.Current;
    bool isFilling, isStarting, isFilled;
    int asked;
    string? suggested;

    public RoundtableForm()
    {
        InitializeComponent();
        var escape = new KeyboardAccelerator { Key = Windows.System.VirtualKey.Escape };
        escape.Invoked += (_, args) => { args.Handled = true; OnCancel(this, new()); };
        KeyboardAccelerators.Add(escape);
        KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        // Before the text box gets it, which would take Enter for a new line.
        PreviewKeyDown += (_, args) =>
        {
            var control = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Control);
            if (args.Key != Windows.System.VirtualKey.Enter || !control.HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down)) return;
            args.Handled = true;
            OnStart(this, new());
        };
    }

    /// <summary>The form is done with: started or cancelled.</summary>
    public event Action? Closed;

    public void Start(Workstation workstation)
    {
        station = workstation;
        Heading.Text = T.Of("開新議題", "New roundtable topic");
        TitleBox.PlaceholderText = T.Of("議題名稱（可留空，自動取材料開頭）", "Title (optional)");
        MaterialBox.PlaceholderText = T.Of("寫下材料或要求……", "Material or requirements…");
        FolderBox.PlaceholderText = T.Of("工作資料夾（可留空）", "Working folder (optional)");
        AttachButton.Content = T.Of("附加檔案", "Attach files");
        ClearButton.Content = T.Of("清除附件", "Clear files");
        ChooseButton.Content = T.Of("選取…", "Choose…");
        MembersLabel.Text = T.Of("參加成員", "Members");
        Lead.Header = T.Of("匯總成員", "Lead");
        PeerReview.Content = T.Of("公開後互評（每人只看別人的版本並提意見）", "Peer review after reveal (each sees only the others)");
        Footnote.Text = T.Of("成員會各自獨立準備，公開前互相看不到。每一步都會呼叫 AI。", "Members prepare independently and can't see each other until reveal. Each step calls the AI.");
        CancelButton.Content = T.Of("取消", "Cancel");
        StartButton.Content = T.Of("開始準備", "Start");
        ToolTipService.SetToolTip(StartButton, "Ctrl+Enter");
        foreach (var (box, name) in new[] { (TitleBox, TitleBox.PlaceholderText), (MaterialBox, MaterialBox.PlaceholderText), (FolderBox, FolderBox.PlaceholderText) })
            AutomationProperties.SetName(box, name);
    }

    public void Focus() => MaterialBox.Focus(FocusState.Programmatic);

    public void Show(RoundtableFormData form, IReadOnlyList<MemberLook> candidates)
    {
        isFilling = true;
        if (Kinds.Items.Count == 0)
            foreach (var kind in form.Kinds) Kinds.Items.Add(new SelectorBarItem { Text = kind.Title, Tag = kind.Id });
        var membersChanged = !candidates.SequenceEqual(members);
        (data, members) = (form, candidates);
        // Only when the form comes up: a change on the host arriving while the owner types must not undo a letter.
        if (!isFilled)
        {
            isFilled = true;
            Kinds.SelectedItem = Kinds.Items.FirstOrDefault(item => (string)item.Tag == Draft.Kind);
            TitleBox.Text = Draft.Title;
            MaterialBox.Text = Draft.Material;
            FolderBox.Text = Draft.Folder.Replace('/', '\\');
            PeerReview.IsChecked = Draft.PeerReview;
        }
        if (membersChanged) DrawMembers();
        isFilling = false;
        Refresh();
        ShowFolder();
    }

    void DrawMembers()
    {
        Members.Children.Clear();
        foreach (var look in members)
        {
            var avatar = new StudioAvatar();
            avatar.Set(station.Art, look, 24, showsStatus: false);
            var box = new CheckBox
            {
                IsChecked = !Draft.Left.Contains(look.Id), MinWidth = 0, Margin = new Thickness(0, 0, 12, 0),
                Content = new StackPanel
                {
                    Orientation = Orientation.Horizontal, Spacing = 8,
                    Children = { avatar, new TextBlock { Text = look.Name, VerticalAlignment = VerticalAlignment.Center } },
                },
            };
            AutomationProperties.SetName(box, look.Name);
            box.Click += (_, _) =>
            {
                if (box.IsChecked == true) Draft.Left.Remove(look.Id);
                else Draft.Left.Add(look.Id);
                Refresh();
            };
            Members.Children.Add(box);
        }
    }

    List<MemberLook> Chosen => [.. members.Where(look => !Draft.Left.Contains(look.Id))];

    void Refresh()
    {
        var chosen = Chosen;
        isFilling = true;
        // Setting the same list again would shut an open drop-down.
        if (Lead.ItemsSource is not List<MemberLook> listed || !listed.SequenceEqual(chosen)) Lead.ItemsSource = chosen;
        else chosen = listed;
        Lead.SelectedItem = chosen.FirstOrDefault(look => look.Id == Draft.Lead) ?? chosen.FirstOrDefault();
        isFilling = false;
        KindDetail.Text = data.Kinds.FirstOrDefault(kind => kind.Id == Draft.Kind)?.Detail ?? "";
        FileNames.Text = string.Join("、", Draft.Files.Select(path => path[(path.LastIndexOf('/') + 1)..]));
        ToolTipService.SetToolTip(FileNames, FileNames.Text.Length > 0 ? FileNames.Text : null);
        ClearButton.Visibility = Draft.Files.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        AttachButton.IsEnabled = data.CanOpen && Draft.Files.Count < data.MaxFiles;
        Problem.Visibility = Problem.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        StartButton.IsEnabled = !isStarting && data.CanOpen && chosen.Count >= 2 && (Draft.Material.Trim().Length > 0 || Draft.Files.Count > 0);
    }

    void ShowFolder()
    {
        var folder = Draft.Folder.Trim();
        FolderNote.Text = folder.Length == 0
            ? T.Of("沒選資料夾：成員只看得到上面的文字和附件，不能用工具。", "No folder: members see only the text and attachments, with no tools.")
            : T.Of("每位成員各拿一份副本（濾掉機密檔、.git 和建置產物），可以讀檔、執行指令、建置、跑測試；改動不會回到原資料夾。",
                "Each member gets its own copy (no secrets, .git or build output) and may read, run commands, build and test; nothing is written back.");
        Suggestion.Visibility = folder.Length == 0 && suggested is not null ? Visibility.Visible : Visibility.Collapsed;
        Suggestion.Content = T.Of("用材料裡提到的資料夾：", "Use the folder in the material: ") + suggested?.Replace('/', '\\');
        Withheld.Show(station, folder, canEdit: true);
    }

    void OnKind(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        if (isFilling || sender.SelectedItem?.Tag is not string kind) return;
        Draft.Kind = kind;
        Refresh();
    }

    void OnTyped(object sender, TextChangedEventArgs args) { if (!isFilling) Draft.Title = TitleBox.Text; }

    async void OnMaterial(object sender, TextChangedEventArgs args)
    {
        if (!isFilling) Draft.Material = MaterialBox.Text.ReplaceLineEndings("\n");
        if (station is null || isFilling) return;
        Refresh();
        var turn = ++asked;
        await Task.Delay(400);
        if (turn != asked) return;
        var found = await station.Ask<Suggested>("roundtable.folderIn", new { material = Draft.Material });
        if (turn != asked) return;
        suggested = found?.Folder;
        ShowFolder();
    }

    void OnFolder(object sender, TextChangedEventArgs args)
    {
        if (isFilling) return;
        Draft.Folder = FolderBox.Text.Replace('\\', '/');
        ShowFolder();
    }

    void OnSuggestion(object sender, RoutedEventArgs args) => FolderBox.Text = suggested?.Replace('/', '\\') ?? "";

    async void OnChooseFolder(object sender, RoutedEventArgs args)
    {
        if (await FilePickers.Folder(this) is { } folder) FolderBox.Text = folder.Replace('/', '\\');
    }

    async void OnAttach(object sender, RoutedEventArgs args)
    {
        var paths = await FilePickers.Files(this);
        if (paths.Count == 0) return;
        var looked = await station.Ask<Checked>("roundtable.checkFiles", new { files = paths, count = Draft.Files.Count });
        if (looked is null) return;
        Draft.Files.AddRange(looked.Accepted);
        Problem.Text = looked.Problem ?? "";
        Refresh();
    }

    void OnClear(object sender, RoutedEventArgs args)
    {
        Draft.Files.Clear();
        Problem.Text = "";
        Refresh();
    }

    void OnLead(object sender, SelectionChangedEventArgs args)
    {
        if (!isFilling && Lead.SelectedItem is MemberLook look) Draft.Lead = look.Id;
    }

    void OnPeerReview(object sender, RoutedEventArgs args) => Draft.PeerReview = PeerReview.IsChecked == true;

    void OnCancel(object sender, RoutedEventArgs args)
    {
        RoundtableDraft.End();
        Problem.Text = "";
        isFilled = false;
        suggested = null;
        Closed?.Invoke();
    }

    async void OnStart(object sender, RoutedEventArgs args)
    {
        if (!StartButton.IsEnabled) return;
        isStarting = true;
        Refresh();
        try
        {
            var chosen = Chosen;
            await station.Host.Call("roundtable.open", new
            {
                title = Draft.Title, kind = Draft.Kind, material = Draft.Material, files = Draft.Files.ToArray(), folder = Draft.Folder,
                members = chosen.Select(look => look.Id).ToArray(), lead = (Lead.SelectedItem as MemberLook)?.Id ?? chosen[0].Id,
                peerReview = Draft.PeerReview,
            });
            OnCancel(this, new());
        }
        // The reason stays beside what has to be changed.
        catch (AIROOM.Client.HostException error)
        {
            Problem.Text = Workstation.Words(error);
        }
        finally
        {
            isStarting = false;
            Refresh();
        }
    }
}
