using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Live;

/// <summary>Server changes are explicit. A saved password never comes back from the host.</summary>
public sealed partial class BroadcastSetup : UserControl
{
    StageActions actions = null!;
    LiveState? state;
    bool rendering;
    bool confirming;
    bool portEdited;

    public BroadcastSetup() => InitializeComponent();

    internal void Open(StageActions context)
    {
        actions = context;
        EnabledBox.Content = T.Of("連接 OBS（直播輸出）", "Connect to OBS (show output)");
        Instructions.Text = T.Of("在 OBS 的「工具」開啟 WebSocket 伺服器。輸入連接埠和密碼後，按「儲存連線設定」。",
                                 "Enable the WebSocket server under Tools in OBS. Enter the port and password, then save the connection.");
        PortLabel.Text = T.Of("連接埠", "Port");
        Apply.Content = T.Of("儲存連線設定", "Save connection");
        ClearSecret.Content = T.Of("清除密碼", "Clear password");
        PortNote.Text = T.Of("更換連接埠會中斷連線並清除舊密碼。若新伺服器需要密碼，請一起輸入。",
                            "Changing the port disconnects OBS and clears the old password. Enter the new one if needed.");
        BuildScene.Content = T.Of("建立或更新場景", "Create or update scene");
        OutputTitle.Text = T.Of("開播時", "When starting");
        Notes.Content = T.Of("右側顯示聊天室", "Show chat on the right");
        MixerHint.Text = T.Of("會保留 OBS 現有的混音器設定。請先預覽場景並確認收音。收播時只會嘗試停止這場直播開啟的輸出。",
                             "Your OBS mixer settings are preserved. Preview the scene and check audio. Only outputs started by this show will be stopped.");
        AutomationProperties.SetName(Secret, T.Of("OBS WebSocket 密碼", "OBS WebSocket password"));
        AutomationProperties.SetName(Port, T.Of("OBS 連接埠", "OBS port"));
        AutomationProperties.SetName(Output, T.Of("開播時的 OBS 輸出", "OBS outputs on start"));
        Add("none", T.Of("不變更輸出", "Leave outputs alone"));
        Add("record", T.Of("開始錄影", "Record"));
        Add("stream", T.Of("開始串流", "Stream"));
        Add("streamAndRecord", T.Of("錄影並串流", "Record and stream"));
        Port.ValueChanged += OnPort;

        void Add(string id, string label) => Output.Items.Add(new ComboBoxItem { Tag = id, Content = label });
    }

    internal void HideSecrets()
    {
        Secret.Password = "";
        portEdited = false;
    }

    internal void Update(LiveState now)
    {
        rendering = true;
        var obs = now.Obs;
        if (state?.Obs.Port != obs.Port || state.Show.Run != now.Show.Run || !now.Show.CanSave || !obs.Enabled)
            HideSecrets();
        state = now;
        EnabledBox.IsChecked = obs.Enabled;
        EnabledBox.IsEnabled = actions.Editable && !confirming;
        if (!portEdited && Port.Value != obs.Port) Port.Value = obs.Port;
        ClearSecret.Visibility = obs.HasPassword ? Visibility.Visible : Visibility.Collapsed;
        Connection.Text = obs.Connection switch
        {
            "connected" => $"OBS {obs.Detail}",
            "connecting" => T.Of("連線中", "Connecting"),
            "failed" => T.Of("未能連線", "Connection failed"),
            _ => T.Of("未連線", "Disconnected")
        };
        Connection.Tone = obs.Connection switch
        {
            "connected" => StudioTone.Moss, "failed" => StudioTone.Warning, _ => StudioTone.Neutral
        };
        Output.SelectedItem = Output.Items.OfType<ComboBoxItem>().FirstOrDefault(item => Equals(item.Tag, obs.Output));
        Notes.IsChecked = obs.Notes;
        ConnectButton.Content = obs.Connection == "connected" ? T.Of("中斷連線", "Disconnect") : T.Of("連接 OBS", "Connect to OBS");
        StudioPanel.Notice(SceneState, obs.Scene);
        StudioPanel.Notice(Result, !obs.Pending || now.Show.Active ? obs.Status : null);
        var issue = obs.Connection == "failed" ? obs.Detail : !obs.Pending || now.Show.Active ? obs.Warning : null;
        StudioPanel.Notice(Warning, issue);
        Check.Update(actions.Station, now);
        rendering = false;
        Buttons();
    }

    void Buttons()
    {
        if (state is not { } now || rendering) return;
        var obs = now.Obs;
        var editing = obs.Enabled && actions.Editable && !confirming;
        var changed = portEdited || Secret.Password.Length > 0;
        Port.IsEnabled = Secret.IsEnabled = editing;
        Notes.IsEnabled = Output.IsEnabled = editing;
        Apply.IsEnabled = editing && changed && double.IsFinite(Port.Value) && Port.Value == Math.Truncate(Port.Value);
        ClearSecret.IsEnabled = editing && obs.HasPassword && !changed;
        ConnectButton.IsEnabled = obs.Connection == "connected" ? actions.CanDisconnect && !confirming : editing && !changed;
        BuildScene.IsEnabled = editing && !changed && !now.Show.DuplicatePort && obs.Connection == "connected" && now.Show.Hosts.Length > 0;
        PortNote.Visibility = portEdited ? Visibility.Visible : Visibility.Collapsed;
        if (portEdited) Secret.PlaceholderText = T.Of("新伺服器的密碼", "New server password");
        else Secret.PlaceholderText = obs.HasPassword ? T.Of("已儲存，留空則保留", "Saved. Leave blank to keep") :
                                                        T.Of("WebSocket 密碼", "WebSocket password");
    }

    void OnPort(NumberBox input, NumberBoxValueChangedEventArgs args)
    {
        if (rendering || state is null) return;
        if (!double.IsFinite(args.NewValue))
        {
            input.Value = state.Obs.Port;
            return;
        }
        portEdited = args.NewValue != state.Obs.Port;
        Buttons();
    }

    void OnSecret(object sender, RoutedEventArgs args) => Buttons();

    async void OnApply(object sender, RoutedEventArgs args)
    {
        if (!Apply.IsEnabled || state is null) return;
        var port = (int)Port.Value;
        // A replacement stays only in PasswordBox until the owner chooses to save it.
        if (await actions.Change("stage.obs", new { port, password = Secret.Password }))
        {
            HideSecrets();
            Buttons();
        }
    }

    async void OnClear(object sender, RoutedEventArgs args)
    {
        if (!ClearSecret.IsEnabled || state is null) return;
        var prior = state.Obs;
        confirming = true;
        Update(state);
        try
        {
            if (await Dialogs.Confirm(XamlRoot, T.Of("清除 OBS 密碼？", "Clear the OBS password?"),
                T.Of("會中斷目前的連線。下次連線時需要重新輸入密碼。", "OBS will disconnect. Enter the password again next time."),
                T.Of("清除密碼", "Clear password")) && IsLoaded && state.Obs.Port == prior.Port && state.Obs.HasPassword)
                await actions.Change("stage.obs", new { clearPassword = true });
        }
        finally { confirming = false; Update(state); }
    }

    void OnEnabled(object sender, RoutedEventArgs args) => _ = actions.Change("stage.obs", new { enabled = EnabledBox.IsChecked == true });
    void OnNotes(object sender, RoutedEventArgs args) => _ = actions.Change("stage.obs", new { notes = Notes.IsChecked == true });

    void OnOutput(object sender, SelectionChangedEventArgs args)
    {
        if (!rendering && state is not null && Output.SelectedItem is ComboBoxItem { Tag: string output } && state.Obs.Output != output)
            _ = actions.Change("stage.obs", new { output });
    }

    void OnConnect(object sender, RoutedEventArgs args)
    {
        if (state?.Obs.Connection == "connected") _ = actions.Disconnect("stage.disconnectOBS");
        else if (ConnectButton.IsEnabled) _ = actions.Change("stage.connectOBS");
    }

    async void OnBuild(object sender, RoutedEventArgs args)
    {
        if (state is not { } before || !BuildScene.IsEnabled) return;
        confirming = true;
        Update(before);
        try
        {
            if (!await Dialogs.Confirm(XamlRoot, T.Of("更新 OBS 場景？", "Update the OBS scene?"),
                T.Of("會在 OBS 建立或更新 AI Room 的場景和來源。請先確認目前不是對外直播的場景。",
                     "This will create or update the AI Room scene and sources. Check that the scene is off air first."),
                T.Of("更新場景", "Update scene"))) return;
            if (!IsLoaded || state.Obs.Port != before.Obs.Port || state.Obs.Connection != "connected" ||
                before.Show.Run != state.Show.Run || before.Show.Topic != state.Show.Topic ||
                !before.Show.Hosts.SequenceEqual(state.Show.Hosts)) return;
            await actions.Change("stage.scene");
        }
        finally { confirming = false; Update(state); }
    }
}
