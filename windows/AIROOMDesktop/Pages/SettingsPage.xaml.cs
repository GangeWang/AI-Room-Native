using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Pages.Settings;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages;

/// <summary>How members call the owner and the language, above three tabs. The key it is opened with
/// is one of them: `connections`, `storage` or `workbench`.</summary>
public sealed partial class SettingsPage : HostPage
{
    static readonly string[] Languages = ["zh-Hant", "en"];
    /// <summary>A new language opens the page again, and the owner should still be where they were.</summary>
    static string? tabToReturnTo;

    readonly KeyedChildren<AddressChip> addresses;
    SavedText ownerName = null!;
    bool isShowing;

    public SettingsPage()
    {
        InitializeComponent();
        addresses = new KeyedChildren<AddressChip>(Addresses, _ => new AddressChip());
    }

    protected override string ViewName => "settings";

    protected override void Opened()
    {
        Header.Title = T.Of("設定與連接", "Settings & Connections");
        Header.Description = T.Of("官方執行端、本機資料與介面偏好。", "Official CLI connections, local data and display preferences.");
        NameHeader.Title = T.Of("成員怎麼稱呼你", "What members call you");
        NameBox.PlaceholderText = T.Of("例如：老大、小明（留空則稱「使用者」）", "e.g. Alex (blank = \"the user\")");
        AutomationProperties.SetName(NameBox, NameHeader.Title);
        NameNote.Text = T.Of("單獨的稱呼在人物卡設定", "Set a member's own address on their card");
        LanguageHeader.Title = T.Of("介面語言", "Interface Language");
        AutomationProperties.SetName(LanguageBox, LanguageHeader.Title);
        isShowing = true;
        LanguageBox.ItemsSource = new[] { "繁體中文", "English" };
        isShowing = false;
        ownerName = new SavedText(NameBox, value => Station.Ask<string>("settings.setOwnerName", new { value }));
        AutomationProperties.SetName(Tabs, T.Of("設定頁面", "Settings Page"));
        ConnectionsItem.Text = T.Of("連接與版本", "Connections");
        StorageItem.Text = T.Of("資料與備份", "Data & Backup");
        WorkbenchItem.Text = T.Of("工作台", "Workbench");
        Question.Open(Station);
        Connections.Open(Station);
        Storage.Open(Station);
        Workbench.Open(Station);
        var isReturning = tabToReturnTo is not null;
        Tabs.SelectedItem = (tabToReturnTo ?? Target.Key) switch { "storage" => StorageItem, "workbench" => WorkbenchItem, _ => ConnectionsItem };
        tabToReturnTo = null;
        if (isReturning) LanguageBox.Loaded += (_, _) => LanguageBox.Focus(FocusState.Programmatic);
    }

    protected override void Left() => Station.Quietly("settings.leave");

    protected override void Show(Changes changes)
    {
        if (changes.Any("canEdit")) NameBox.IsEnabled = LanguageBox.IsEnabled = View.Value<bool>("canEdit");
        if (changes.Any("ownerName")) ownerName.Show(View.Value<string>("ownerName") ?? "");
        if (changes.Any("language"))
        {
            isShowing = true;
            LanguageBox.SelectedIndex = Array.IndexOf(Languages, View.Value<string>("language"));
            isShowing = false;
        }
        if (changes.Any("addresses"))
        {
            var entries = View.Entries<MemberAddress>("addresses").ToDictionary(entry => entry.Look.Id);
            addresses.Show([.. entries.Keys], (id, chip) => chip.Show(Station.Art, entries[id]));
        }
        Question.Show(View, changes);
        Connections.Show(View, changes);
        Storage.Show(View, changes);
        Workbench.Show(View, changes);
    }

    string Tab => Tabs.SelectedItem == StorageItem ? "storage" : Tabs.SelectedItem == WorkbenchItem ? "workbench" : "connections";

    void OnTabChosen(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        Connections.Visibility = When(Tab == "connections");
        Storage.Visibility = When(Tab == "storage");
        Workbench.Visibility = When(Tab == "workbench");
    }

    async void OnLanguageChosen(object sender, SelectionChangedEventArgs args)
    {
        if (isShowing || LanguageBox.SelectedIndex < 0) return;
        tabToReturnTo = Tab;
        if (await Station.Do("settings.setLanguage", new { value = Languages[LanguageBox.SelectedIndex] })) return;
        tabToReturnTo = null;
        isShowing = true;
        LanguageBox.SelectedIndex = Array.IndexOf(Languages, View.Value<string>("language"));
        isShowing = false;
    }
}
