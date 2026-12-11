using System.ComponentModel;
using AIROOMApp.Controls;
using AIROOMApp.ViewModels;
using AIROOMCore;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Navigation;
using Windows.Storage.Pickers;

namespace AIROOMApp.Views;

public sealed partial class WorkstationPage : Page
{
    MemberID? selectedAgent;
    Conversation? selectedTopic;
    Guid? displayedTopic;
    bool suppressPickers;

    public WorkstationPage()
    {
        InitializeComponent();
        // Only the visible page re-renders: dead pages stop hearing model bumps.
        Loaded += (_, _) => App.Model.PropertyChanged += OnModelPropertyChanged;
        Unloaded += (_, _) => App.Model.PropertyChanged -= OnModelPropertyChanged;
    }

    WorkbenchModel Model => App.Model;

    internal bool CanOpenTopic => selectedAgent.HasValue;

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        var members = Model.VisibleAgents;
        selectedAgent = members.Count == 0
            ? null
            : e.Parameter is string id && members.Contains(new MemberID(id)) ? new MemberID(id) : members[0];
        DeskContent.Visibility = CanOpenTopic ? Visibility.Visible : Visibility.Collapsed;
        EmptyState.Visibility = CanOpenTopic ? Visibility.Collapsed : Visibility.Visible;
        if (selectedAgent is not { } agent) return;
        InputBox.Text = Model.LoadDraft(agent);
        RenderIdentity(agent);
        RenderTopic();
    }

    void OnModelPropertyChanged(object? sender, PropertyChangedEventArgs args)
    {
        if (args.PropertyName is not (null or nameof(WorkbenchModel.MemberIDs) or nameof(WorkbenchModel.TopicsVersion))) return;
        _ = DispatcherQueue.TryEnqueue(() =>
        {
            if (selectedAgent is not { } member) return;
            RenderIdentity(member);
            RenderTopic();
        });
    }

    void RenderIdentity(MemberID agent)
    {
        var card = Model.Card(agent);
        var name = Model.MemberName(agent);
        var (art, crop) = Model.AvatarOrPortrait(card);
        var busy = Model.BusyAgents.Contains(agent);
        HeaderAvatar.Set(agent, name, card?.Color, 40, art, crop, null, null, busy);
        EmptyAvatar.Set(agent, name, card?.Color, 64, art, crop, null, null, busy);
        HeaderName.Text = name;
        var executor = Model.ExecutorOf(agent);
        HeaderProgram.Text = $"成員工位 · {ExecutorName.Of(executor)}";
        ToolTipService.SetToolTip(AttachButton, executor switch
        {
            Executor.Claude => "附上圖片、PDF 或文字檔",
            Executor.Codex => "附上圖片或文字檔",
            _ => "附上文字檔",
        });
        var tint = new LinearGradientBrush
        {
            StartPoint = new Windows.Foundation.Point(0, 0),
            EndPoint = new Windows.Foundation.Point(1, 0),
        };
        tint.GradientStops.Add(new GradientStop { Color = StudioColors.WithAlpha(Model.StudioTint(agent, card), 50), Offset = 0 });
        tint.GradientStops.Add(new GradientStop { Color = Microsoft.UI.Colors.Transparent, Offset = 1 });
        DeskHeader.Background = tint;
        EmptyConversationText.Text = $"找 {name} 聊聊吧";
    }

    void OnOpenMembers(object sender, RoutedEventArgs e) => App.Window?.NavigateTo("members");

    void RenderTopic()
    {
        if (selectedAgent is null)
        {
            TopicPicker.ItemsSource = null;
            ChatPanel.Children.Clear();
            return;
        }
        var topics = Model.Topics(selectedAgent.Value);
        suppressPickers = true;
        TopicPicker.ItemsSource = topics.Select(topic =>
            topic.Title + (topic.Archived ? "（已歸檔）" : "")).ToList();
        selectedTopic = Model.ActiveTopic(selectedAgent.Value);
        TopicPicker.SelectedIndex = selectedTopic is null ? -1 : topics.FindIndex(t => t.Id == selectedTopic.Id);
        suppressPickers = false;
        RenameTopicItem.IsEnabled = selectedTopic is not null;
        ArchiveButton.IsEnabled = selectedTopic is not null && !Model.BusyAgents.Contains(selectedAgent.Value);

        RenderModelEffort();
        RenderChat();
        RenderDraftAttachments();
        RenderDeskBar();
        RenderRunButtons();
        var current = selectedTopic?.Id;
        if (displayedTopic != current) StudioMotion.RevealDetail(TranscriptPane);
        displayedTopic = current;
    }

    void RenderRunButtons()
    {
        if (selectedAgent is null)
        {
            SendButton.IsEnabled = true;
            SendButton.Content = "送出";
            StopButton.IsEnabled = false;
            return;
        }
        var busy = Model.BusyAgents.Contains(selectedAgent.Value);
        // Pressable while busy: pressing queues the draft to auto-send when
        // the reply lands (clearing the input cancels the queue).
        SendButton.IsEnabled = true;
        SendButton.Content = busy ? "排隊送出" : "送出";
        StopButton.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
    }

    void RenderModelEffort()
    {
        if (selectedAgent is null) return;
        suppressPickers = true;
        var choices = Model.ModelChoices(selectedAgent.Value);
        var models = new List<string> { "預設模型" };
        models.AddRange(choices.Select(choice => choice.Title));
        ModelPicker.ItemsSource = models;
        var topic = selectedTopic;
        var currentModel = topic?.Model ?? "";
        var modelAt = currentModel.Length == 0 ? -1 : choices.FindIndex(choice => choice.Id == currentModel);
        ModelPicker.SelectedIndex = modelAt >= 0 ? modelAt + 1 : 0;

        var efforts = new List<string> { "預設" };
        if (ModelPicker.SelectedIndex > 0)
        {
            efforts.AddRange(choices[ModelPicker.SelectedIndex - 1].Efforts);
        }
        EffortPicker.ItemsSource = efforts;
        var currentEffort = topic?.Effort ?? "";
        var effortAt = currentEffort.Length == 0 ? -1 : efforts.FindIndex(effort => effort == currentEffort);
        EffortPicker.SelectedIndex = effortAt > 0 ? effortAt : 0;
        suppressPickers = false;
    }

    void OnTopicPicked(object sender, SelectionChangedEventArgs e)
    {
        if (suppressPickers || selectedAgent is null) return;
        var topics = Model.Topics(selectedAgent.Value);
        var index = TopicPicker.SelectedIndex;
        if (index < 0 || index >= topics.Count) return;
        selectedTopic = topics[index];
        if (selectedTopic.Archived) Model.OpenTopic(selectedTopic.Id);
        InputBox.Text = Model.LoadDraft(selectedAgent.Value);
        RenderTopic();
    }

    void OnNewTopic(object sender, RoutedEventArgs e) => OpenNewTopic();

    internal void OpenNewTopic()
    {
        if (selectedAgent is null) return;
        Model.NewTopic(selectedAgent.Value);
        selectedTopic = Model.ActiveTopic(selectedAgent.Value);
        InputBox.Text = "";
        RenderTopic();
    }

    void OnRenameTopic(object sender, RoutedEventArgs e)
    {
        if (selectedTopic is null) return;
        RenameAsync(selectedTopic);
    }

    async void OnArchiveTopic(object sender, RoutedEventArgs e)
    {
        if (selectedTopic is not { } topic) return;
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = "歸檔這個話題？",
            Content = "歸檔後它會從話題選單消失（紀錄保留），這位成員的下一段對話從新話題開始。",
            PrimaryButtonText = "歸檔",
            CloseButtonText = "取消",
            DefaultButton = ContentDialogButton.Close,
        };
        if (await dialog.ShowAsync() == ContentDialogResult.Primary)
        {
            Model.ArchiveTopic(topic.Id);
            RenderTopic();
        }
    }

    async void RenameAsync(Conversation topic)
    {
        var box = new TextBox { Text = topic.Title };
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = "話題標題",
            Content = box,
            PrimaryButtonText = "確定",
            CloseButtonText = "取消",
            DefaultButton = ContentDialogButton.Primary,
        };
        if (await dialog.ShowAsync() == ContentDialogResult.Primary && box.Text.Trim().Length > 0)
        {
            Model.RenameTopic(topic.Id, box.Text);
        }
    }

    void OnModelPicked(object sender, SelectionChangedEventArgs e)
    {
        if (suppressPickers || selectedAgent is null) return;
        var choices = Model.ModelChoices(selectedAgent.Value);
        var model = ModelPicker.SelectedIndex switch
        {
            <= 0 => "",
            var at when at <= choices.Count => choices[at - 1].Id,
            _ => "",
        };
        Model.SetTopicModel(selectedAgent.Value, model);
        RenderModelEffort();
    }

    void OnEffortPicked(object sender, SelectionChangedEventArgs e)
    {
        if (suppressPickers || selectedAgent is null) return;
        var effort = EffortPicker.SelectedIndex <= 0 ? "" : EffortPicker.SelectedItem as string ?? "";
        Model.SetTopicEffort(selectedAgent.Value, effort);
    }

    void OnToolbarSizeChanged(object sender, SizeChangedEventArgs args)
    {
        var singleRow = args.NewSize.Width >= 730;
        Grid.SetRow(TopicOptions, singleRow ? 0 : 1);
        Grid.SetColumn(TopicOptions, singleRow ? 1 : 0);
        Grid.SetColumnSpan(TopicOptions, singleRow ? 1 : 2);
    }

    void OnComposerSizeChanged(object sender, SizeChangedEventArgs args)
    {
        var singleRow = args.NewSize.Width >= 490;
        Grid.SetRow(SendOptions, singleRow ? 0 : 1);
        Grid.SetColumn(SendOptions, singleRow ? 1 : 0);
        Grid.SetColumnSpan(SendOptions, singleRow ? 1 : 2);
    }

    void RenderChat()
    {
        var messages = selectedTopic?.Messages;
        var queued = selectedAgent is { } agent ? Model.QueuedSendText(agent) : null;
        var atBottom = ChatScroll.ScrollableHeight - ChatScroll.VerticalOffset < 32;
        var topicChanged = displayedTopic != selectedTopic?.Id;
        var arrivals = messageArrival.Update(selectedTopic?.Id, messages?.Select(message => message.Id) ?? []);
        ChatPanel.Children.Clear();
        NoMessages.Visibility = (messages is null || messages.Count == 0) && string.IsNullOrEmpty(queued)
            ? Visibility.Visible : Visibility.Collapsed;
        if (messages is not null)
        {
            foreach (var message in messages)
            {
                var bubble = Bubble(message);
                ChatPanel.Children.Add(bubble);
                if (arrivals.Contains(message.Id)) StudioMotion.RevealMessage(bubble);
            }
        }
        if (queued is { Length: > 0 })
            ChatPanel.Children.Add(Bubble(new ChatMessage(MessageRole.User, queued), queued: true));

        if (topicChanged || atBottom)
        {
            ChatScroll.UpdateLayout();
            ChatScroll.ChangeView(null, ChatScroll.ScrollableHeight, null,
                disableAnimation: topicChanged || arrivals.Count == 0 || !StudioMotion.Enabled);
        }
    }

    readonly StudioMessageArrival messageArrival = new();

    FrameworkElement Bubble(ChatMessage message, bool queued = false)
    {
        var isUser = message.Role == MessageRole.User;
        var card = selectedAgent is { } member ? Model.Card(member) : null;
        var name = isUser ? queued ? "你 · 排隊中" : "你"
            : selectedAgent is { } speaker ? Model.MemberName(speaker) : "助理";

        var caption = new Grid { ColumnSpacing = 8 };
        caption.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        caption.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var author = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        author.Children.Add(new TextBlock { Text = name, FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        if (!isUser && message.ModelUsed is { Length: > 0 } model)
        {
            author.Children.Add(new TextBlock
            {
                Text = model, FontSize = 11, FontFamily = new FontFamily("Consolas"), Opacity = 0.75,
                MaxWidth = 152, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center,
            });
        }
        caption.Children.Add(author);
        if (!queued)
        {
            var time = new TextBlock { Text = message.CreatedAt.ToLocalTime().ToString("t"), FontSize = 12, Opacity = 0.72 };
            Grid.SetColumn(time, 1);
            caption.Children.Add(time);
        }

        var body = isUser
            ? new TextBlock { Text = message.Body, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true }
            : RichText.Block(message.Body);
        body.FontSize = (double)Application.Current.Resources["StudioBodyFontSize"];
        body.LineHeight = 22;
        var stack = new StackPanel { Spacing = 7 };
        stack.Children.Add(caption);
        stack.Children.Add(body);
        foreach (var attachment in message.Attachments)
            stack.Children.Add(new TextBlock { Text = $"附件 · {attachment.FileName}", FontSize = 12, TextWrapping = TextWrapping.Wrap });

        var bubble = new Border
        {
            Style = (Style)Application.Current.Resources["StudioBubbleAgent"],
            MaxWidth = double.PositiveInfinity,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(14, 11, 14, 12),
            Child = stack,
        };
        var row = new Grid { ColumnSpacing = 9 };
        var messageWidth = new GridLength(3.2, GridUnitType.Star);
        var gutter = new GridLength(1, GridUnitType.Star);
        if (isUser)
        {
            var tint = selectedAgent is { } who ? Model.StudioTint(who, card) : StudioColors.Amber;
            bubble.Background = new SolidColorBrush(StudioColors.WithAlpha(tint, 45));
            bubble.BorderBrush = new SolidColorBrush(StudioColors.WithAlpha(tint, 80));
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = gutter });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = messageWidth });
        }
        else
        {
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = messageWidth });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = gutter });
            if (selectedAgent is { } responder)
            {
                var avatar = new StudioAvatar { VerticalAlignment = VerticalAlignment.Top };
                var (art, crop) = Model.AvatarOrPortrait(card);
                avatar.Set(responder, name, card?.Color, 34, art, crop, null, null, false);
                row.Children.Add(avatar);
            }
        }
        Grid.SetColumn(bubble, 1);
        row.Children.Add(bubble);
        return row;
    }

    // MARK: Draft attachments

    void RenderDraftAttachments()
    {
        DraftAttachmentsPanel.Children.Clear();
        AttachmentsScroll.Visibility = Visibility.Collapsed;
        if (selectedAgent is null) return;
        if (!Model.ChatAttachments.TryGetValue(selectedAgent.Value, out var list) || list.Count == 0) return;
        AttachmentsScroll.Visibility = Visibility.Visible;
        foreach (var attachment in list)
        {
            var chip = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
            chip.Children.Add(new TextBlock
            {
                Text = attachment.FileName,
                FontSize = 11,
                VerticalAlignment = VerticalAlignment.Center,
            });
            var remove = new Button
            {
                Content = "✕",
                FontSize = 10,
                Padding = new Thickness(4, 0, 4, 0),
            };
            var id = attachment.Id;
            remove.Click += (_, _) => Model.RemoveDraftAttachment(id, selectedAgent!.Value);
            chip.Children.Add(remove);
            var border = new Border
            {
                Child = chip,
                Background = (Brush)Application.Current.Resources["StudioSecondaryBrush"],
                BorderBrush = (Brush)Application.Current.Resources["StudioBorderBrush"],
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(8, 3, 4, 3),
            };
            DraftAttachmentsPanel.Children.Add(border);
        }
    }

    void OnInputChanged(object sender, TextChangedEventArgs e)
    {
        if (selectedAgent is null) return;
        Model.DraftChanged(selectedAgent.Value, InputBox.Text);
    }

    void OnInputKeyDown(object sender, KeyRoutedEventArgs args)
    {
        if (args.Key == Windows.System.VirtualKey.Enter
            && !Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Shift)
                .HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down))
        {
            args.Handled = true;
            OnSend(sender, args);
        }
    }

    void OnSend(object sender, RoutedEventArgs e)
    {
        if (selectedAgent is null) return;
        Model.Submit(selectedAgent.Value);
        // Submit clears the model's draft; the box must follow, or the stale
        // text invites a second press that finds an empty draft and drops it.
        InputBox.Text = Model.LoadDraft(selectedAgent.Value);
        RenderTopic();
    }

    void OnStop(object sender, RoutedEventArgs e)
    {
        if (selectedAgent is null) return;
        Model.Stop(selectedAgent.Value);
    }

    async void OnAttach(object sender, RoutedEventArgs e)
    {
        if (selectedAgent is not { } agent || App.Window is null) return;
        var executor = Model.ExecutorOf(agent);
        var picker = new FileOpenPicker
        {
            SuggestedStartLocation = Windows.Storage.Pickers.PickerLocationId.DocumentsLibrary,
        };
        foreach (var type in new[] { ".txt", ".md", ".json", ".csv", ".log" }) picker.FileTypeFilter.Add(type);
        if (executor.AcceptsFiles())
            foreach (var type in new[] { ".png", ".jpg", ".jpeg", ".gif", ".webp" }) picker.FileTypeFilter.Add(type);
        if (executor == Executor.Claude) picker.FileTypeFilter.Add(".pdf");
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(App.Window);
        WinRT.Interop.InitializeWithWindow.Initialize(picker,
            (nint)Microsoft.UI.Win32Interop.GetWindowIdFromWindow(hwnd).Value);
        var files = await picker.PickMultipleFilesAsync();
        if (files.Count > 0)
        {
            Model.AddAttachments(files.Select(file => file.Path), agent);
            RenderDraftAttachments();
        }
    }

    // MARK: Desk bar

    void RenderDeskBar()
    {
        DeskFolderButton.IsEnabled = selectedTopic is not null && Model.Desk is not null
            && selectedAgent is { } member && !Model.BusyAgents.Contains(member);
        DeskFolderButton.Content = selectedTopic?.WorkFolder is { Length: > 0 } folder
            ? $"專案資料夾 · {System.IO.Path.GetFileName(folder)}" : "個人資料夾";
        DeskFolderButton.MaxWidth = 172;
        if (selectedTopic is null)
        {
            DeskBar.Visibility = Visibility.Collapsed;
            return;
        }
        var changes = Model.DeskChanges.GetValueOrDefault(selectedTopic.Id) ?? [];
        var undoable = Model.DeskUndoable.Contains(selectedTopic.Id);
        var folderSet = selectedTopic.WorkFolder.Length > 0;
        var recovery = Model.Desk?.RecoveryRecord(selectedTopic.Id);
        var rebuild = Model.Desk?.CanRebuildPersonalSnapshot(selectedTopic.Id, selectedTopic.WorkFolder) == true;
        var idle = selectedAgent is { } agent && !Model.BusyAgents.Contains(agent);
        DeskBar.Visibility = folderSet || changes.Count > 0 || undoable || recovery is not null || rebuild
            ? Visibility.Visible : Visibility.Collapsed;
        ApplyDeskButton.IsEnabled = idle && recovery is null && changes.Count > 0;
        UndoDeskButton.IsEnabled = idle && recovery is null && undoable;
        DiscardDeskButton.IsEnabled = idle && recovery is null && (changes.Count > 0 || undoable);
        DeskChangesText.Text = recovery is not null ? "上次檔案操作中斷，復原紀錄仍保留。" : rebuild
            ? "上一輪未完成，請重建個人資料夾快照再選擇要撤銷的檔案。" : folderSet
            ? changes.Count == 0 ? "工作副本沒有變更" : $"工作副本有 {changes.Count} 個檔案變更"
            : "個人資料夾（直接修改）";
        RenderDeskRecovery(selectedTopic.Id, recovery, rebuild, idle);
        var withheld = folderSet ? WithheldFilesNotice.Create(Model.DeskWithheld(selectedTopic.Id)) : null;
        DeskWithheldNotice.Content = withheld;
        DeskWithheldNotice.Visibility = withheld is null ? Visibility.Collapsed : Visibility.Visible;
    }

    void RenderDeskRecovery(Guid topic, string? recovery, bool rebuild, bool idle)
    {
        DeskRecoveryActions.Content = null;
        DeskRecoveryActions.Visibility = recovery is not null || rebuild ? Visibility.Visible : Visibility.Collapsed;
        if (recovery is null && !rebuild) return;
        var actions = new StudioWrapPanel();
        DeskRecoveryActions.Content = actions;
        var recover = new Button { Content = rebuild ? "重建快照" : "回復到操作前", IsEnabled = idle };
        recover.Click += async (_, _) =>
        {
            if (selectedAgent is not { } agent) return;
            var dialog = new ContentDialog
            {
                XamlRoot = XamlRoot, Title = (string)recover.Content,
                Content = rebuild ? "重建快照只記錄目前的檔案。之後可逐檔選擇要撤銷的變更。"
                    : "會比對中斷前後的版本。遇到後續修改時，會保留檔案與復原紀錄。",
                PrimaryButtonText = "確認", CloseButtonText = "取消", DefaultButton = ContentDialogButton.Close,
            };
            if (await dialog.ShowAsync() == ContentDialogResult.Primary)
                Model.RecoverDeskRound(agent, topic, rebuild);
        };
        actions.Children.Add(recover);
        if (recovery is null) return;
        var reveal = new Button { Content = "在檔案總管顯示" };
        reveal.Click += async (_, _) =>
        {
            try
            {
                var folder = await Windows.Storage.StorageFolder.GetFolderFromPathAsync(Path.GetDirectoryName(recovery)!);
                await Windows.System.Launcher.LaunchFolderAsync(folder);
            }
            catch (Exception error) { Model.StatusMessage = error.Message; }
        };
        actions.Children.Add(reveal);
    }

    void OnDeskFolder(object sender, RoutedEventArgs e)
    {
        if (selectedAgent is not { } member || selectedTopic is not { } topic || App.Window is not { } window) return;
        var flyout = new MenuFlyout();
        var personal = new MenuFlyoutItem { Text = "使用個人資料夾", IsEnabled = topic.WorkFolder.Length > 0 };
        personal.Click += (_, _) =>
        {
            if (Model.ActiveTopic(member)?.Id != topic.Id) return;
            Model.SetTopicFolder(member, null);
            RenderDeskBar();
        };
        var choose = new MenuFlyoutItem { Text = "選擇專案資料夾…" };
        choose.Click += async (_, _) =>
        {
            var picker = new FolderPicker();
            picker.FileTypeFilter.Add("*");
            WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(window));
            var folder = await picker.PickSingleFolderAsync();
            if (folder is null || Model.ActiveTopic(member)?.Id != topic.Id) return;
            Model.SetTopicFolder(member, folder.Path);
            RenderDeskBar();
        };
        flyout.Items.Add(personal);
        flyout.Items.Add(choose);
        flyout.ShowAt(DeskFolderButton);
    }

    void OnApplyDesk(object sender, RoutedEventArgs e)
    {
        if (selectedAgent is null) return;
        Model.ApplyDeskChanges(selectedAgent.Value);
    }

    async void OnUndoDesk(object sender, RoutedEventArgs e)
    {
        if (selectedAgent is not { } agent || selectedTopic is not { } topic || Model.Desk is not { } desk) return;
        if (!desk.RequiresPersonalSelection(topic.Id))
        {
            Model.UndoDeskRound(agent);
            return;
        }
        try
        {
            var files = new StackPanel();
            var choices = desk.PersonalUndoPaths(topic.Id).Select(path =>
                (Path: path, Check: new CheckBox { Content = path })).ToList();
            if (choices.Count == 0)
            {
                Model.StatusMessage = "快照沒有檔案變更可撤銷。";
                return;
            }
            var dialog = new ContentDialog
            {
                XamlRoot = XamlRoot, Title = "選擇要撤銷的檔案",
                Content = new ScrollViewer { Content = files, MaxHeight = 360 },
                PrimaryButtonText = "撤銷選取檔案", CloseButtonText = "取消",
                DefaultButton = ContentDialogButton.Close, IsPrimaryButtonEnabled = false,
            };
            foreach (var choice in choices)
            {
                files.Children.Add(choice.Check);
                choice.Check.Checked += (_, _) => dialog.IsPrimaryButtonEnabled = true;
                choice.Check.Unchecked += (_, _) => dialog.IsPrimaryButtonEnabled = choices.Any(item => item.Check.IsChecked == true);
            }
            if (await dialog.ShowAsync() == ContentDialogResult.Primary && Model.ActiveTopic(agent)?.Id == topic.Id)
                Model.UndoDeskRound(agent, choices.Where(choice => choice.Check.IsChecked == true).Select(choice => choice.Path).ToList());
        }
        catch (Exception error) { Model.StatusMessage = $"無法讀取撤銷快照：{error.Message}"; }
    }

    void OnDiscardDesk(object sender, RoutedEventArgs e)
    {
        if (selectedAgent is null) return;
        Model.DiscardDeskCopy(selectedAgent.Value);
    }
}
