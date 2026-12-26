using System.Globalization;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>A member ran out of quota; their work waits until the owner continues or hands it over.</summary>
public sealed partial class QuotaWaitCard : UserControl
{
    readonly ProjectState state;
    readonly Button goOn, check;
    readonly Dictionary<string, Button> others = [];
    string agent = "";

    public QuotaWaitCard(ProjectState state)
    {
        this.state = state;
        InitializeComponent();
        goOn = Button(T.Of("接著做", "Continue"), () => state.Do("resume"));
        check = Button(T.Of("重新查詢額度", "Check quota"), () => state.Do("checkQuota", project => new { project, member = agent }));
        PromiseText.Text = T.Of("不會自動重送。其他成員的任務照常進行。", "Nothing is re-sent by itself. Other members keep working.");
    }

    public void Show(QuotaWait wait, bool isMainAction)
    {
        Icon.Glyph = wait.IsReady ? "\uE930" : "\uE916";
        TitleText.Text = wait.IsReady ? T.Of($"{wait.Name} 的額度應該恢復了", $"{wait.Name}'s quota should be back") : T.Of($"{wait.Name} 的額度用完了", $"{wait.Name} is out of quota");
        // The date as this Windows writes it.
        var at = wait.ResetAt?.ToLocalTime().ToString("g", CultureInfo.CurrentCulture);
        StageText.Text = wait.StoppedAt + (at is not null
            ? T.Of($"預計 {at} 恢復，到時會通知你。", $"Expected back {at}; you'll be notified.")
            : T.Of("官方還沒給恢復時間，可以重新查詢額度。", "No reset time yet; you can check the quota again."));
        MessageText.Text = wait.Message;
        MessageText.Visibility = wait.Message.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        goOn.Style = (Style)Application.Current.Resources[isMainAction ? "StudioPrimaryButton" : "StudioButton"];
        goOn.IsEnabled = state.Project?.CanContinue == true && !state.IsBusy;
        check.IsEnabled = !wait.IsChecking;

        var ids = (state.Project?.Members ?? []).Where(id => id != wait.Agent).ToList();
        if (agent != wait.Agent || !ids.SequenceEqual(others.Keys))
        {
            agent = wait.Agent;
            others.Clear();
            Actions.Children.Clear();
            Actions.Children.Add(goOn);
            foreach (var id in ids)
                Actions.Children.Add(others[id] = Button("", () => state.Do("handOver", project => new { project, from = agent, to = id })));
            Actions.Children.Add(check);
        }
        foreach (var (id, button) in others)
        {
            button.Content = T.Of($"交給 {state.Name(id)} 接手", $"Hand to {state.Name(id)}");
            button.IsEnabled = wait.CanHandOver;
        }
    }

    static Button Button(string label, Func<Task> run)
    {
        var button = new Button { Content = label, Style = (Style)Application.Current.Resources["StudioButton"] };
        button.Click += async (_, _) => await run();
        return button;
    }
}
