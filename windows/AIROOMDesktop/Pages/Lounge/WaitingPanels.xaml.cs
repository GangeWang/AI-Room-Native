using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Lounge;

/// <summary>What waits for the owner above the editor: questions from members, and raised hands to choose from.</summary>
public sealed partial class WaitingPanels : UserControl
{
    readonly KeyedChildren<WaitingRow> questions, hands;

    public WaitingPanels()
    {
        InitializeComponent();
        questions = new KeyedChildren<WaitingRow>(QuestionRows, id => new WaitingRow(() => Answer?.Invoke(Guid.Parse(id)), () => Skip?.Invoke(Guid.Parse(id))));
        hands = new KeyedChildren<WaitingRow>(HandRows, id => new WaitingRow(() => Pick?.Invoke(id), null));
    }

    public event Action<Guid>? Answer;
    public event Action<Guid>? Skip;
    /// <summary>The member who may add something; null for nobody.</summary>
    public event Action<string?>? Pick;

    void OnNobody(object sender, RoutedEventArgs args) => Pick?.Invoke(null);

    public void Show(ArtStore art, LoungeState state, IReadOnlyList<LoungeQuestion> asked, IReadOnlyList<LoungeHand> raised, Guid? answering)
    {
        Questions.Visibility = When(asked.Count > 0);
        questions.Show([.. asked.Select(question => question.Id.ToString())], (id, row) =>
        {
            var question = asked.First(one => one.Id.ToString() == id);
            row.Show(art, state.Member(question.Agent)?.Look, T.Of("問你：", "asks: ") + question.Text, "", 
                answering == question.Id ? T.Of("回答中", "Answering") : T.Of("回答", "Answer"), T.Of("略過", "Skip"), $"{question.Name}：{question.Text}");
            row.IsEnabled = state.CanEdit;
        });
        Hands.Visibility = When(raised.Count > 0);
        hands.Show([.. raised.Select(hand => hand.Agent)], (id, row) =>
        {
            var hand = raised.First(one => one.Agent == id);
            var look = state.Member(id)?.Look;
            row.Show(art, look, hand.Want == 0 ? T.Of("沒有補充", "No addition") : string.Concat(Enumerable.Repeat("✋", hand.Want)), hand.Why,
                hand.CanAdd ? T.Of("請他補充", "Let them add") : null, null, look?.Name ?? id);
            row.IsEnabled = state.CanSave && !state.IsRunning;
        });
        NobodyButton.Content = T.Of("不用了，等我說話", "No one, back to me");
        NobodyButton.Visibility = When(state.Room is { Phase: "awaitingHost" });
        NobodyButton.IsEnabled = state.CanSave && !state.IsRunning;
    }

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;
}

/// <summary>A face, what they want and up to two buttons.</summary>
public sealed partial class WaitingRow : UserControl
{
    readonly StudioAvatar face = new() { VerticalAlignment = VerticalAlignment.Center };
    readonly TextBlock words = Caption("StudioInkBrush"), why = Caption(null);
    readonly Button first = Small(), second = Small();
    MemberLook? shown;

    public WaitingRow(Action onFirst, Action? onSecond)
    {
        IsTabStop = false;
        words.MaxLines = 2;
        why.MaxLines = 1;
        first.Click += (_, _) => onFirst();
        second.Click += (_, _) => onSecond?.Invoke();
        Grid.SetColumn(words, 1);
        Grid.SetColumn(why, 2);
        Grid.SetColumn(first, 3);
        Grid.SetColumn(second, 4);
        Content = new Grid
        {
            ColumnSpacing = 8, MinHeight = 26,
            ColumnDefinitions = { Auto(), new() { Width = GridLength.Auto }, new(), Auto(), Auto() },
            Children = { face, words, why, first, second },
        };

        static ColumnDefinition Auto() => new() { Width = GridLength.Auto };
    }

    static TextBlock Caption(string? brush)
    {
        var block = (TextBlock)Microsoft.UI.Xaml.Markup.XamlReader.Load($$"""
            <TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Style="{StaticResource StudioCaption}" VerticalAlignment="Center"
                TextTrimming="CharacterEllipsis" {{(brush is null ? "" : $"Foreground=\"{{ThemeResource {brush}}}\"")}} />
            """);
        return block;
    }

    static Button Small() => new() { Style = (Style)Application.Current.Resources["StudioSmallButton"], VerticalAlignment = VerticalAlignment.Center };

    /// <summary>Long words take the room that is left; short ones leave it to the reason beside them.</summary>
    public void Show(ArtStore art, MemberLook? look, string text, string reason, string? firstLabel, string? secondLabel, string about)
    {
        if (look is not null && look != shown) face.Set(art, look, 20);
        shown = look;
        (words.Text, why.Text) = (text, reason);
        ((Grid)Content).ColumnDefinitions[1].Width = reason.Length > 0 ? GridLength.Auto : new GridLength(1, GridUnitType.Star);
        ((Grid)Content).ColumnDefinitions[2].Width = reason.Length > 0 ? new GridLength(1, GridUnitType.Star) : GridLength.Auto;
        ToolTipService.SetToolTip(words, text);
        ToolTipService.SetToolTip(why, reason.Length > 0 ? reason : null);
        Label(first, firstLabel);
        Label(second, secondLabel);

        void Label(Button button, string? label)
        {
            button.Visibility = label is null ? Visibility.Collapsed : Visibility.Visible;
            button.Content = label;
            AutomationProperties.SetName(button, $"{label}：{about}");
        }
    }
}
