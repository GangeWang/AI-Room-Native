using AIROOM.Client;
using AIROOM.Desktop.Pages.Members;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>The owner's next message to the meeting room. While a round is going on, a message that names
/// a member can also give them work; the host says who is named, by the same rule the room uses.</summary>
public sealed partial class RoomComposer : UserControl
{
    sealed record Named(string? Member);
    static readonly string[] Purposes = ["ask", "task", "supplement"];

    readonly ProjectDraft draft;
    ProjectState state = null!;
    string? named;
    int asked;
    bool isSending;

    public RoomComposer()
    {
        InitializeComponent();
        draft = new ProjectDraft(Editor, "room");
        draft.Changed += OnTyped;
        EnterKey.Submits(Editor, Send);
    }

    /// <summary>The message is in the room.</summary>
    public event Action? Sent;

    public void Open(ProjectState state)
    {
        this.state = state;
        Editor.PlaceholderText = T.Of("在會議室發言（用 @名字 點名）", "Speak in the room (@name to address)");
        AutomationProperties.SetName(Editor, Editor.PlaceholderText);
        AutomationProperties.SetHelpText(Editor, T.Of("Enter 送出，Shift+Enter 換行", "Enter sends, Shift+Enter starts a new line"));
        StopButton.Content = T.Of("停止", "Stop");
        SendButton.Content = T.Of("送出", "Send");
        ToolTipService.SetToolTip(SendButton, "Enter");
        AutomationProperties.SetName(Purpose, T.Of("點名用途", "Purpose"));
        Purpose.ItemsSource = new[] { T.Of("只是問問", "Just ask"), T.Of("安排新任務", "New task"), T.Of("補充到他目前的任務", "Add to current task") };
        Purpose.SelectedIndex = 0;
    }

    string ChosenPurpose => PurposePart.Visibility == Visibility.Visible && Purpose.SelectedIndex > 0 ? Purposes[Purpose.SelectedIndex] : "ask";
    /// <summary>An interrupted write blocks new work but leaves explicit questions available.</summary>
    bool BlockedByWrite => state.WriteRecovery is not null && Purpose.SelectedIndex > 0;
    bool CanSend => state.CanRun && !BlockedByWrite && !isSending && !state.IsTalking && !(state.IsRunning && ChosenPurpose == "ask") && !draft.IsEmpty;

    public void Show()
    {
        if (state.Project is not { } project) return;
        draft.Open(project.Id);
        StopButton.Visibility = state.IsTalking ? Visibility.Visible : Visibility.Collapsed;
        ShowPurpose();
    }

    void ShowPurpose()
    {
        var isShown = named is not null && state.Project is { Step: "executing" or "acceptance", LacksSummary: false };
        // Never downgrade an unsent task to a discussion message without the owner choosing it.
        PurposePart.Visibility = isShown || BlockedByWrite ? Visibility.Visible : Visibility.Collapsed;
        if (BlockedByWrite)
        {
            PurposeText.Text = T.Of("請先處理上次中斷的寫入，或選「只是問問」繼續討論。",
                "Resolve the interrupted write first, or choose “Just ask” to continue the discussion.");
        }
        else if (named is { } member)
        {
            var name = state.Name(member);
            PurposeText.Text = Purpose.SelectedIndex switch
            {
                1 => T.Of($"追加一項任務到本輪，交給 {name}。", "Adds a task to this round."),
                2 => T.Of($"把補充要求送到 {name} 正在做的任務。", "Sends the extra requirement to their current task."),
                _ => T.Of($"{name} 只回答，不改任務。", "Answers only."),
            };
        }
        SendButton.IsEnabled = CanSend;
    }

    async void OnTyped()
    {
        if (state is null) return;
        ShowPurpose();
        var turn = ++asked;
        // Most messages name nobody.
        string? found = null;
        if (draft.Text.Contains('@') && state.Project is { } project)
        {
            try { found = (await state.Station.Host.Call<Named>("projects.named", new { project = project.Id, text = draft.Text }))?.Member; }
            catch (HostException) { return; }
            if (turn != asked) return;
        }
        if (found == named) return;
        named = found;
        ShowPurpose();
    }

    void OnPurpose(object sender, SelectionChangedEventArgs args) { if (state is not null) ShowPurpose(); }
    void OnSend(object sender, RoutedEventArgs args) => Send();
    async void OnStop(object sender, RoutedEventArgs args) => await state.Station.Do("projects.stopTalking");

    async void Send()
    {
        if (!CanSend) return;
        isSending = true;
        ShowPurpose();
        var purpose = ChosenPurpose;
        var isDone = await draft.Submit(text => purpose == "task"
            ? RoundReopeningDialog.AddTask(state, XamlRoot, text)
            : state.Do("send", project => new { project, text, purpose }));
        isSending = false;
        if (isDone)
        {
            Purpose.SelectedIndex = 0;
            Sent?.Invoke();
        }
        ShowPurpose();
    }
}
