using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Settings;

/// <summary>The question about an unverified copy, for when the window's dialog is closed and the
/// answer could not be carried out. Nothing is saved until it is answered.</summary>
public sealed partial class RestoreQuestionCard : UserControl
{
    Workstation station = null!;
    HostView? settings, question;
    RestoreQuestion.Decision? displayed;

    public RestoreQuestionCard()
    {
        InitializeComponent();
        Loaded += (_, _) => Follow();
        Unloaded += (_, _) =>
        {
            if (question is not null) question.Changed -= QuestionChanged;
            question = null;
            displayed = null;
        };
    }

    public void Open(Workstation station)
    {
        this.station = station;
        (TitleText.Text, WordsText.Text) = (RestoreQuestion.Title, RestoreQuestion.Text);
        (CancelButton.Content, ReplaceButton.Content) = (T.Of("取消", "Cancel"), RestoreQuestion.Replace);
        if (IsLoaded) Follow();
    }

    void Follow()
    {
        if (station is null || question is not null) return;
        question = station.Host.Open("restoreQuestion");
        question.Changed += QuestionChanged;
        Refresh();
    }

    void QuestionChanged(IReadOnlySet<string> _) => Refresh();

    public void Show(HostView view, Changes changes)
    {
        if (!changes.Any("question", "questionID", "canRestore")) return;
        settings = view;
        Refresh();
    }

    // The settings page and the window's question are separate host views.
    // Disable both choices until they identify the same request.
    void Refresh()
    {
        if (settings is null) return;
        var copy = settings.Value<string>("question");
        var offered = RestoreQuestion.Decision.Read(settings, "question");
        displayed = question is not null && offered == RestoreQuestion.Decision.Read(question, "copy") ? offered : null;
        Visibility = copy is null ? Visibility.Collapsed : Visibility.Visible;
        CopyText.Text = SavedText.Native(copy ?? "");
        CancelButton.IsEnabled = displayed is not null;
        ReplaceButton.IsEnabled = displayed is not null && settings.Value<bool>("canRestore");
        BusyText.Text = displayed is null
            ? T.Of("尚未核對這次復原要求，暫時無法操作。", "Waiting for the host to verify this restore request.")
            : T.Of("有成員正在工作時不能恢復；等工作結束或全部中止後再試。", "Can't restore while members are working; wait or stop everything first.");
        BusyText.Visibility = ReplaceButton.IsEnabled ? Visibility.Collapsed : Visibility.Visible;
    }

    void Answer(bool replace)
    {
        if (!IsLoaded || !IsEnabled || displayed is not { } choice || settings is null ||
            choice != RestoreQuestion.Decision.Read(settings, "question") || (replace && !ReplaceButton.IsEnabled)) return;
        _ = RestoreQuestion.Answer(station, MainWindow.Of(this), choice, replace);
    }

    void OnCancel(object sender, RoutedEventArgs args) => Answer(replace: false);
    void OnReplace(object sender, RoutedEventArgs args) => Answer(replace: true);
}
