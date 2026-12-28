using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>Who the member is: name, color, program, persona and defaults.</summary>
internal sealed partial class MemberCardPanel : UserControl
{
    MemberEditing editing = null!;
    Action adjustAvatar = null!;
    TypedBox name = null!, userTitle = null!, motto = null!, persona = null!;
    MemberCard card = null!;
    MemberFacts facts = null!;
    /// <summary>The controls are being set to what is saved, so what they report is nobody's choice.</summary>
    bool isShowing;

    public MemberCardPanel() => InitializeComponent();

    public void Attach(MemberEditing editing, Action adjustAvatar)
    {
        (this.editing, this.adjustAvatar) = (editing, adjustAvatar);
        name = new TypedBox(NameBox, editing, "name");
        userTitle = new TypedBox(UserTitleBox, editing, "userTitle");
        motto = new TypedBox(MottoBox, editing, "motto");
        persona = new TypedBox(PersonaBox, editing, "persona");
        ColorPicker.Attach(editing);

        TitleText.Text = T.Of("編輯人物卡", "Edit Member Card");
        AvatarButtonText.Text = T.Of("調整頭像", "Adjust Avatar");
        AutomationProperties.SetName(AvatarButton, AvatarButtonText.Text);
        ToolTipService.SetToolTip(AvatarButton, AvatarButtonText.Text);
        HideText.Text = T.Of("隱藏人物卡", "Hide card");
        EnableText.Text = T.Of("啟用成員", "Enable Member");
        AutomationProperties.SetName(HideSwitch, HideText.Text);
        AutomationProperties.SetName(EnableSwitch, EnableText.Text);
        ToolTipService.SetToolTip(HidePart, T.Of("只是不顯示在首頁和側欄；成員照常參與聊天和工作。",
            "Only leaves the card off the home page and sidebar; the member still takes part."));
        NameLabel.Text = T.Of("顯示名稱", "Display Name");
        UserTitleLabel.Text = T.Of("怎麼稱呼你", "What they call you");
        MottoLabel.Text = T.Of("一句話介紹", "One-line intro");
        MottoBox.PlaceholderText = T.Of("會顯示在團隊卡片上", "Shown on the team cards");
        ProgramLabel.Text = T.Of("使用的程式", "Runs on");
        PersonaLabel.Text = T.Of("人物性格與分工提示", "Persona & Role Instructions");
        TemplatePersonaButton.Content = T.Of("填入範本人設", "Use template persona");
        TalkLabel.Text = T.Of("聊天時的發言傾向", "Speaking preference in chat");
        ModelLabel.Text = T.Of("這位成員預設的模型與思考程度", "This member's default model and effort");
        AutomationProperties.SetName(ModelBox, T.Of("模型", "Model"));
        AutomationProperties.SetName(EffortBox, T.Of("思考程度", "Effort"));
        ModelNote.Text = T.Of("新話題、茶歇室、圓桌和專案會議室都用這個；話題裡另外選的模型優先。",
            "Used by new topics, the lounge, roundtables and the project room; a model picked in a topic wins.");
        ResetButton.Content = T.Of("恢復預設資料", "Restore defaults");
        RemoveButton.Content = T.Of("刪除成員", "Remove member");
    }

    public void Show(MemberCard card, MemberFacts known)
    {
        isShowing = true;
        this.card = card;
        var facts = this.facts = known;
        Avatar.Set(editing.Station.Art, card.Look, 42, card.IsBusy);
        ProgramText.Text = card.Program;
        AvatarButton.IsEnabled = facts.CanEdit && AvatarCrop.HasPicture(card.Look);
        (HideSwitch.IsOn, HideSwitch.IsEnabled) = (card.IsHidden, facts.CanEdit);
        (EnableSwitch.IsOn, EnableSwitch.IsEnabled) = (card.IsEnabled, facts.CanEdit && card.Runs);

        name.Show(card.Id, card.Name);
        userTitle.Show(card.Id, card.UserTitle);
        motto.Show(card.Id, card.Motto);
        persona.Show(card.Id, card.Persona);
        foreach (var box in new[] { NameBox, UserTitleBox, MottoBox, PersonaBox }) box.IsEnabled = facts.CanEdit;
        UserTitleBox.PlaceholderText = T.Of($"留空就叫你「{facts.OwnerName}」", $"Empty: {facts.OwnerName}");
        ColorPicker.Show(card, facts.CanEdit);
        ShowProgram(facts);
        ShowPersona(facts);
        ShowTalk(facts);
        ShowModels(facts);

        ResetButton.IsEnabled = facts.CanEdit;
        RemoveButton.IsEnabled = facts.CanEdit && !card.IsBusy;
        RemoveButton.Visibility = When(!card.IsBuiltIn);
        SaveHint.Text = facts.Storage switch
        {
            "saved" => T.Of("修改會直接儲存，下一次呼叫生效。", "Changes save as you type and apply from the next call."),
            "memoryOnly" => T.Of("目前只在記憶體：修改下一次呼叫就生效，但不會寫進存檔，結束 App 後會遺失。",
                "In memory only: changes apply from the next call but are not saved, and are lost when the app quits."),
            _ => T.Of("存檔目前無法使用，暫時不能修改。", "Storage is unavailable, so changes can't be made for now."),
        };
        isShowing = false;
    }

    void ShowProgram(MemberFacts facts)
    {
        NoticeBox.Visibility = When(!card.Runs);
        NoticeBox.Text = card.Notice ?? "";
        List<PickItem> programs = [.. facts.Programs.Select(program => new PickItem(program, program))];
        if (!card.Runs) programs.Insert(0, new PickItem("", T.Of("不支援", "Unavailable")));
        Fill(ProgramBox, programs, card.Runs ? card.Program : "");
        ProgramBox.IsEnabled = facts.CanEdit && !card.IsBusy;
        ProgramNote.Text = card.Planned is { } planned
            ? T.Of($"這個形象原本是給 {planned} 的；AIROOM 接上 {planned} 之前，先由上面選的程式代跑。換程式後，TA 的對話會從頭開始（會帶上完整的前情），模型與思考程度也改回跟隨新程式的設定。",
                $"This look is meant for {planned}; until AIROOM supports it, the program above runs it. Switching programs starts their conversations afresh (with full context) and resets model and effort to the new program's defaults.")
            : T.Of("同一個程式可以給好幾位成員用，額度也一起算。換程式後，TA 的對話會從頭開始（會帶上完整的前情），模型與思考程度也改回跟隨新程式的設定。",
                "Several members can share a program and its quota. Switching programs starts their conversations afresh (with full context) and resets model and effort to the new program's defaults.");
    }

    void ShowPersona(MemberFacts facts)
    {
        ImportPersonaButton.Visibility = When(card.PersonaFile is not null);
        ImportPersonaButton.IsEnabled = facts.CanEdit;
        ImportPersonaText.Text = T.Of($"從 {card.PersonaFile} 匯入…", $"Import from {card.PersonaFile}…");
        AutomationProperties.SetName(ImportPersonaButton, ImportPersonaText.Text);
        ToolTipService.SetToolTip(ImportPersonaButton, ImportPersonaText.Text);
        TemplatePersonaButton.Visibility = When(card.HasTemplatePersona && card.Persona.Text.Length == 0);
        TemplatePersonaButton.IsEnabled = facts.CanEdit;
    }

    void ShowTalk(MemberFacts facts)
    {
        if (TalkButtons.Items.Count == 0) foreach (var option in facts.Talkativeness) TalkButtons.Items.Add(new PickItem(option.Id, option.Title));
        TalkButtons.SelectedItem = TalkButtons.Items.FirstOrDefault(item => ((PickItem)item).Id == card.Talkativeness);
        TalkButtons.IsEnabled = facts.CanEdit;
    }

    void ShowModels(MemberFacts facts)
    {
        ModelPart.Visibility = When(card.Runs);
        var follow = T.Of("跟隨 CLI 設定", "Follow the CLI");
        var usual = card.Models.FirstOrDefault(model => model.IsDefault);
        List<PickItem> models = [new("", follow + (usual is null ? "" : $"（{usual.Title}）")), .. card.Models.Select(model => new PickItem(model.Id, model.Title))];
        if (models.All(model => model.Id != card.Model)) models.Add(new PickItem(card.Model, card.Model));
        Fill(ModelBox, models, card.Model);
        List<PickItem> efforts = [new("", follow), .. card.Efforts.Select(effort => new PickItem(effort, effort))];
        if (efforts.All(effort => effort.Id != card.Effort)) efforts.Add(new PickItem(card.Effort, card.Effort));
        Fill(EffortBox, efforts, card.Effort);
        ModelBox.IsEnabled = facts.CanEdit;
        EffortBox.IsEnabled = facts.CanEdit && efforts.Count > 1;
        RefreshIcon.Visibility = When(!card.IsLoadingModels);
        (RefreshRing.IsActive, RefreshRing.Visibility) = (card.IsLoadingModels, When(card.IsLoadingModels));
        RefreshButton.IsEnabled = !card.IsLoadingModels;
        var refresh = card.IsLoadingModels ? T.Of("正在讀取模型清單", "Reading the model list")
            : T.Of("重新向官方 CLI 讀取模型清單", "Reload the model list from the official CLI");
        AutomationProperties.SetName(RefreshButton, refresh);
        ToolTipService.SetToolTip(RefreshButton, refresh);
    }

    /// <summary>Leaves an unchanged list alone, so an open one does not close.</summary>
    static void Fill(ComboBox box, List<PickItem> items, string chosen)
    {
        if (box.ItemsSource is not List<PickItem> old || !old.SequenceEqual(items)) box.ItemsSource = items;
        else items = old;
        var item = items.Find(item => item.Id == chosen);
        if (!Equals(box.SelectedItem, item)) box.SelectedItem = item;
    }

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;

    void OnAdjustAvatar(object sender, RoutedEventArgs args) => adjustAvatar();
    // What equals the saved value was set by Show, not by the owner.
    void OnHide(object sender, RoutedEventArgs args) { if (card is not null && HideSwitch.IsOn != card.IsHidden) Choose("members.hide", new { agent = card.Id, on = HideSwitch.IsOn }); }
    void OnEnable(object sender, RoutedEventArgs args) { if (card is not null && EnableSwitch.IsOn != card.IsEnabled) Choose("members.enable", new { agent = card.Id, on = EnableSwitch.IsOn }); }
    void OnModel(object sender, SelectionChangedEventArgs args) => Choose("members.model", ModelBox.SelectedItem, card?.Model);
    void OnEffort(object sender, SelectionChangedEventArgs args) => Choose("members.effort", EffortBox.SelectedItem, card?.Effort);
    void OnTalk(object sender, SelectionChangedEventArgs args) => Choose("members.talkativeness", TalkButtons.SelectedItem, card?.Talkativeness);

    void Choose(string call, object? item, string? saved)
    {
        if (saved is not null && item is PickItem picked && picked.Id != saved) Choose(call, new { agent = card.Id, value = picked.Id });
    }

    async void OnProgram(object sender, SelectionChangedEventArgs args)
    {
        if (isShowing || card is null || ProgramBox.SelectedItem is not PickItem { Id.Length: > 0 } picked || (card.Runs && picked.Id == card.Program)) return;
        var before = card;
        // A closed drop-down list also changes with the arrow keys and the wheel.
        if (await Dialogs.Confirm(XamlRoot, T.Of($"讓 {card.Name.Text} 改用 {picked.Title}？", $"Run {card.Name.Text} on {picked.Title}?"),
            T.Of("TA 的對話會從頭開始（會帶上完整的前情），模型與思考程度也改回跟隨新程式的設定。",
                "Their conversations start afresh (with full context), and model and effort go back to the new program's defaults."),
            T.Of("換程式", "Switch"), isDestructive: false)) Choose("members.program", new { agent = before.Id, value = picked.Id });
        else if (before.Id == card.Id) Show(card, facts);
    }

    async void Choose(string call, object with)
    {
        if (isShowing || card is null) return;
        var before = card;
        // Refused: back to what is saved.
        if (!await editing.Do(call, with) && before == card) Show(card, facts);
    }

    async void OnRefreshModels(object sender, RoutedEventArgs args) => await editing.Station.Do("members.refreshModels", new { agent = card.Id });
    async void OnTemplatePersona(object sender, RoutedEventArgs args) => await editing.Do("members.templatePersona", new { agent = card.Id });

    async void OnImportPersona(object sender, RoutedEventArgs args)
    {
        var id = card.Id;
        await editing.Flush();
        if (await editing.Station.Ask<FoundPersona>("members.findPersona", new { agent = id }) is not { } found) return;
        if (await PersonaImportForm.Show(XamlRoot, found, facts.PersonaLimit)) await editing.Do("members.importPersona", new { agent = id, value = found.Text });
    }

    async void OnReset(object sender, RoutedEventArgs args)
    {
        var (id, who) = (card.Id, card.Name.Text);
        if (!await Dialogs.Confirm(XamlRoot, T.Of($"把 {who} 恢復成預設資料？", $"Restore {who} to defaults?"),
            T.Of("人設、稱呼、介紹、代表色、預設模型、記憶、日常生活和上傳的圖片都會清除；啟用狀態保留。",
                "Persona, address, intro, color, default model, memories, daily life and uploaded pictures are cleared; enabled stays."),
            T.Of("恢復預設資料", "Restore defaults"))) return;
        await editing.Do("members.reset", new { agent = id });
    }

    async void OnRemove(object sender, RoutedEventArgs args)
    {
        var (id, who) = (card.Id, card.Name.Text);
        if (!await Dialogs.Confirm(XamlRoot, T.Of($"刪除 {who}？", $"Remove {who}?"),
            T.Of("人物卡和 TA 的工位話題會一起刪除，無法復原。茶歇室、圓桌和專案裡 TA 說過的話會保留。",
                "The card and their desk topics are deleted for good. What they said in rooms, roundtables and projects stays."),
            T.Of("刪除成員", "Remove member"))) return;
        await editing.Do("members.remove", new { agent = id });
    }
}
