using System.ComponentModel;
using AIROOMApp.Controls;
using AIROOMApp.Services;
using AIROOMApp.ViewModels;
using AIROOMCore;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Shapes;
using Microsoft.UI.Xaml.Media;

namespace AIROOMApp.Views;

/// <summary>直播間: a bounded, manual co-host show inside the room it was started
/// from, plus the 直播舞台 setup that turns replies into voice and drives each
/// member's VTube Studio avatar (ported from the macOS LiveStageView).</summary>
public sealed partial class LiveStagePage : Page
{
    string topicDraft = "";
    string audienceDraft = "";
    string audienceName = "";
    readonly Dictionary<MemberID, string> scriptDrafts = [];
    readonly Dictionary<MemberID, TextBlock> stageStatusLines = [];
    readonly Dictionary<MemberID, TextBlock> rigStatusLines = [];
    readonly Dictionary<MemberID, ContentPresenter> speakingBadges = [];
    SpeechPlayer.VoiceOption[]? voices;
    readonly Dictionary<MemberID, TextBlock> bodyNoteLines = [];
    bool showStage;
    readonly Button showTab = new() { Content = "直播" };
    readonly Button stageTab = new() { Content = "舞台設定" };
    TextBlock? stageSubtitleText;
    readonly StudioMessageArrival liveArrival = new();
    public Border PageTabs { get; } = new()
    {
        Padding = new Thickness(3),
        CornerRadius = new CornerRadius(18),
        BorderThickness = new Thickness(1),
        BorderBrush = (Brush)Application.Current.Resources["StudioBorderBrush"],
        Background = (Brush)Application.Current.Resources["StudioToolbarBrush"],
    };

    public LiveStagePage()
    {
        InitializeComponent();
        BuildTabs();
        topicDraft = Model.LiveConfig().Topic;
        Render();
        Loaded += (_, _) => App.Model.PropertyChanged += OnModelPropertyChanged;
        Unloaded += (_, _) => App.Model.PropertyChanged -= OnModelPropertyChanged;
    }

    WorkbenchModel Model => App.Model;

    void OnModelPropertyChanged(object? sender, PropertyChangedEventArgs args)
    {
        if (args.PropertyName is null
            or nameof(WorkbenchModel.AutomationVersion)
            or nameof(WorkbenchModel.RoomsVersion))
        {
            _ = DispatcherQueue.TryEnqueue(Render);
        }
        if (args.PropertyName is null or nameof(WorkbenchModel.StageVersion))
        {
            _ = DispatcherQueue.TryEnqueue(UpdateStageLines);
        }
        if (args.PropertyName is null or nameof(WorkbenchModel.ObsStatus))
            _ = DispatcherQueue.TryEnqueue(UpdateObsControls);
    }

    void Render()
    {
        Root.Children.Clear();
        ShowHeader.Children.Clear();
        ShowMessages.Children.Clear();
        ShowFooter.Children.Clear();
        stageStatusLines.Clear();
        rigStatusLines.Clear();
        speakingBadges.Clear();
        bodyNoteLines.Clear();
        stageSubtitleText = null;
        obsStatusLine = null;
        StageScroll.Visibility = showStage ? Visibility.Visible : Visibility.Collapsed;
        ShowLayout.Visibility = showStage ? Visibility.Collapsed : Visibility.Visible;
        if (showStage)
        {
            Root.Children.Add(new TextBlock { Text = "舞台設定", Style = (Style)Application.Current.Resources["StudioTitle"] });
            RenderStageSetup();
            return;
        }
        RenderConfig();
        RenderBodyNotes();
        RenderTranscript();
        RenderAudience();
    }

    void BuildTabs()
    {
        var bar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        foreach (var button in new[] { showTab, stageTab })
        {
            button.Padding = new Thickness(12, 2, 12, 3);
            button.MinHeight = 26;
            button.CornerRadius = new CornerRadius(14);
            button.BorderThickness = new Thickness(0);
            bar.Children.Add(button);
        }
        showTab.Click += (_, _) => SwitchTab(false);
        stageTab.Click += (_, _) => SwitchTab(true);
        PageTabs.Child = bar;
        UpdateTabs();
    }

    void SwitchTab(bool stage)
    {
        if (stage == showStage) return;
        var previous = showStage ? 1 : 0;
        showStage = stage;
        UpdateTabs();
        Render();
        StudioMotion.RevealTab(showStage ? (FrameworkElement)StageScroll : ShowLayout, previous, showStage ? 1 : 0);
    }

    void UpdateTabs()
    {
        var active = (Brush)Application.Current.Resources["StudioSecondaryBrush"];
        var clear = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        showTab.Background = showStage ? clear : active;
        stageTab.Background = showStage ? active : clear;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetItemStatus(showTab, showStage ? "" : "目前分頁");
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetItemStatus(stageTab, showStage ? "目前分頁" : "");
    }

    static Border AirBadge(bool live, int turns) => new()
    {
        Padding = new Thickness(10, 4, 10, 5),
        CornerRadius = new CornerRadius(15),
        Background = (Brush)Application.Current.Resources["StudioElevatedBrush"],
        VerticalAlignment = VerticalAlignment.Center,
        Child = new TextBlock
        {
            Text = live ? $"● ON AIR · {turns}" : "● OFF AIR",
            FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            Foreground = (Brush)Application.Current.Resources[live ? "StudioOrangeBrush" : "StudioMutedBrush"],
        },
    };

    void RenderBodyNotes()
    {
        var panel = new StackPanel { Spacing = 4 };
        var any = false;
        bodyNoteLines.Clear();
        foreach (var agent in Model.EnabledMemberIDs)
        {
            if (Model.LiveBodyNote(agent) is not { Length: > 0 } note) continue;
            any = true;
            var line = new TextBlock { Text = Model.MemberName(agent) + "：" + note, FontSize = 12, Opacity = 0.75, TextWrapping = TextWrapping.Wrap };
            bodyNoteLines[agent] = line;
            panel.Children.Add(line);
        }
        if (any)
        {
            panel.Children.Insert(0, new TextBlock { Text = "身體狀態", FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Opacity = 0.85 });
            ShowHeader.Children.Add(panel);
        }
    }

    // MARK: 直播舞台（TTS + VTube Studio）

    void RenderStageSetup()
    {
        Root.Children.Add(BuildObsPanel());
        var stage = Model.StageSettings();
        var panel = new StackPanel { Spacing = 10 };
        panel.Children.Add(new TextBlock { Text = "直播舞台：語音與 VTube Studio", FontSize = 15, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });

        var speech = new ToggleSwitch { Header = "直播時用語音念出發言（Windows 內建 TTS）", IsOn = stage.SpeechEnabled };
        speech.Toggled += (_, _) => Model.UpdateStage(item => item.SpeechEnabled = speech.IsOn);
        panel.Children.Add(speech);
        panel.Children.Add(new TextBlock
        {
            Text = "想要更自然的中文聲音：系統設定 → 時間與語言 → 語音 → 新增語音，下載高品質語音後回到這裡選擇。",
            FontSize = 12,
            Opacity = 0.7,
            TextWrapping = TextWrapping.Wrap,
        });

        var vts = new ToggleSwitch { Header = "連接 VTube Studio（每位成員一個 Live2D 形象）", IsOn = stage.VtsEnabled };
        vts.Toggled += (_, _) => Model.UpdateStage(item => item.VtsEnabled = vts.IsOn);
        panel.Children.Add(vts);
        var bodies = new ToggleSwitch
        {
            Header = "讓 agent 用身體工具開台（agent 全程用自己的身體說話與動作；需要 Claude Code 或 Codex）",
            IsOn = stage.AgentBodies,
        };
        bodies.Toggled += (_, _) => Model.UpdateStage(item => item.AgentBodies = bodies.IsOn);
        panel.Children.Add(bodies);
        panel.Children.Add(new TextBlock
        {
            Text = "開台時每位成員的 agent 帶著自己的 airoom-body 工具：say 說話（拿到發言權才有效）、pose 移動自己的 Live2D 身體、expression 換表情、motion 播動作。AI Room 只管把發言權交給誰；整場直播 agent 都在場。",
            FontSize = 12,
            Opacity = 0.7,
            TextWrapping = TextWrapping.Wrap,
        });
        var launchRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        var launch = new Button { Content = "開啟 VTube Studio", IsEnabled = stage.VtsEnabled && Model.AvatarMembers().Count > 0 };
        launch.Click += (_, _) => _ = Model.LaunchVTubeStudioAsync();
        launchRow.Children.Add(launch);
        if (Model.StageLaunchStatus is { } launchStatus)
        {
            launchRow.Children.Add(new ProgressRing { Width = 16, Height = 16, IsActive = true });
            launchRow.Children.Add(new TextBlock { Text = launchStatus, VerticalAlignment = VerticalAlignment.Center, Opacity = 0.8 });
        }
        panel.Children.Add(launchRow);
        if (Model.StageLastWarning is { } warning)
        {
            panel.Children.Add(new TextBlock
            {
                Text = "⚠ " + warning,
                Foreground = new SolidColorBrush(Microsoft.UI.Colors.Orange),
                TextWrapping = TextWrapping.Wrap,
                FontSize = 12,
            });
        }
        panel.Children.Add(new TextBlock
        {
            Text = "Windows 上的 VTube Studio 是 Steam 版：第一次請先用 Steam 安裝並啟動過一次；「開啟 VTube Studio」會一個一個開（連接埠由小到大），開好自動連線。第一次使用要在 VTS 設定開啟「Start API」。VTS.exe 不在 Steam 資料夾時，可在「設定 → 工作台」填完整路徑。",
            FontSize = 12,
            Opacity = 0.7,
            TextWrapping = TextWrapping.Wrap,
        });
        panel.Children.Add(new TextBlock
        {
            Text = "AI 只能從固定的 8 種情緒中選擇；App 只觸發你在下方對應、且目前模型確實存在的熱鍵。VTS 授權 Token 只存在本機加密資料中。聲音從系統預設輸出播放，OBS 擷取桌面音訊即可。",
            FontSize = 12,
            Opacity = 0.6,
            TextWrapping = TextWrapping.Wrap,
        });
        Root.Children.Add(Panel(panel));

        foreach (var agent in Model.EnabledMemberIDs)
        {
            Root.Children.Add(MemberStagePanel(agent, stage));
        }
    }

    UIElement MemberStagePanel(MemberID agent, LiveStageSettings stage)
    {
        var character = stage.Character(agent);
        var panel = new StackPanel { Spacing = 8 };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        head.Children.Add(AvatarFor(agent, 30));
        head.Children.Add(new TextBlock
        {
            Text = Model.MemberName(agent),
            FontSize = 15,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center,
        });
        var speaking = new ContentPresenter { Visibility = Model.StageSpeaking == agent ? Visibility.Visible : Visibility.Collapsed };
        speaking.Content = new TextBlock { Text = "發言中", Foreground = new SolidColorBrush(Microsoft.UI.Colors.DarkOrange), VerticalAlignment = VerticalAlignment.Center, FontSize = 12 };
        speakingBadges[agent] = speaking;
        head.Children.Add(speaking);
        var spacer = new Microsoft.UI.Xaml.Controls.Border { HorizontalAlignment = HorizontalAlignment.Stretch };
        head.Children.Add(spacer);
        var rehearse = new Button { Content = "試演", IsEnabled = !Model.LiveActive && stage.Performs };
        rehearse.Click += (_, _) => Model.RehearseStage(agent, Model.MemberName(agent), ScriptDraft(agent));
        head.Children.Add(rehearse);
        panel.Children.Add(head);

        var script = new TextBox
        {
            PlaceholderText = "自訂試演台詞（可留空；可用 [happy]、[pose head=10 arms=1,0] 等標籤）",
            Text = ScriptDraft(agent),
            AcceptsReturn = false,
        };
        script.TextChanged += (_, _) => scriptDrafts[agent] = script.Text;
        panel.Children.Add(script);

        panel.Children.Add(new ToggleSwitch
        {
            Header = "這位有自己的 VTube Studio 形象",
            IsOn = character.DrivesAvatar,
        });

        if (character.DrivesAvatar)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
            var port = new TextBox
            {
                Header = "VTS 連接埠",
                Text = character.VtsPort.ToString(),
                Width = 120,
            };
            port.LostFocus += (_, _) =>
            {
                if (int.TryParse(port.Text, out var value) && value != character.VtsPort)
                {
                    Model.UpdateStageCharacter(agent, item => item.VtsPort = value);
                }
            };
            row.Children.Add(port);
            var connect = new Button
            {
                Content = Model.StageConnected(agent) ? "重新連線" : "連線",
                Style = (Style)Application.Current.Resources["StudioPrimaryButton"],
                IsEnabled = stage.VtsEnabled && !Model.StageBusy(agent),
            };
            connect.Click += (_, _) => Model.ConnectVTubeStudio(agent);
            row.Children.Add(connect);
            if (Model.StageConnected(agent) || Model.StageBusy(agent))
            {
                var hotkeys = new Button { Content = "重新讀取熱鍵" };
                hotkeys.Click += (_, _) => _ = Model.RefreshStageHotkeysAsync(agent);
                row.Children.Add(hotkeys);
                var disconnect = new Button { Content = "中斷" };
                disconnect.Click += (_, _) => Model.DisconnectVTubeStudio(agent);
                row.Children.Add(disconnect);
            }
            if (character.VtsToken.Length > 0)
            {
                var forget = new Button { Content = "撤銷授權" };
                forget.Click += (_, _) => Model.ForgetStageToken(agent);
                row.Children.Add(forget);
            }
            panel.Children.Add(row);

            var status = new TextBlock { FontSize = 12, Opacity = 0.85, TextWrapping = TextWrapping.Wrap, Text = ConnectionText(agent) };
            stageStatusLines[agent] = status;
            panel.Children.Add(status);

            var modelOptions = new List<(string Value, string Label)>
            {
                ("", "沿用 VTS 目前的模型"),
            };
            var models = Model.StageModels(agent);
            if (character.VtsModelID.Length > 0 && models.All(item => item.Id != character.VtsModelID))
            {
                modelOptions.Add((character.VtsModelID, (character.VtsModelName.Length == 0 ? character.VtsModelID[..8] : character.VtsModelName) + "（離線）"));
            }
            foreach (var item in models) modelOptions.Add((item.Id, item.Name));
            panel.Children.Add(Picker("模型", modelOptions, character.VtsModelID,
                value => Model.ChooseStageModel(agent, models.FirstOrDefault(item => item.Id == value)), 340));
            panel.Children.Add(new TextBlock
            {
                Text = "兩個 VTS 共用設定，開啟時會是同一個模型；連線後自動換成這裡選的。",
                FontSize = 11,
                Opacity = 0.6,
                TextWrapping = TextWrapping.Wrap,
            });

            panel.Children.Add(new ToggleSwitch
            {
                Header = "讓 AI 接管骨架（AI 用 [pose …] 標籤控制頭、眼、眉、笑、手；沒說話時自動眨眼呼吸）",
                IsOn = character.AiRig,
            });
            if (character.AiRig && Model.StageRigStatus(agent).Length > 0)
            {
                var rigStatus = new TextBlock
                {
                    FontSize = 11,
                    Opacity = 0.6,
                    FontFamily = new FontFamily("Consolas"),
                    Text = Model.StageRigStatus(agent),
                    TextWrapping = TextWrapping.Wrap,
                };
                rigStatusLines[agent] = rigStatus;
                panel.Children.Add(rigStatus);
            }

            var mouth = new TextBox { Header = "嘴型參數（VTS 預設輸入為 MouthOpen）", Text = character.MouthParameter, Width = 220 };
            mouth.LostFocus += (_, _) => Model.UpdateStageCharacter(agent, item => item.MouthParameter = mouth.Text.Trim());
            panel.Children.Add(mouth);

            panel.Children.Add(EmotionGrid(agent, character));
        }

        panel.Children.Add(VoicePanel(agent, character));

        return Panel(panel);
    }

    UIElement VoicePanel(MemberID agent, LiveCharacterStage character)
    {
        var panel = new StackPanel { Spacing = 6 };
        voices ??= SpeechPlayer.Voices();
        var options = new List<(string Value, string Label)> { ("", "系統預設") };
        foreach (var voice in voices) options.Add((voice.Id, $"{voice.Name} · {voice.Language}"));
        panel.Children.Add(Picker("聲音", options, character.VoiceIdentifier,
            value => Model.UpdateStageCharacter(agent, item => item.VoiceIdentifier = value), 340));
        var sliders = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 18 };
        sliders.Children.Add(RateSlider("語速", character.SpeechRate, 0.3, 0.65, value => Model.UpdateStageCharacter(agent, item => item.SpeechRate = value)));
        sliders.Children.Add(RateSlider("音高", character.Pitch, 0.5, 2.0, value => Model.UpdateStageCharacter(agent, item => item.Pitch = value)));
        panel.Children.Add(sliders);
        return panel;
    }

    UIElement RateSlider(string label, double value, double min, double max, Action<double> apply)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        row.Children.Add(new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center });
        var readout = new TextBlock { Text = value.ToString("F2"), VerticalAlignment = VerticalAlignment.Center, Width = 34 };
        var slider = new Slider { Minimum = min, Maximum = max, StepFrequency = 0.01, Value = value, Width = 160 };
        slider.ValueChanged += (_, _) => readout.Text = slider.Value.ToString("F2");
        // Apply once on release so dragging does not fight a full re-render.
        slider.PointerCaptureLost += (_, _) => apply(Math.Round(slider.Value, 2));
        row.Children.Add(slider);
        row.Children.Add(readout);
        return row;
    }

    UIElement EmotionGrid(MemberID agent, LiveCharacterStage character)
    {
        var panel = new StackPanel { Spacing = 6 };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        head.Children.Add(new TextBlock { Text = "情緒 → 熱鍵", FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center });
        var auto = new Button
        {
            Content = "依名稱自動對應",
            IsEnabled = Model.StageHotkeys(agent).Count > 0,
        };
        auto.Click += (_, _) => Model.AutoMapStageEmotions(agent);
        head.Children.Add(auto);
        panel.Children.Add(head);
        var hotkeys = Model.StageHotkeys(agent);
        foreach (var emotion in Enum.GetValues<LiveEmotion>())
        {
            if (emotion == LiveEmotion.Neutral) continue;
            var key = emotion.ToString().ToLowerInvariant();
            var options = new List<(string Value, string Label)> { ("", "不觸發") };
            if (character.EmotionHotkeys.TryGetValue(key, out var mapped) && hotkeys.All(item => item.Id != mapped))
            {
                options.Add((mapped, "（離線）" + mapped[..Math.Min(mapped.Length, 8)]));
            }
            foreach (var hotkey in hotkeys) options.Add((hotkey.Id, $"{hotkey.Name} · {hotkey.Type}"));
            panel.Children.Add(Picker(emotion.ZhTitle(), options, character.EmotionHotkeys.GetValueOrDefault(key, ""),
                value =>
                {
                    Model.UpdateStageCharacter(agent, item =>
                    {
                        if (value.Length == 0) item.EmotionHotkeys.Remove(key);
                        else item.EmotionHotkeys[key] = value;
                    });
                }, 300));
        }
        return panel;
    }

    string ConnectionText(MemberID agent)
    {
        var (kind, detail) = Model.StageConnection(agent);
        return kind switch
        {
            "connecting" => "⏳ " + detail,
            "reconnecting" => "↻ " + detail,
            "connected" => $"● 已連線 · 模型：{(detail.Length == 0 ? "（未載入）" : detail)} · {Model.StageHotkeys(agent).Count} 個熱鍵",
            "failed" => "✖ " + detail,
            _ => "○ 未連線",
        };
    }

    void UpdateStageLines()
    {
        UpdateObsControls();
        foreach (var (agent, line) in stageStatusLines)
        {
            line.Text = ConnectionText(agent);
        }
        foreach (var (agent, line) in rigStatusLines)
        {
            line.Text = Model.StageRigStatus(agent);
        }
        foreach (var (agent, badge) in speakingBadges)
        {
            badge.Visibility = Model.StageSpeaking == agent ? Visibility.Visible : Visibility.Collapsed;
        }
        foreach (var (agent, line) in bodyNoteLines)
        {
            if (Model.LiveBodyNote(agent) is { Length: > 0 } note) line.Text = Model.MemberName(agent) + "：" + note;
        }
        if (stageSubtitleText is not null)
        {
            var subtitle = Model.StageSubtitle;
            stageSubtitleText.Text = subtitle.Length == 0 ? "（尚未有人發言）" : subtitle;
        }
    }

    // MARK: the text show

    void RenderConfig()
    {
        var config = Model.LiveConfig();
        var live = Model.LiveActive;
        var top = new Grid { ColumnSpacing = 9 };
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.ColumnDefinitions.Add(new ColumnDefinition());
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var topic = new TextBox { PlaceholderText = "直播主題", Text = topicDraft, IsEnabled = !live };
        topic.TextChanged += (_, _) => topicDraft = topic.Text;
        var start = new Button
        {
            Content = live ? "■ 停止直播" : "▶ 開始直播",
            Style = (Style)Application.Current.Resources["StudioPrimaryButton"],
            IsEnabled = live || (Model.StorageAvailable && !Model.ObsMayOwnOutput),
        };
        start.Click += (_, _) =>
        {
            if (Model.LiveActive) Model.StopLiveShow();
            else
            {
                Model.UpdateLiveConfig(settings => settings.Topic = topicDraft.Trim());
                Model.StartLiveShow();
            }
        };
        Grid.SetColumn(topic, 1);
        Grid.SetColumn(start, 2);
        top.Children.Add(AirBadge(live, Model.LiveTurns));
        top.Children.Add(topic);
        top.Children.Add(start);
        ShowHeader.Children.Add(top);
        if (!live && Model.ObsMayOwnOutput)
        {
            ShowHeader.Children.Add(new TextBlock { Text = Model.ObsStatus, TextWrapping = TextWrapping.Wrap });
            ShowHeader.Children.Add(new StudioWrapPanel { Children = { MakeObsStopButton(), MakeObsConfirmButton() } });
        }

        var hosts = new StudioWrapPanel();
        hosts.Children.Add(new TextBlock { Text = "主持", Margin = new Thickness(0, 6, 12, 0),
            FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        var room = Model.LiveRoomSnapshot();
        foreach (var member in Model.EnabledMemberIDs)
        {
            var label = StackRow(AvatarFor(member, 22), new TextBlock
            {
                Text = Model.MemberName(member), VerticalAlignment = VerticalAlignment.Center, FontSize = 12,
            });
            var host = new CheckBox
            {
                Content = label, MinWidth = 0, MinHeight = 30, Margin = new Thickness(0, 0, 9, 0),
                IsEnabled = !live && Model.StorageAvailable, IsChecked = room?.Participants.Contains(member) ?? true,
            };
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(host, $"主持 · {Model.MemberName(member)}");
            host.Checked += (_, _) => Model.SetLiveHost(member, true);
            host.Unchecked += (_, _) => Model.SetLiveHost(member, false);
            hosts.Children.Add(host);
        }
        ShowHeader.Children.Add(hosts);

        var options = new StudioWrapPanel();
        options.Children.Add(new TextBlock { Text = "節奏", Margin = new Thickness(0, 8, 12, 0),
            FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        options.Children.Add(NumberSetting("間隔（秒）", config.TurnDelaySeconds, 0, 180,
            value => Model.UpdateLiveConfig(settings => settings.TurnDelaySeconds = value)));
        options.Children.Add(NumberSetting("最多（輪）", config.MaxTurns, 1, 120,
            value => Model.UpdateLiveConfig(settings => settings.MaxTurns = value)));
        options.Children.Add(NumberSetting("最長（分）", config.MaxDurationMinutes, 10, 240,
            value => Model.UpdateLiveConfig(settings => settings.MaxDurationMinutes = value)));
        ShowHeader.Children.Add(options);
        if (Model.StageSettings().Performs)
            ShowHeader.Children.Add(new TextBlock
            {
                Text = "舞台已開啟，每句話念完才輪到下一位。聲音與表情在「舞台設定」。",
                Style = (Style)Application.Current.Resources["StudioSubtitle"],
            });
    }

    StackPanel NumberSetting(string label, int value, int minimum, int maximum, Action<int> commit)
    {
        var input = new NumberBox
        {
            Width = 110, Value = value, Minimum = minimum, Maximum = maximum, SmallChange = 1,
            IsEnabled = !Model.LiveActive, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(input, label);
        input.ValueChanged += (_, args) =>
        {
            if (double.IsFinite(args.NewValue)) commit((int)args.NewValue);
        };
        var row = StackRow(new TextBlock { Text = label, FontSize = 12, VerticalAlignment = VerticalAlignment.Center }, input);
        row.Margin = new Thickness(0, 0, 14, 0);
        return row;
    }

    void RenderAudience()
    {
        if (!Model.LiveActive)
        {
            ShowFooter.Children.Add(new TextBlock
            {
                Text = "開播後可以在這裡插話或加入觀眾留言。直播只在 App 開著時進行，每 12 輪產生一次摘要。",
                Style = (Style)Application.Current.Resources["StudioSubtitle"],
            });
            return;
        }
        var row = new Grid { ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition());
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var name = new TextBox { PlaceholderText = "觀眾暱稱", Text = audienceName, Width = 108 };
        name.TextChanged += (_, _) => audienceName = name.Text;
        var input = new TextBox { PlaceholderText = "觀眾留言（1–500 字）", Text = audienceDraft };
        var send = new Button { Content = "送出留言", Style = (Style)Application.Current.Resources["StudioPrimaryButton"],
            IsEnabled = audienceDraft.Trim().Length > 0 };
        input.TextChanged += (_, _) =>
        {
            audienceDraft = input.Text;
            send.IsEnabled = audienceDraft.Trim().Length > 0;
        };
        send.Click += (_, _) =>
        {
            Model.EnqueueLiveAudienceMessage(audienceDraft, audienceName);
            input.Text = "";
        };
        Grid.SetColumn(input, 1);
        Grid.SetColumn(send, 2);
        row.Children.Add(name);
        row.Children.Add(input);
        row.Children.Add(send);
        ShowFooter.Children.Add(row);
        var hostInput = new TextBox { PlaceholderText = "主持人插話（1–500 字）", MaxLength = 500, Text = hostDraft };
        var hostSend = new Button { Content = "主持人插話", IsEnabled = hostDraft.Trim().Length > 0 };
        hostInput.TextChanged += (_, _) =>
        {
            hostDraft = hostInput.Text;
            hostSend.IsEnabled = hostDraft.Trim().Length > 0;
        };
        hostSend.Click += (_, _) =>
        {
            var message = hostDraft;
            hostInput.Text = "";
            Model.EnqueueLiveHostMessage(message);
        };
        var hostRow = new Grid { ColumnSpacing = 8 };
        hostRow.ColumnDefinitions.Add(new ColumnDefinition());
        hostRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(hostSend, 1);
        hostRow.Children.Add(hostInput);
        hostRow.Children.Add(hostSend);
        ShowFooter.Children.Add(hostRow);
    }

    void RenderTranscript()
    {
        var room = Model.LiveRoomSnapshot();
        if (room is null && Model.LiveConfig().RoomID is { } id) room = Model.RoomSnapshot(id);
        var entries = room?.Entries.TakeLast(100).ToArray() ?? [];
        EmptyLive.Visibility = entries.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        var arrivals = liveArrival.Update(room?.Id, entries.Select(entry => entry.Id));
        var atBottom = ShowScroll.ScrollableHeight - ShowScroll.VerticalOffset < 32;
        foreach (var entry in entries)
        {
            if (entry.Speaker == Speaker.System)
            {
                ShowMessages.Children.Add(new Border
                {
                    Style = (Style)Application.Current.Resources["StudioPanel"], Padding = new Thickness(12, 4, 12, 4),
                    CornerRadius = new CornerRadius(13), HorizontalAlignment = HorizontalAlignment.Center,
                    Child = new TextBlock { Text = entry.Body, TextWrapping = TextWrapping.Wrap,
                        Style = (Style)Application.Current.Resources["StudioSubtitle"] },
                });
                continue;
            }
            var author = new Grid();
            author.Children.Add(new TextBlock { Text = entry.DisplayName, FontSize = 12,
                FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
            author.Children.Add(new TextBlock { Text = entry.CreatedAt.ToLocalTime().ToString("t"), FontSize = 11,
                HorizontalAlignment = HorizontalAlignment.Right, Opacity = 0.65 });
            var card = new Border
            {
                Style = (Style)Application.Current.Resources["StudioPanel"], Padding = new Thickness(12, 10, 12, 10),
                Child = new StackPanel { Spacing = 6, Children = { author, RichText.Block(entry.Body) } },
            };
            var row = new Grid { ColumnSpacing = 11 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(34) });
            row.ColumnDefinitions.Add(new ColumnDefinition());
            var color = entry.Agent is { } member ? Model.StudioTint(member, Model.Card(member))
                : (Windows.UI.Color)Application.Current.Resources["StudioWarningColor"];
            var avatar = entry.Agent is { } idOfMember ? (UIElement)AvatarFor(idOfMember, 32)
                : new FontIcon { Glyph = "\uE77B", FontSize = 25, Foreground = new SolidColorBrush(color) };
            row.Children.Add(avatar);
            var accented = new Grid { Children = { card, new Border { Width = 3, CornerRadius = new CornerRadius(2),
                Margin = new Thickness(0, 5, 0, 5), HorizontalAlignment = HorizontalAlignment.Left,
                Background = new SolidColorBrush(color), IsHitTestVisible = false } } };
            Grid.SetColumn(accented, 1);
            row.Children.Add(accented);
            ShowMessages.Children.Add(row);
            if (arrivals.Contains(entry.Id)) StudioMotion.RevealMessage(row);
        }
        if (atBottom && arrivals.Count > 0)
        {
            ShowScroll.UpdateLayout();
            ShowScroll.ChangeView(null, ShowScroll.ScrollableHeight, null, disableAnimation: !StudioMotion.Enabled);
        }
        if (Model.LiveActive)
        {
            stageSubtitleText = new TextBlock { TextWrapping = TextWrapping.Wrap, Opacity = 0.75, FontSize = 12 };
            ShowFooter.Children.Add(stageSubtitleText);
            UpdateStageLines();
        }
    }

    string ScriptDraft(MemberID agent) => scriptDrafts.GetValueOrDefault(agent, "");

    ComboBox Picker(string label, IReadOnlyList<(string Value, string Label)> options, string current,
        Action<string> apply, double width = 260)
    {
        var picker = new ComboBox { Header = label, MinWidth = width, MaxWidth = 420 };
        var index = 0;
        for (var position = 0; position < options.Count; position++)
        {
            picker.Items.Add(options[position].Label);
            if (options[position].Value == current) index = position;
        }
        picker.SelectedIndex = index;
        picker.SelectionChanged += (_, _) =>
        {
            if (picker.SelectedIndex is { } selected && selected >= 0) apply(options[selected].Value);
        };
        return picker;
    }

    static StackPanel StackRow(params UIElement[] items)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        foreach (var item in items) row.Children.Add(item);
        return row;
    }

    StudioAvatar AvatarFor(MemberID agent, double size)
    {
        var card = Model.Card(agent);
        var avatar = new StudioAvatar();
        var (art, crop) = Model.AvatarOrPortrait(card);
        avatar.Set(agent, Model.MemberName(agent), card?.Color, size, art, crop, null, null, false);
        return avatar;
    }

    static UIElement Panel(UIElement content) => new Border
    {
        Child = content,
        Padding = new Thickness(14),
        CornerRadius = new CornerRadius(12),
        Background = (Brush)Application.Current.Resources["StudioSurfaceBrush"],
    };
}
