using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>The author does not agree with the review. The owner rules on every single point before anything is sent.</summary>
public sealed partial class DisputeCard : UserControl
{
    readonly ProjectState state;
    readonly Dictionary<string, string> verdicts = [];
    DisputedTask? shown;

    public DisputeCard(ProjectState state)
    {
        this.state = state;
        InitializeComponent();
        AuthorButton.Content = T.Of("支持全部異議", "Side with the author on all");
        ReviewButton.Content = T.Of("維持全部複核意見", "Uphold all");
        SubmitButton.Content = T.Of("提交逐條裁定", "Submit rulings");
    }

    public void Show(DisputedTask task, bool isMainAction)
    {
        SubmitButton.Style = (Style)Application.Current.Resources[isMainAction ? "StudioPrimaryButton" : "StudioButton"];
        IsEnabled = state.CanRun;
        if (shown is not null && task with { Points = shown.Points } == shown && task.Points.SequenceEqual(shown.Points)) return;
        var hasNewPoints = shown is null || !task.Points.SequenceEqual(shown.Points);
        shown = task;
        TitleText.Text = task.Ruling is { } lead
            ? T.Of($"「{task.Title}」的複核異議由負責人 {lead} 裁定中……", $"{lead} is ruling on {task.Title}")
            : T.Of($"「{task.Title}」：{task.Author} 對複核意見有異議，等你裁定", $"{task.Title}: {task.Author} disputes the review");
        Ruling.Visibility = task.Ruling is null ? Visibility.Visible : Visibility.Collapsed;
        RuleText.Text = T.Of($"支持作者：這條不用改，並返還一次退回次數（每項任務最多 {state.MaxWaivers} 次，已用 {task.Waivers} 次）。維持複核：作者必須修正，不能再提異議。",
            $"Side with the author: no change needed, one return refunded (at most {state.MaxWaivers} per task). Uphold: the author must fix it.");
        ReportText.Visibility = task.HasReport ? Visibility.Visible : Visibility.Collapsed;
        if (task.HasReport) ReportText.Show(T.Of("作者這次的說明", "Author's report"), task.Task, () => state.Ask<string>("report", project => new { project, task = task.Task }));
        if (!hasNewPoints) return;
        verdicts.Clear();
        Points.Children.Clear();
        foreach (var point in task.Points) Points.Children.Add(Row(task, point));
        Allow();
    }

    Border Row(DisputedTask task, DisputedPoint point)
    {
        var words = new StackPanel { Spacing = 4 };
        if (point.Request.Length > 0)
        {
            var place = point.Location.Length > 0 ? point.Location + T.Of("：", ": ") : "";
            words.Children.Add(ProjectTexts.Of("StudioBody", $"{task.Reviewer ?? T.Of("複核者", "Reviewer")}{T.Of("：", ": ")}{place}{point.Request}"));
        }
        words.Children.Add(ProjectTexts.Of("StudioSubtitle", T.Of("作者異議：", "Author: ") + point.Reason));
        if (point.LeadNote is { Length: > 0 } note) words.Children.Add(ProjectTexts.Caption(note));
        var choice = new RadioButtons { MaxColumns = 2, Margin = new Thickness(0, -8, 0, -4), ItemsSource = new[] { T.Of("支持作者", "Author"), T.Of("維持複核", "Review") } };
        AutomationProperties.SetName(choice, T.Of("你的裁定：", "Your ruling: ") + (point.Request.Length > 0 ? point.Request : point.Reason));
        choice.SelectionChanged += (_, _) =>
        {
            if (choice.SelectedIndex < 0) return;
            verdicts[point.Id] = choice.SelectedIndex == 0 ? "author" : "review";
            Allow();
        };
        words.Children.Add(choice);
        return new Border { Style = (Style)Application.Current.Resources["StudioWell"], Child = words };
    }

    void Allow() => SubmitButton.IsEnabled = shown is not null && shown.Points.All(point => verdicts.ContainsKey(point.Id));

    void OnSubmit(object sender, RoutedEventArgs args) => Rule(new Dictionary<string, string>(verdicts));
    void OnAuthor(object sender, RoutedEventArgs args) => Rule("author");
    void OnReview(object sender, RoutedEventArgs args) => Rule("review");
    void Rule(string verdict) { if (shown is not null) Rule(shown.Points.ToDictionary(point => point.Id, _ => verdict)); }

    async void Rule(Dictionary<string, string> verdicts)
    {
        if (shown is { } task) await state.Do("rule", project => new { project, task = task.Task, verdicts });
    }
}
