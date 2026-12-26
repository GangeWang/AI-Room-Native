using System.Text.Json;
using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Pages.Lounge;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace AIROOM.Desktop.Pages;

/// <summary>The lounge: members talk with each other and with the owner. The host decides which topic is in
/// front; a key names the one to bring there first. The text being typed stays here (<see cref="DeskDraft"/>).</summary>
public sealed partial class LoungePage : HostPage
{
    sealed record Picture(Guid Id, string FileName, string MediaType, string? Prompt);
    sealed record Reaction(string Emoji, string? Agent, string Name);
    sealed record Entry(string Kind, string? Agent, string Name, string Body, DateTimeOffset At, string? State, bool IsMinutes,
        IReadOnlyList<Picture> Pictures, IReadOnlyList<Reaction> Reactions);
    sealed record Draft(string Text, int Edit, Guid? After, string? Target, Guid? Answering);

    readonly DeskDraft draft = new();
    LoungeState state = new(null, [], [], new(0, 0, 0), null, false, false, false, false);
    Dictionary<string, MemberLook> looks = [];
    Thumbnails pictures = null!;
    RoomSetting setting = null!;
    DrawForm? drawing;
    PictureViewer? viewer;
    string? target;
    Guid? answering, returnTo;
    bool canDraw, isSending, isShowing, isReturning, hadKeyboard;

    public LoungePage() => InitializeComponent();

    protected override string ViewName => "lounge";

    object Here => new { room = state.Room?.Id };
    /// <summary>A chat takes another message while members talk; a meeting finishes its round first.</summary>
    bool CanSend => state is { Room: not null, CanSave: true, IsLive: false } && (!state.IsRunning || !state.Room.IsMeeting) && !isSending
        && (answering is not null || state.Present.Any()) && !Composer.IsComposing && !string.IsNullOrWhiteSpace(draft.Text);

    protected override void Opened()
    {
        // Large enough for a picture on its own, on a screen at 200 %.
        pictures = new Thumbnails(Station.Host, 640);
        setting = new RoomSetting(Station.Art, pictures, OpenPicture);
        Header.Open(Station);
        Empty.Title = T.Of("歡迎來到茶歇室", "Welcome to the Lounge");
        Empty.Description = T.Of("選擇在場成員，再提出第一個話題。", "Invite teammates and start the first conversation.");
        TargetLabel.Text = T.Of("回覆成員", "Responders");
        AutomationProperties.SetName(TargetBox, TargetLabel.Text);
        StopButton.Content = T.Of("停止", "Stop");
        AutomationProperties.SetName(BusyRing, T.Of("正在工作", "Working"));
        DrawText.Text = T.Of("畫圖", "Draw");
        AutomationProperties.SetName(DrawButton, DrawText.Text);
        ToolTipService.SetToolTip(SendButton, "Ctrl+Enter");
        Composer.Label = T.Of("給茶歇室的訊息", "Message to the lounge");
        Composer.IsReadOnly = true;
        View.Changed += OnViewChanged;
        PreviewKeyDown += OnKey;
        Composer.Typed += OnTyped;
        Composer.ComposingChanged += ShowActions;
        Waiting.Answer += Answer;
        Waiting.Skip += question => _ = Station.Do("lounge.skipQuestion", new { room = state.Room?.Id, question });
        Waiting.Pick += agent => _ = Station.Do("lounge.pickHand", new { room = state.Room?.Id, agent });
        if (Guid.TryParse(Target.Key, out var room)) _ = Station.Do("lounge.open", new { room });
    }

    protected override void Left()
    {
        View.Changed -= OnViewChanged;
        PreviewKeyDown -= OnKey;
    }

    void OnViewChanged(IReadOnlySet<string> parts)
    {
        if (View.IsCurrent) return;
        // Another host is on its way. It knows neither what was typed nor which topic was in front.
        hadKeyboard |= Composer.HasKeyboard;
        draft.CutOff();
        returnTo ??= state.Room?.Id;
    }

    protected override void Show(Changes changes)
    {
        if (View.IsGone || !View.IsCurrent) return;
        var now = new LoungeState(View.Value<LoungeRoom>("room"), View.Entries<LoungeTopic>("topics"), View.Entries<LoungeMember>("members"),
            View.Value<LoungeShared>("shared")!, View.Value<string>("activity"), View.Value<bool>("isRunning"), View.Value<bool>("isLive"),
            View.Value<bool>("canEdit"), View.Value<bool>("canSave"));
        if (returnTo is { } wanted)
        {
            // The new host starts with another topic in front. Until this one is back the page keeps what it shows.
            if (wanted != now.Room?.Id && now.Topics.Any(topic => topic.Id == wanted)) { GoBack(wanted); return; }
            returnTo = null;
            changes = new Changes(null);
        }
        var isAnother = now.Room?.Id != state.Room?.Id;
        state = now;
        canDraw = View.Value<bool>("canDraw");
        drawing?.Allow(canDraw);
        viewer?.Allow(canDraw, state.CanSave);
        var isMemberChange = changes.Any("members");
        if (isMemberChange) looks = state.Members.ToDictionary(member => member.Look.Id, member => member.Look);
        if (changes.Any("room", "topics", "members", "shared", "activity", "isRunning", "isLive", "canEdit", "canSave")) Header.Show(state);
        if ((isAnother || changes.Any("draft")) && View.Value<Draft>("draft") is { } known) ShowDraft(known);
        if (changes.Any("members", "draft", "room")) ShowTargets();
        if (changes.Any("questions", "hands", "members", "draft", "room", "isRunning", "canEdit", "canSave")) ShowWaiting();
        if (changes.Any("entries") || isMemberChange || isAnother) ShowEntries(isMemberChange);
        ShowActions();
        if (!hadKeyboard) return;
        hadKeyboard = false;
        Composer.TakeKeyboard();
    }

    async void GoBack(Guid room)
    {
        if (isReturning) return;
        isReturning = true;
        var isBack = await Station.Do("lounge.open", new { room });
        isReturning = false;
        if (isBack || !View.IsCurrent) return;
        returnTo = null;
        Show(new Changes(null));
    }

    // Parts of the page

    void ShowEntries(bool readAll)
    {
        var values = View.Entries("entries");
        Empty.Visibility = When(values.Count == 0);
        Messages.Visibility = When(values.Count > 0);
        Messages.Show(state.Room?.Id.ToString() ?? "", values, Read, setting, readAll);
    }

    MessageEntry Read(JsonElement value)
    {
        var entry = HostView.Read<Entry>(value);
        var kind = entry.Kind switch { "owner" => RoomMessageKind.Owner, "note" => RoomMessageKind.Note, "reaction" => RoomMessageKind.Reaction, _ => RoomMessageKind.Member };
        var isWorking = entry.Agent is { } agent && state.Member(agent) is { IsBusy: true };
        return new RoomMessage(kind, entry.Name, Look(entry.Agent, entry.Name), entry.Body, entry.At,
            entry.State switch { "replying" => MessageState.Replying, "interrupted" => MessageState.Interrupted, "failed" => MessageState.Failed, _ => MessageState.Done },
            isWorking, entry.IsMinutes, [.. entry.Pictures.Select(picture => new RoomPicture(picture.Id, picture.FileName, picture.MediaType, picture.Prompt))],
            [.. entry.Reactions.Select(reaction => new RoomReaction(reaction.Emoji, reaction.Name, Look(reaction.Agent, reaction.Name)))]);
    }

    /// <summary>A member who was removed since keeps the name they spoke under.</summary>
    MemberLook? Look(string? agent, string name) => agent is null ? null : looks.GetValueOrDefault(agent) ?? new MemberLook(agent, name, "", "", null, null, null, null, null);

    void ShowWaiting()
    {
        var (questions, hands) = (View.Entries<LoungeQuestion>("questions"), View.Entries<LoungeHand>("hands"));
        Waiting.Visibility = When(questions.Count + hands.Count > 0);
        Waiting.Show(Station.Art, state, questions, hands, answering);
    }

    void ShowTargets()
    {
        isShowing = true;
        List<(string? Id, string Name)> choices = [(null, T.Of("所有在場成員", "All present agents")), .. state.Present.Select(member => ((string?)member.Look.Id, member.Look.Name))];
        if (!TargetBox.Items.Cast<ComboBoxItem>().Select(item => ((string?)item.Tag, (string)item.Content)).SequenceEqual(choices))
        {
            TargetBox.Items.Clear();
            foreach (var (id, name) in choices) TargetBox.Items.Add(new ComboBoxItem { Tag = id, Content = name });
        }
        TargetBox.SelectedIndex = Math.Max(0, choices.FindIndex(choice => choice.Id == target));
        isShowing = false;
    }

    /// <summary>What can be done right now.</summary>
    void ShowActions()
    {
        Composer.IsReadOnly = !state.CanEdit || isSending || state.Room is null;
        TargetBox.IsEnabled = state.CanSave && !state.IsRunning && !state.IsLive && state.Present.Any();
        HintText.Text = state.IsLive ? T.Of("直播進行中，茶歇室暫停發言；插話請到「直播間」。", "A live show is on; the lounge waits. Cut in from the Live Room.")
            : !state.Present.Any() && answering is null ? T.Of("先選擇至少一位在場成員，再送出訊息。", "Select at least one participant before sending.")
            : T.Of("用 @名字 指定誰先接話。共用紀錄會傳給所選 AI 供應商。", "Use @name to choose who answers first. Shared history goes to the selected AI vendors.");
        ToolTipService.SetToolTip(HintText, HintText.Text);
        BusyRing.IsActive = state.IsRunning;
        BusyRing.Visibility = StopButton.Visibility = When(state.IsRunning);
        DrawButton.IsEnabled = canDraw && !Composer.IsComposing;
        ToolTipService.SetToolTip(DrawButton, canDraw ? T.Of("請 Codex 生成或修改一張圖片", "Ask Codex to create or edit a picture")
            : T.Of("需要 Codex 在場，且目前沒有成員正在發言", "Needs Codex in the room and nobody speaking"));
        SendText.Text = Composer.IsComposing ? T.Of("先完成選字", "Finish composing") : answering is not null ? T.Of("回答", "Answer") : T.Of("送出", "Send");
        AutomationProperties.SetName(SendButton, SendText.Text);
        SendButton.IsEnabled = CanSend;
    }

    // Writing

    void ShowDraft(Draft known)
    {
        (target, answering) = (known.Target, known.Answering);
        switch (draft.Hear(state.Room?.Id, new DeskDraft.Known(known.Text, known.Edit, known.After)))
        {
            case DeskDraft.Step.Replace: Composer.Replace(draft.Text); break;
            case DeskDraft.Step.SendAgain: OnTyped(draft.Text); break;
        }
    }

    async void OnTyped(string text)
    {
        var edit = draft.Type(text);
        ShowActions();
        if (!await Station.Do("lounge.draft", new { room = state.Room?.Id, text, edit })) draft.Refused();
    }

    async void OnTargetChosen(object sender, SelectionChangedEventArgs args)
    {
        if (isShowing || TargetBox.SelectedItem is not ComboBoxItem { Tag: var chosen }) return;
        if (!await Station.Do("lounge.setTarget", new { room = state.Room?.Id, agent = (string?)chosen })) ShowTargets();
    }

    async void Answer(Guid question)
    {
        if (await Station.Do("lounge.answerQuestion", new { room = state.Room?.Id, question })) Composer.TakeKeyboard();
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
        ShowActions();
        var room = state.Room?.Id;
        if (await Station.Do("lounge.send", new { room }) && state.Room?.Id == room)
        {
            draft.Sent();
            Composer.Replace("");
            Messages.GoToEnd();
        }
        isSending = false;
        ShowActions();
    }

    async void OnStop(object sender, RoutedEventArgs args) => await Station.Do("lounge.stop");

    // Pictures

    async void OnDraw(object sender, RoutedEventArgs args) => await Draw(draft.Text, null);

    async Task Draw(string text, RoomPicture? original)
    {
        if (state.Room is not { } room || drawing is not null) return;
        drawing = new DrawForm(Station, pictures, room.Id, View.Value<int>("referenceLimit"), canDraw, text, original);
        try { await drawing.Ask(XamlRoot); } finally { drawing = null; }
    }

    async void OpenPicture(RoomPicture picture)
    {
        if (viewer is not null) return;
        viewer = new PictureViewer(Station, picture, canDraw, state.CanSave);
        try { if (!await viewer.Show(XamlRoot)) return; } finally { viewer = null; }
        await Draw("", picture);
    }
}
