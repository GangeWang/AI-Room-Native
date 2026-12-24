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

    public RestoreQuestionCard() => InitializeComponent();

    public void Open(Workstation station)
    {
        this.station = station;
        (TitleText.Text, WordsText.Text) = (RestoreQuestion.Title, RestoreQuestion.Text);
        (CancelButton.Content, ReplaceButton.Content) = (T.Of("取消", "Cancel"), RestoreQuestion.Replace);
        BusyText.Text = T.Of("有成員正在工作時不能恢復；等工作結束或全部中止後再試。", "Can't restore while members are working; wait or stop everything first.");
    }

    public void Show(HostView view, Changes changes)
    {
        if (!changes.Any("question", "canRestore")) return;
        var (copy, canRestore) = (view.Value<string>("question"), view.Value<bool>("canRestore"));
        Visibility = copy is null ? Visibility.Collapsed : Visibility.Visible;
        CopyText.Text = SavedText.Native(copy ?? "");
        ReplaceButton.IsEnabled = canRestore;
        BusyText.Visibility = canRestore ? Visibility.Collapsed : Visibility.Visible;
    }

    void OnCancel(object sender, RoutedEventArgs args) => _ = RestoreQuestion.Answer(station, MainWindow.Of(this), replace: false);
    void OnReplace(object sender, RoutedEventArgs args) => _ = RestoreQuestion.Answer(station, MainWindow.Of(this), replace: true);
}
