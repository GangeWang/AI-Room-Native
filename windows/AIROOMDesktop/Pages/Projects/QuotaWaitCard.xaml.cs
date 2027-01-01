using System.Globalization;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>A member ran out of quota; their work waits until the owner continues or hands it over.</summary>
public sealed partial class QuotaWaitCard : UserControl
{
    readonly ProjectState state;
    readonly Button goOn, check;
    readonly Dictionary<QuotaWait.Assignment, Button> others = [];
    string agent = "";
    Guid? displayedProject;
    WritingOffer? writing;
    Button? delegateButton;

    public QuotaWaitCard(ProjectState state)
    {
        this.state = state;
        InitializeComponent();
        goOn = Button(T.Of("接著做", "Continue"), () => RoundReopeningDialog.Resume(state, XamlRoot));
        check = Button(T.Of("重新查詢額度", "Check quota"), () => state.Do("checkQuota", project => new { project, member = agent }));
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

        var offer = wait.Writing;
        PromiseText.Text = offer switch
        {
            { Candidates.Count: 0 } => T.Of("目前沒有人可代寫。額度恢復後，請按「接著做」。", "No writer is available. Continue after quota resets."),
            not null => T.Of("只代寫這一次，負責人和裁定權不變。", "This assignment is for one document. The lead still handles rulings."),
            null => T.Of("不會自動重送。其他成員的任務照常進行。", "Nothing is re-sent by itself. Other members keep working.")
        };

        var assignments = wait.Assignments(state.Project?.Id);
        if (agent != wait.Agent || displayedProject != state.Project?.Id || !SameOffer(offer) ||
            !assignments.SequenceEqual(others.Keys))
        {
            agent = wait.Agent;
            others.Clear();
            Actions.Children.Clear();
            Actions.Children.Add(goOn);
            displayedProject = state.Project?.Id;
            writing = offer;
            delegateButton = null;
            foreach (var assignment in assignments)
                Actions.Children.Add(others[assignment] = Button("", () => HandOver(assignment)));
            if (offer is { Candidates.Count: > 0 } && displayedProject is Guid project)
            {
                delegateButton = WriterButton(project, wait.Agent, offer);
                Actions.Children.Add(delegateButton);
            }
            Actions.Children.Add(check);
        }
        if (delegateButton is not null) delegateButton.IsEnabled = state.CanRun && !state.IsBusy;
        foreach (var (assignment, button) in others)
        {
            var name = state.Name(assignment.To);
            button.Content = T.Of($"交給 {name} 接手", $"Hand to {name}");
            button.IsEnabled = state.CanRun;
        }
    }

    async Task HandOver(QuotaWait.Assignment shown)
    {
        var current = state.Waits.FirstOrDefault(wait => wait.Agent == shown.From);
        if (!state.HasCurrentView || !state.CanRun || current?.Assignments(state.Project?.Id).Contains(shown) != true)
        {
            state.Station.Refuse(T.Of("接手條件已改變，請重新確認任務和接手人選。", "The handoff options have changed. Check the tasks and choose again."));
            return;
        }
        await state.Station.Do("projects.handOver", shown);
    }

    bool SameOffer(WritingOffer? next) => writing is null ? next is null :
        next is not null && writing.Wait == next.Wait && writing.Round == next.Round && writing.Step == next.Step &&
        writing.Kind == next.Kind && writing.Candidates.SequenceEqual(next.Candidates);

    Button WriterButton(Guid project, string from, WritingOffer shown)
    {
        // A flyout may still be open when the host publishes a new wait or the owner navigates.
        async Task Choose(string to)
        {
            if (!state.HasCurrentView || state.Project?.Id != project || state.IsBusy || !state.CanRun || !SameOffer(shown)) return;
            await state.Station.Do("projects.delegateWriting", new
            {
                project, from, to, wait = shown.Wait, round = shown.Round, step = shown.Step, kind = shown.Kind
            });
        }
        var report = shown.Kind == "round";
        if (shown.Candidates.Count == 1)
        {
            string id = shown.Candidates[0], name = state.Name(id);
            return Button(report
                ? T.Of($"請 {name} 代寫本輪報告", $"Ask {name} for the round report")
                : T.Of($"請 {name} 代寫總結", $"Ask {name} for the summary"), () => Choose(id));
        }
        var menu = new MenuFlyout();
        foreach (var id in shown.Candidates)
        {
            var item = new MenuFlyoutItem { Text = state.Name(id) };
            item.Click += async (_, _) => await Choose(id);
            menu.Items.Add(item);
        }
        return new Button
        {
            Content = report ? T.Of("請成員代寫本輪報告", "Delegate round report") : T.Of("請成員代寫總結", "Delegate summary"),
            Style = (Style)Application.Current.Resources["StudioButton"], Flyout = menu
        };
    }

    static Button Button(string label, Func<Task> run)
    {
        var button = new Button { Content = label, Style = (Style)Application.Current.Resources["StudioButton"] };
        button.Click += async (_, _) => await run();
        return button;
    }
}
