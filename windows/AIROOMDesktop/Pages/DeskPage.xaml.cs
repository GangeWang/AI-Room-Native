using System.Text.Json;
using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace AIROOM.Desktop.Pages;

/// <summary>One member's desk: the open topic, what is being written and what the member did to files.
/// Rules and texts of the core come from the host; the text being typed stays here (<see cref="DeskDraft"/>).</summary>
public sealed partial class DeskPage : HostPage
{
    internal sealed record Member(MemberLook Look, string Executor, bool IsAvailable, string? Notice, bool AcceptsFiles);
    internal sealed record Topic(Guid Id, string Title, string Model, string Effort, string WorkFolder, bool Continues, bool CanProposeMemories, bool IsProposingMemories);
    sealed record Message(bool IsOwn, string Body, DateTimeOffset CreatedAt, IReadOnlyList<AttachmentInfo> Attachments, string? ModelUsed, string? State);
    sealed record ChangeState(IReadOnlyList<ChangedFile> Files, int Count, bool CanUndo);
    sealed record ComparisonState(int? Number, string Copy, bool CanUndo);
    sealed record RecoveryState(int Number, string Action, bool CanFinishManually, string Record);
    sealed record Said(string? Notice);
    sealed record UndoAnswer(string? Notice, Guid? Topic, IReadOnlyList<ChangedFile>? Review);
    sealed record Sides(string Before, string After);
    sealed record Place(string Path);

    readonly DeskDraft draft = new();
    readonly DeskFileIntake intake = new();
    Thumbnails pictures = null!;
    DeskMenus menus = null!;
    Member? member;
    Topic? topic;
    RecoveryState? recovery;
    ComparisonState? comparison;
    IReadOnlyList<AttachmentInfo> attachments = [];
    string? attachmentProblem;
    bool isBusy, canEdit, canSave, isSending, isCompact, isNarrow, hadKeyboard;
    /// <summary>The topic and folder the host was last asked to look into.</summary>
    (Guid, string)? looked;

    public DeskPage() => InitializeComponent();

    protected override string ViewName => "desk";
    object Agent => new { agent = Target.Key };
    Windows.UI.Color Accent => StudioColors.ParseHex(member?.Look.Color) is var color && color != default ? color : StudioColors.Orange;
    bool CanAttach => topic is not null && canSave && !isBusy && !isSending && !intake.IsPending(topic.Id);
    bool CanSend => member is { IsAvailable: true } && !Composer.IsComposing && CanAttach && recovery is null && attachmentProblem is null
        && (!string.IsNullOrWhiteSpace(draft.Text) || attachments.Count > 0);

    /// <summary>The core uses an empty topic again instead of opening another.</summary>
    bool CanLeaveTopic => !isBusy && canEdit && View.Entries("messages").Count > 0;

    protected override void Opened()
    {
        pictures = new Thumbnails(Station.Host);
        menus = new DeskMenus(this, FolderMenu, TopicMenu);
        // A button with an icon beside its words has no name of its own.
        AutomationProperties.SetName(NewTopicButton, T.Of("開新話題", "New Topic"));
        ToolTipService.SetToolTip(NewTopicButton, T.Of("開新話題", "New Topic"));
        RecoverButton.Content = T.Of("回復到操作前", "Recover previous state");
        FinishRecoveryButton.Content = T.Of("我已手動處理", "I finished manual recovery");
        ShowRecordButton.Content = T.Of("在檔案總管顯示", "Show in File Explorer");
        ShowCopy.Content = T.Of("在檔案總管顯示", "Show in File Explorer");
        CompareAgain.Content = T.Of("重新比對", "Compare again");
        UndoCopy.Content = T.Of("撤銷最近一輪", "Undo last round");
        DiscardCopy.Content = T.Of("丟棄工作副本", "Discard copy");
        UndoCopy.Click += (_, _) => Undo();
        DiscardCopy.Click += (_, _) => Discard();
        StopButton.Content = T.Of("停止", "Stop");
        ToolTipService.SetToolTip(SendButton, "Ctrl+Enter");
        AutomationProperties.SetName(BusyRing, T.Of("正在工作", "Working"));
        Composer.IsReadOnly = true;
        View.Changed += OnViewChanged;
        ActualThemeChanged += OnThemeChanged;
        PreviewKeyDown += OnKey;
        Composer.AcceptEdit = AcceptDraft;
        Composer.Typed += OnTyped;
        Composer.ComposingChanged += ShowSend;
        Composer.FilesPasted += content => Attach(() => PastedFiles.Read(content));
        Attachments.Removed += file => _ = Station.Do("desk.detach", new { agent = Target.Key, attachment = file.Id });
        Models.ModelChosen += model => Choose("desk.setModel", new { agent = Target.Key, model });
        Models.EffortChosen += effort => Choose("desk.setEffort", new { agent = Target.Key, effort });
        Models.ReloadRequested += () => _ = Station.Do("desk.reloadModels", Agent);
        Withheld.ReleaseChanged += (path, isReleased) => _ = Station.Do("desk.release", new { agent = Target.Key, path, isReleased });
        Changes.ApplyRequested += Apply;
        Changes.UndoRequested += Undo;
        Changes.DiscardRequested += Discard;
        Changes.FileOpened += ShowSides;
        FileDrop.Attach(Footer, () => CanAttach, () => T.Of("附到這則訊息", "Attach to this message"), isOver => Composer.ShowDrop(isOver, Accent), Attach);
    }

    protected override void Left()
    {
        View.Changed -= OnViewChanged;
        ActualThemeChanged -= OnThemeChanged;
        PreviewKeyDown -= OnKey;
    }

    void OnViewChanged(IReadOnlySet<string> parts)
    {
        if (View.IsCurrent) return;
        // Another host is on its way. It knows what was saved, not what was typed a moment ago, and the
        // page is switched off meanwhile, which takes the keyboard from the editor.
        hadKeyboard |= Composer.HasKeyboard;
        draft.CutOff();
        looked = null;
    }

    void OnThemeChanged(FrameworkElement sender, object args) => PaintHeader();

    protected override void Show(Changes changes)
    {
        if (View.IsGone || !View.IsCurrent) return;
        var isBusyChange = changes.Any("isBusy") && View.Value<bool>("isBusy") != isBusy;
        (isBusy, canEdit, canSave) = (View.Value<bool>("isBusy"), View.Value<bool>("canEdit"), View.Value<bool>("canSave"));
        var isMemberChange = changes.Any("member");
        if (isMemberChange) member = View.Value<Member>("member");
        if (changes.Any("topic")) topic = View.Value<Topic>("topic");
        if (member is null) return;
        if (changes.Any("draft")) ShowDraft(View.Value<DeskDraft.Known>("draft")!);
        if (changes.Any("attachments", "attachmentProblem")) ShowAttachments();
        if (changes.Any("recovery")) ShowRecovery();
        if (changes.Any("withheld", "canEdit")) Withheld.Show(View.Value<WithheldSet>("withheld"), canEdit);
        if (changes.Any("models", "topic")) ShowModels();
        if (changes.Any("messages") || isMemberChange || isBusyChange) ShowMessages(isMemberChange || isBusyChange);
        if (isMemberChange) PaintHeader();
        // A growing reply and typing come many times a second and change nothing up here.
        if (changes.Any("member", "topic", "isBusy", "canEdit", "canSave") || NewTopicButton.IsEnabled != CanLeaveTopic) ShowHeader();
        ShowState();
        Look();
        if (!hadKeyboard) return;
        hadKeyboard = false;
        Composer.TakeKeyboard();
    }

    /// <summary>Changed files and what a copy lacks are read from the disk, so the host waits to be asked.</summary>
    void Look()
    {
        if (topic is null || looked == (topic.Id, topic.WorkFolder)) return;
        looked = (topic.Id, topic.WorkFolder);
        _ = Station.Do("desk.look", Agent);
    }

    // Parts of the page

    void ShowHeader()
    {
        Avatar.Set(Station.Art, member!.Look, 40, isBusy);
        MemberName.Text = member.Look.Name;
        ToolTipService.SetToolTip(MemberName, MemberName.Text);
        MemberProgram.Text = !isCompact ? T.Of("成員工位 · ", "Member Desk · ") + member.Look.Executor
            : member.Look.Name == member.Look.Executor ? T.Of("成員工位", "Member Desk") : member.Look.Executor;
        NewTopicButton.Content = isNarrow ? new FontIcon { Glyph = "\uE710", FontSize = 14 }
            : Label("\uE710", T.Of("開新話題", "New Topic"));
        BusyRing.IsActive = isBusy;
        BusyRing.Visibility = When(isBusy);
        MemberNotice.Text = member.Notice ?? "";
        MemberNotice.Visibility = When(member.Notice is not null);
        var folder = topic?.WorkFolder ?? "";
        FolderButton.Content = Label(folder.Length == 0 ? "\uE77B" : "\uE8B7", folder.Length == 0 ? T.Of("個人資料夾", "Personal folder") : Path.GetFileName(folder.TrimEnd('/')), isNarrow ? 70 : 130);
        FolderButton.IsEnabled = !isBusy && canSave;
        Name(FolderButton, T.Of("工作資料夾", "Work folder"), folder.Length == 0 ? T.Of("成員的私人空間，改動直接保存", "The member's own space; edits are saved directly")
            : T.Of("成員在任務副本裡修改，原資料夾在你套用前不會變動：", "Edits happen in a task copy; the original stays untouched until you apply: ") + folder.Replace('/', '\\'));
        TopicButton.Content = Label("\uE8BD", topic?.Title ?? "", isNarrow ? 74 : 170);
        TopicButton.IsEnabled = !isBusy && topic is not null;
        Name(TopicButton, T.Of("話題", "Topic"), topic?.Title ?? "");
        var app = DeskMenus.AppLabel(member.Executor);
        AppButton.Content = isCompact ? new FontIcon { Glyph = "\uE8A7", FontSize = 14 } : Label("\uE8A7", app);
        AppButton.IsEnabled = member.IsAvailable;
        AutomationProperties.SetName(AppButton, app);
        ToolTipService.SetToolTip(AppButton, (isCompact ? app + "\n" : "") + T.Of("僅開啟官方桌面 App；不傳送 AI Room 對話、Token 或工作紀錄。若設定了工作目錄，將交由 App 自行確認存取。",
            "Opens the official desktop app only. Does not copy AI Room conversations or credentials. An explicitly configured workspace may be offered to the app."));
        NewTopicButton.IsEnabled = CanLeaveTopic;

        static void Name(Control button, string name, string tip)
        {
            AutomationProperties.SetName(button, $"{name}：{((button as ContentControl)?.Content as FrameworkElement)?.Tag}");
            ToolTipService.SetToolTip(button, tip);
        }
    }

    /// <summary>The member's color lights the header from the left.</summary>
    void PaintHeader()
    {
        var strength = (byte)(ActualTheme == ElementTheme.Dark ? 41 : 33);
        Header.Background = new LinearGradientBrush
        {
            StartPoint = new(0, 0), EndPoint = new(1, 0),
            GradientStops = { new() { Color = StudioColors.WithAlpha(Accent, strength), Offset = 0 }, new() { Color = StudioColors.WithAlpha(Accent, 0), Offset = 1 } },
        };
    }

    static StackPanel Label(string glyph, string text, double widest = double.PositiveInfinity) => new()
    {
        Orientation = Orientation.Horizontal, Spacing = 6, Tag = text,
        Children =
        {
            new FontIcon { Glyph = glyph, FontSize = 14 },
            new TextBlock { Text = text, MaxWidth = widest, TextTrimming = TextTrimming.CharacterEllipsis, TextWrapping = TextWrapping.NoWrap },
        },
    };

    void ShowMessages(bool readAll)
    {
        var values = View.Entries("messages");
        Empty.Visibility = When(values.Count == 0);
        Messages.Visibility = When(values.Count > 0);
        if (values.Count == 0)
        {
            EmptyAvatar.Set(Station.Art, member!.Look, 66, isBusy);
            EmptyTitle.Text = T.Of($"找 {member.Look.Name} 聊聊吧", $"Start a conversation with {member.Look.Name}");
            EmptyText.Text = member.AcceptsFiles
                ? T.Of("可以附上圖片、PDF 或文字檔，也能直接把檔案拖進來。對話在本機加密保存。", "Attach images, PDFs or text files, or drag them in. History is encrypted on this device.")
                : T.Of("可以附上文字檔，也能直接把檔案拖進來。對話在本機加密保存。", "Attach text files, or drag them in. History is encrypted on this device.");
        }
        Messages.Show(topic?.Id.ToString() ?? "", values, Read, new MessageSetting(Station.Art, pictures, Accent), readAll);
    }

    MessageEntry Read(JsonElement value)
    {
        var message = HostView.Read<Message>(value);
        return new MessageEntry(message.IsOwn ? T.Of("你", "You") : member!.Look.Name, message.IsOwn ? null : member!.Look, message.Body, message.CreatedAt, message.ModelUsed,
            message.State switch { "replying" => MessageState.Replying, "interrupted" => MessageState.Interrupted, "failed" => MessageState.Failed, _ => MessageState.Done },
            !message.IsOwn && isBusy, message.Attachments);
    }

    void ShowModels() => Models.Show(View.Value<ModelOffer>("models")!, topic?.Model ?? "", topic?.Effort ?? "");

    /// <summary>A choice that was refused goes back to what is true.</summary>
    async void Choose(string call, object with) { if (!await Station.Do(call, with)) ShowModels(); }

    void ShowAttachments()
    {
        attachments = View.Value<IReadOnlyList<AttachmentInfo>>("attachments") ?? [];
        attachmentProblem = View.Value<string>("attachmentProblem");
        Attachments.Visibility = When(attachments.Count > 0);
        Attachments.Show(attachments, pictures);
        AttachmentNotice.Text = attachmentProblem ?? "";
        AttachmentNotice.Visibility = When(attachmentProblem is not null);
    }

    void ShowRecovery()
    {
        recovery = View.Value<RecoveryState>("recovery");
        Recovery.Visibility = When(recovery is not null);
        if (recovery is null) return;
        RecoveryNotice.Text = recovery.Action switch
        {
            "recover" => T.Of("上次的寫回或撤銷沒有完成。", "The previous write-back or undo did not finish."),
            "inspectLegacyWriteBack" => T.Of("舊版寫回紀錄缺少可核對的基準。請在檔案總管查看紀錄並比對基準快照與原檔。",
                "This older write-back record lacks a verifiable baseline. In File Explorer, inspect the record and compare the baseline snapshots with the original files."),
            "inspectLegacyUndo" => T.Of("舊版撤銷紀錄缺少操作前的工作副本。請在檔案總管查看撤銷紀錄和快照。",
                "This older undo record lacks a copy of the pre-undo workspace. In File Explorer, inspect the undo record and snapshots."),
            _ => T.Of("目前無法讀取完整的復原資料。請在檔案總管查看紀錄和快照。", "The complete recovery data is unavailable. In File Explorer, inspect the record and snapshots."),
        };
        RecoverButton.Visibility = When(recovery.Action == "recover");
        FinishRecoveryButton.Visibility = When(recovery.CanFinishManually);
    }

    /// <summary>What can be done right now.</summary>
    void ShowState()
    {
        Composer.IsReadOnly = !canEdit || isSending;
        Composer.Label = T.Of($"給 {member!.Look.Name} 的訊息", $"Message to {member.Look.Name}");
        RecoverButton.IsEnabled = FinishRecoveryButton.IsEnabled = canSave && !isBusy;
        Attachments.IsEnabled = canSave;
        AttachButton.IsEnabled = CanAttach;
        var attach = member.AcceptsFiles ? T.Of("附上圖片、PDF 或文字檔", "Attach images, PDFs or text files") : T.Of("附上文字檔", "Attach text files");
        AutomationProperties.SetName(AttachButton, attach);
        ToolTipService.SetToolTip(AttachButton, attach);
        Models.Visibility = When(member.IsAvailable);
        Models.IsEnabled = canEdit && !isBusy;
        TermsText.Text = (topic is { WorkFolder.Length: > 0 } ? T.Of("任務副本", "Task copy") : T.Of("個人資料夾", "Personal folder"))
            + (topic is { Continues: true } ? T.Of(" · 延續 CLI 對話", " · Continuing CLI session") : "") + T.Of(" · 不自動重送", " · No auto-retry");
        ToolTipService.SetToolTip(Terms, TermsText.Text);
        StopButton.Visibility = When(isBusy);
        ShowSend();
    }

    void ShowSend()
    {
        SendText.Text = Composer.IsComposing ? T.Of("先完成選字", "Finish composing") : T.Of("傳送", "Send");
        AutomationProperties.SetName(SendButton, SendText.Text);
        SendButton.IsEnabled = CanSend;
        ShowChanges();
    }

    /// <summary>One filled button at a time: applying, as long as there is nothing to send.</summary>
    void ShowChanges()
    {
        var problem = View.Value<string>("comparisonProblem");
        Comparison.Visibility = When(problem is not null && recovery is null);
        ComparisonNotice.Text = problem ?? "";
        comparison = problem is not null && recovery is null ? View.Value<ComparisonState>("comparisonActions") : null;
        ComparisonActions.Visibility = When(comparison is not null);
        CompareAgain.IsEnabled = canSave && !isBusy;
        DiscardCopy.IsEnabled = UndoCopy.IsEnabled = CompareAgain.IsEnabled && comparison?.Number is not null;
        UndoCopy.Visibility = When(comparison?.CanUndo == true);
        var files = View.Value<ChangeState>("changes") ?? new([], 0, false);
        var set = new ChangeSet(files.Files, files.Count, topic is { WorkFolder.Length: > 0 }, files.CanUndo);
        Changes.Visibility = When(recovery is null && problem is null && !set.IsEmpty);
        Changes.IsEnabled = canSave && !isBusy && !applying;
        Changes.Show(set, Accent, isMainAction: !CanSend);
    }

    void OnHeaderSizeChanged(object sender, SizeChangedEventArgs args)
    {
        var compact = args.NewSize.Width < 860;
        var narrow = args.NewSize.Width < 740;
        if (compact == isCompact && narrow == isNarrow) return;
        (isCompact, isNarrow) = (compact, narrow);
        var inset = narrow ? 14 : 28;
        Header.Padding = new Thickness(inset, 12, inset, 12);
        Footer.Padding = new Thickness(inset, 14, inset, 14);
        Models.SetCompact(compact);
        // On a small desk the safety note needs its own row. The Send and
        // Stop buttons retain their positions, even while composing text.
        Grid.SetRow(Terms, narrow ? 1 : 0);
        Grid.SetColumn(Terms, narrow ? 0 : 2);
        Grid.SetColumnSpan(Terms, narrow ? 5 : 1);
        Terms.Margin = new Thickness(0, narrow ? 4 : 0, 0, 0);
        if (member is not null) ShowHeader();
    }

    // Writing

    bool AcceptDraft(string text)
    {
        var limit = View.Value<int>("draftLimit");
        if (DeskDraft.Fits(text, limit)) return true;
        Station.Refuse(T.Of($"草稿最多 {limit:N0} 字。請分段輸入，原草稿仍保留。",
            $"Drafts hold up to {limit:N0} characters. Split this text into parts. Your previous draft is unchanged."));
        return false;
    }

    void ShowDraft(DeskDraft.Known known)
    {
        switch (draft.Hear(topic?.Id, known))
        {
            case DeskDraft.Step.Replace: Composer.Replace(draft.Text); break;
            case DeskDraft.Step.SendAgain: OnTyped(draft.Text); break;
        }
    }

    async void OnTyped(string text)
    {
        var edit = draft.Type(text);
        ShowSend();
        if (!await Station.Do("desk.draft", new { agent = Target.Key, text, edit })) draft.Refused();
    }

    void OnKey(object sender, KeyRoutedEventArgs args)
    {
        if (args.Key != VirtualKey.Enter || !IsDown(VirtualKey.Control) || IsDown(VirtualKey.Shift) || IsDown(VirtualKey.Menu)) return;
        args.Handled = true;
        if (!args.KeyStatus.WasKeyDown) Send();

        static bool IsDown(VirtualKey key) => Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
    }

    void OnSend(object sender, RoutedEventArgs args) => Send();

    async void Send()
    {
        if (!CanSend) return;
        // Nothing may be typed between the message and the empty editor after it.
        isSending = true;
        ShowState();
        if (await Station.Do("desk.submit", Agent))
        {
            draft.Sent();
            Composer.Replace("");
            Messages.GoToEnd();
        }
        isSending = false;
        ShowState();
    }

    async void OnAttach(object sender, RoutedEventArgs args) =>
        await Attach(async () => new AttachmentBatch(await SystemFiles.PickFilesOrThrow(XamlRoot)));

    async Task Attach(Func<Task<AttachmentBatch>> read)
    {
        if (!CanAttach || topic is null)
        {
            Station.Refuse(T.Of("目前無法加入附件，請稍後再試。", "Attachments can't be added right now. Try again in a moment."));
            return;
        }
        var agent = Target.Key;
        var original = topic.Id;
        var view = View;
        bool Here() => member is not null && View == view && IsShowing(ViewName, agent);
        bool SameDesk() => Here() && topic?.Id == original && canSave && !isBusy && !isSending;
        void Refresh() { if (Here()) ShowState(); }
        var problem = await intake.Receive(original, read, SameDesk, files =>
            Station.Ask<DeskFileIntake.Answer>("desk.attach", new { agent, topic = original, files = files.Select(SystemFiles.ToHost) }), Refresh);
        if (problem is not null) Station.Refuse(problem);
    }

    async void OnStop(object sender, RoutedEventArgs args) => await Tell("desk.stop");

    /// <summary>Asks for something and shows what the core has to say about it.</summary>
    internal async Task<bool> Tell(string call, object? with = null)
    {
        if (await Station.Ask<Said>(call, with ?? Agent) is not { } said) return false;
        if (said.Notice is { Length: > 0 } words) Station.Tell(words);
        return true;
    }

    // Topics, folder and app. The menus ask for these.

    internal string MemberId => Target.Key;
    internal Topic? OpenTopic => topic;
    internal IReadOnlyList<DeskMenus.TopicRow> Topics => View.Entries<DeskMenus.TopicRow>("topics");
    internal bool CanEdit => canEdit;
    internal Task Ask(string call, object with) => Station.Do(call, with);

    async void OnNewTopic(object sender, RoutedEventArgs args) => await Station.Do("desk.newTopic", Agent);

    async void OnOpenApp(object sender, RoutedEventArgs args)
    {
        if (await Station.Ask<DesktopApps.App>("desk.app", Agent) is { Name: not null } app && await DesktopApps.Open(app) is { } problem) Station.Refuse(problem);
    }

    internal async Task ShowFolder()
    {
        if (await Station.Ask<Place>("desk.folder", Agent) is { Path: { } path }) await Reveal(path);
    }

    async void OnShowRecord(object sender, RoutedEventArgs args) { if (recovery is { } state) await Reveal(state.Record); }

    async Task Reveal(string path)
    {
        var view = View;
        var original = topic?.Id;
        if (!await SystemFiles.RevealAsync(path) && IsLoaded && View == view && view.IsCurrent && topic?.Id == original)
            Station.Refuse(SystemFiles.RevealProblem(path));
    }

    // Changed files

    async void ShowSides(ChangedFile file)
    {
        if (await Station.Ask<Sides>("desk.preview", new { agent = Target.Key, path = file.Path }) is { Before: not null } sides)
            await ChangeDialogs.ShowSides(XamlRoot, file.Path, sides.Before, sides.After);
    }

    async void OnShowCopy(object sender, RoutedEventArgs args)
    {
        if (comparison is { } current) await Reveal(current.Copy);
    }

    async void OnCompareAgain(object sender, RoutedEventArgs args) => await Station.Do("desk.look", Agent);

    bool StillShown(Guid id, ComparisonState? issue) =>
        IsLoaded && View.IsCurrent && !View.IsGone && !isBusy && canSave && topic?.Id == id &&
        comparison == issue && issue is not { Number: null };

    bool discarding;
    async void Discard()
    {
        if (discarding || topic is not { } shown) return;
        var issue = comparison;
        var agent = Target.Key;
        bool Current() => Target.Key == agent && StillShown(shown.Id, issue) && recovery is null;
        discarding = true;
        try
        {
            if (!await Dialogs.Confirm(XamlRoot, T.Of("丟棄工作副本？", "Discard the task copy?"),
                T.Of("將工作副本移到資源回收筒？原資料夾不受影響。", "Move this task copy to the Recycle Bin? The original folder is untouched."),
                T.Of("丟棄工作副本", "Discard task copy"))) return;
            var answer = await DiscardReview.Run(Current,
                (confirmation, erase) => Station.Ask<DiscardReview.Reply>("desk.discardReviewed",
                    new { agent, topic = shown.Id, comparison = issue?.Number, confirmation, erase }),
                question => Dialogs.Confirm(XamlRoot, T.Of("無法回收工作副本", "Cannot recycle this task copy"),
                    question.Warning, T.Of("永久刪除副本", "Permanently delete copy")));
            if (answer?.Notice is { Length: > 0 } words) Station.Tell(words);
        }
        finally { discarding = false; }
    }

    bool applying;
    async void Apply()
    {
        if (applying || topic is not { } shown) return;
        var agent = Target.Key;
        bool Current() => Target.Key == agent && StillShown(shown.Id, null) && recovery is null;
        applying = true;
        Changes.IsEnabled = false;
        try
        {
            var answer = await WriteSelection.Run(Current,
                confirmation => Station.Ask<WriteSelection.Reply>("desk.applyReviewed", new { agent, topic = shown.Id, confirmation }),
                question => ChangeDialogs.KeepOriginals(XamlRoot, question));
            if (answer?.Notice is { Length: > 0 } words) Station.Tell(words);
        }
        finally { applying = false; Changes.IsEnabled = canSave && !isBusy; }
    }

    async void Undo()
    {
        if (topic is not { } shown) return;
        var issue = comparison;
        if (!await Dialogs.Confirm(XamlRoot, T.Of("撤銷最近一輪？", "Undo the last round?"),
                T.Of("恢復到這一輪開始前的樣子；已寫回的原檔案也一起恢復。成員在這一輪的改動不會留下。",
                    "Restore the state before this round, including files already applied. What the member changed in it is not kept."), T.Of("撤銷最近一輪", "Undo last round"))) return;
        if (!StillShown(shown.Id, issue)) return;
        var decision = new { agent = Target.Key, topic = shown.Id, comparison = issue?.Number };
        if (await Station.Ask<UndoAnswer>("desk.undo", decision) is not { } answer) return;
        if (answer.Notice is { Length: > 0 } words) Station.Tell(words);
        // The round was cut off, so what changed may not all be the member's. Nothing is undone yet.
        if (answer.Review is { Count: > 0 } files && await ChangeDialogs.ChooseFiles(XamlRoot, files) is { Count: > 0 } paths)
            await Tell("desk.undoFiles", new { agent = Target.Key, topic = answer.Topic, paths });
    }

    async void OnRecover(object sender, RoutedEventArgs args) => await Tell("desk.recover");

    async void OnFinishRecovery(object sender, RoutedEventArgs args)
    {
        if (recovery is not { } seen) return;
        if (await Dialogs.Confirm(XamlRoot, T.Of("已確認手動處理完畢？", "Confirm manual recovery?"),
                T.Of("請先確認工作目錄裡的檔案已處理完成。復原紀錄和可辨識的快照會移到資源回收筒。不完整的工作副本也會保存在資源回收筒，下一輪會重新建立副本。",
                    "Check the files in your workspace first. The recovery record and identifiable snapshots will move to the Recycle Bin. Any incomplete task copy will also be kept in the Recycle Bin and recreated next round."),
                T.Of("移到資源回收筒並繼續", "Move to the Recycle Bin and continue")))
            await Tell("desk.finishRecovery", new { agent = Target.Key, recovery = seen.Number });
    }
}
