using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>A new command room. It keeps what was typed until it is cancelled or the room is made.</summary>
internal sealed partial class CommandRoomForm : UserControl
{
    sealed record Made(string Room);

    readonly Workstation station;
    RoomOffer offer = new([], [], null, []);
    bool canEdit, isCreating;

    public CommandRoomForm(Workstation station)
    {
        InitializeComponent();
        this.station = station;
        Heading.Text = T.Of("新增指揮室", "New command room");
        Name(FolderLabel, FolderBox, T.Of("專案資料夾", "Project folder"));
        ChooseButton.Content = T.Of("選取…", "Choose…");
        AutomationProperties.SetName(ChooseButton, T.Of("選取專案資料夾", "Choose the project folder"));
        Name(NameLabel, NameBox, T.Of("名稱", "Name"));
        NameBox.PlaceholderText = T.Of("可留空，預設「指揮室」", "Optional");
        Name(CommanderLabel, CommanderBox, T.Of("指揮官", "Commander"));
        CommanderBox.PlaceholderText = T.Of("需要一位 Claude Code 或 Codex 成員", "Needs a Claude Code or Codex member");
        MembersLabel.Text = T.Of("參加成員", "Members");
        AutomationProperties.SetName(Members, MembersLabel.Text);
        BudgetLabel.Text = T.Of("預算", "Budget");
        Budget.Words = limit => limit == 0 ? T.Of("無上限", "No limit") : T.Of("次呼叫（0 = 無上限）", "calls (0 = no limit)");
        Budget.Set(30);
        Name(GoalLabel, GoalBox, T.Of("目標", "Goal"));
        Terms.Text = T.Of("成員在專案裡的 .airoom-wip 區、自己的分支上改檔，從最後一次 commit 開始；你還沒提交的改動不會帶進去。刪檔、大量刪改、敏感檔和預算用完都會停下來等你核准。",
            "Members edit in the project's .airoom-wip area, on the room's own branch, starting from the last commit; your uncommitted changes are not included. Deleting files, large removals, sensitive files and a used-up budget all wait for your approval.");
        CancelButton.Content = T.Of("取消", "Cancel");
        CreateButton.Content = T.Of("建立並開始", "Create and start");
        Members.Changed += ShowState;
        Budget.Changed += ShowState;
        foreach (var box in new[] { FolderBox, NameBox }) CommandKeys.Submits(box, () => { if (CreateButton.IsEnabled) Create(); });
        Loaded += (_, _) => FolderBox.Focus(FocusState.Programmatic);
        CommandKeys.Cancels(this, () => PutAway?.Invoke());

        static void Name(TextBlock label, UIElement field, string text)
        {
            label.Text = text;
            AutomationProperties.SetLabeledBy(field, label);
        }
    }

    public event Action? Cancelled;
    /// <summary>Escape. What was typed is there again when the form is opened next.</summary>
    public event Action? PutAway;
    /// <summary>The room is there but has not started.</summary>
    public event Action<string>? Created;

    public void Show(RoomOffer next, bool canEdit)
    {
        this.canEdit = canEdit;
        // Someone may join or leave while the owner is writing. Who was chosen stays chosen.
        var isFirst = offer.Members.Count == 0;
        var (commander, members) = isFirst ? (next.SuggestedCommander, next.SuggestedMembers) : ((CommanderBox.SelectedItem as ComboBoxItem)?.Tag as string, Members.Chosen);
        offer = next;
        CommanderBox.Items.Clear();
        foreach (var one in next.Commanders) CommanderBox.Items.Add(new ComboBoxItem { Content = one.Title, Tag = one.Id });
        CommanderBox.SelectedItem = CommanderBox.Items.Cast<ComboBoxItem>().FirstOrDefault(item => (string)item.Tag == commander) ?? CommanderBox.Items.FirstOrDefault();
        Members.Show(station.Art, next.Members, members);
        ShowState();
    }

    bool IsReady => canEdit && !isCreating && !string.IsNullOrWhiteSpace(FolderBox.Text) && Members.Chosen.Count > 0 && CommanderBox.SelectedItem is not null
        && Budget.Value is not null && !string.IsNullOrWhiteSpace(GoalBox.Text);

    void ShowState()
    {
        CreateButton.IsEnabled = IsReady;
        var chosen = Members.Chosen;
        string[] without = [.. offer.Members.Where(member => !member.UsesTools && chosen.Contains(member.Look.Id)).Select(member => member.Look.Name)];
        WithoutTools.Visibility = CommandLook.When(without.Length > 0);
        WithoutTools.Text = T.Of($"{string.Join("、", without)} 的執行程式不能掛 AI Room 的工具：指揮官派工給他們時要列出檔案，由 AI Room 代為加鎖與提交。",
            $"{string.Join(", ", without)} cannot load AI Room's tools: the commander lists the files when it hands them work, and AI Room claims and commits them.");
    }

    void OnTyped(object sender, TextChangedEventArgs args) => ShowState();
    void OnCommander(object sender, SelectionChangedEventArgs args) => ShowState();
    void OnCancel(object sender, RoutedEventArgs args) => Cancelled?.Invoke();
    void OnCreate(object sender, RoutedEventArgs args) => Create();

    async void OnChooseFolder(object sender, RoutedEventArgs args)
    {
        if (await FilePickers.Folder(this) is { } folder) FolderBox.Text = folder.Replace('/', '\\');
    }

    async void Create()
    {
        if (!IsReady) return;
        isCreating = true;
        ShowState();
        Problem.Visibility = Visibility.Collapsed;
        try
        {
            var made = await station.Host.Call<Made>("commandRooms.create", new
            {
                title = NameBox.Text, goal = GoalBox.Text.Replace("\r\n", "\n").Replace('\r', '\n'), folder = SystemFiles.ToHost(FolderBox.Text),
                commander = (string)((ComboBoxItem)CommanderBox.SelectedItem).Tag, members = Members.Chosen, budget = Budget.Value,
            });
            Created?.Invoke(made!.Room);
        }
        catch (HostException error)
        {
            Problem.Text = Workstation.Words(error);
            Problem.Visibility = Visibility.Visible;
        }
        isCreating = false;
        ShowState();
    }
}
