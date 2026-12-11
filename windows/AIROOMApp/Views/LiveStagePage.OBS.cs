using AIROOMApp.Controls;
using AIROOMCore;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOMApp.Views;

public sealed partial class LiveStagePage
{
    string hostDraft = "";
    TextBlock? obsStatusLine;
    Button? obsConnectButton;
    Button? obsDisconnectButton;
    Button? obsBuildButton;
    Button? obsFinishButton;
    Button? obsConfirmButton;
    ToggleSwitch? obsEnabledSwitch;

    UIElement BuildObsPanel()
    {
        var settings = Model.StageSettings().Obs ?? new();
        var editable = Model.StorageAvailable && !Model.LiveActive && !Model.ObsMayOwnOutput;
        var panel = new StackPanel { Spacing = 9 };
        panel.Children.Add(new TextBlock
        {
            Text = "OBS Studio",
            FontSize = 15,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
        });
        obsEnabledSwitch = new ToggleSwitch { Header = "在 OBS 放送直播舞台", IsOn = settings.Enabled, IsEnabled = editable };
        panel.Children.Add(obsEnabledSwitch);
        var port = new NumberBox
        {
            Header = "WebSocket 連接埠", Value = settings.Port, Minimum = 1024, Maximum = 65535,
            SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact, Width = 160, IsEnabled = editable,
        };
        var password = new PasswordBox
        {
            Header = "WebSocket 密碼", Password = settings.Password, MaxLength = 256, IsEnabled = editable,
            PasswordRevealMode = PasswordRevealMode.Hidden, HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        var fields = new Grid { ColumnSpacing = 12 };
        fields.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        fields.ColumnDefinitions.Add(new ColumnDefinition());
        Grid.SetColumn(password, 1);
        fields.Children.Add(port);
        fields.Children.Add(password);
        panel.Children.Add(fields);

        var output = new ComboBox { Header = "開始直播時", IsEnabled = editable, MinWidth = 160 };
        foreach (var label in new[] { "只更新 OBS 場景", "開始 OBS 錄影", "開始 OBS 推流", "開始 OBS 推流與錄影" })
            output.Items.Add(label);
        output.SelectedIndex = Math.Clamp((int)settings.Output, 0, 3);
        panel.Children.Add(output);
        var captions = new CheckBox { Content = "顯示字幕", IsChecked = settings.Captions, IsEnabled = editable };
        var notes = new CheckBox { Content = "顯示聊天室（發言與留言）", IsChecked = settings.Notes, IsEnabled = editable };
        var checks = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        checks.Children.Add(captions);
        checks.Children.Add(notes);
        panel.Children.Add(checks);

        void Save()
        {
            var value = double.IsFinite(port.Value) ? (int)port.Value : settings.Port;
            Model.UpdateObsSettings(settings with
            {
                Enabled = obsEnabledSwitch.IsOn, Port = value, Password = password.Password,
                Output = (ObsOutput)Math.Max(0, output.SelectedIndex),
                Captions = captions.IsChecked == true, Notes = notes.IsChecked == true,
            });
            UpdateObsControls();
        }

        obsEnabledSwitch.Toggled += (_, _) => Save();
        port.ValueChanged += (_, _) => Save();
        password.PasswordChanged += (_, _) => Save();
        output.SelectionChanged += (_, _) => Save();
        captions.Click += (_, _) => Save();
        notes.Click += (_, _) => Save();

        var actions = new StudioWrapPanel { Spacing = 8 };
        obsConnectButton = new Button { Content = "連線" };
        obsConnectButton.Click += async (_, _) => await Model.ConnectObsAsync();
        obsDisconnectButton = new Button { Content = "中斷連線" };
        obsDisconnectButton.Click += async (_, _) => await Model.DisconnectObsAsync();
        obsBuildButton = new Button { Content = "建立直播場景" };
        obsBuildButton.Click += async (_, _) => await Model.BuildObsSceneAsync(topicDraft);
        obsFinishButton = MakeObsStopButton();
        obsConfirmButton = MakeObsConfirmButton();
        actions.Children.Add(obsConnectButton);
        actions.Children.Add(obsDisconnectButton);
        actions.Children.Add(obsBuildButton);
        actions.Children.Add(obsFinishButton);
        actions.Children.Add(obsConfirmButton);
        panel.Children.Add(actions);
        obsStatusLine = new TextBlock { TextWrapping = TextWrapping.Wrap };
        panel.Children.Add(obsStatusLine);
        panel.Children.Add(new TextBlock
        {
            Text = "先在 OBS 開啟 WebSocket 伺服器。主播畫面需要 DistroAV 和 VTube Studio 的 Live2D Camera NDI 輸出。",
            Style = (Style)Application.Current.Resources["StudioSubtitle"],
        });
        UpdateObsControls();
        return Panel(panel);
    }

    void UpdateObsControls()
    {
        if (obsStatusLine is null) return;
        obsStatusLine.Text = Model.ObsStatus;
        var idle = !Model.LiveActive && !Model.ObsMayOwnOutput;
        var canConnect = idle && Model.StorageAvailable && obsEnabledSwitch?.IsOn == true;
        obsConnectButton!.IsEnabled = canConnect;
        obsDisconnectButton!.IsEnabled = idle && Model.ObsConnected;
        obsBuildButton!.IsEnabled = canConnect;
        obsFinishButton!.Visibility = !Model.LiveActive && Model.ObsMayOwnOutput ? Visibility.Visible : Visibility.Collapsed;
        obsConfirmButton!.Visibility = obsFinishButton.Visibility;
    }

    Button MakeObsStopButton()
    {
        var button = new Button { Content = "重試停止上一場輸出" };
        button.Click += async (_, _) =>
        {
            await Model.StopObsForExitAsync();
            Render();
        };
        return button;
    }

    Button MakeObsConfirmButton()
    {
        var button = new Button { Content = "我已在 OBS 確認" };
        button.Click += async (_, _) =>
        {
            var confirm = new ContentDialog
            {
                XamlRoot = XamlRoot, Title = "上一場 OBS 輸出已停止？",
                Content = "請先在 OBS 確認推流與錄影都已停止。確認後將清除 AI Room 對上一場的追蹤。",
                PrimaryButtonText = "清除追蹤", CloseButtonText = "取消", DefaultButton = ContentDialogButton.Close,
            };
            if (await confirm.ShowAsync() != ContentDialogResult.Primary) return;
            await Model.ConfirmObsOutputsStoppedAsync();
            Render();
        };
        return button;
    }
}
