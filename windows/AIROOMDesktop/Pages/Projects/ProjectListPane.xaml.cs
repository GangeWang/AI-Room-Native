using System.Collections.ObjectModel;
using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>Every project, deletions that were cut off above them, and the way to a new one and to the older ones.</summary>
public sealed partial class ProjectListPane : UserControl
{
    readonly ObservableCollection<ProjectListRow> rows = [];
    readonly KeyedChildren<InterruptedCard> interrupted;
    readonly ProjectDeletionReview deletion = new();
    Workstation station = null!;
    bool canDelete;

    public ProjectListPane()
    {
        InitializeComponent();
        Rows.ItemsSource = rows;
        interrupted = new KeyedChildren<InterruptedCard>(Interrupted, _ => new InterruptedCard(station));
    }

    public void Open(Workstation station)
    {
        this.station = station;
        Heading.Text = T.Of("專案", "Projects");
        NewText.Text = T.Of("新增專案", "New project");
        AutomationProperties.SetName(NewButton, NewText.Text);
        AutomationProperties.SetName(Rows, Heading.Text);
        OlderButton.Content = T.Of("舊版專案紀錄", "Older projects");
    }

    public void Show(HostView view, Changes changes, Guid? shown)
    {
        canDelete = view.Value<bool>("canDelete");
        NewButton.IsEnabled = view.Value<bool>("canRun");
        OlderButton.Visibility = view.Value<int>("olderCount") > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (changes.Any("projects", "project"))
        {
            var next = view.Entries<ProjectRow>("projects").Select(row =>
            {
                var step = row.HasPendingWrite ? T.Of("寫入待處理", "Write interrupted") : row.Step;
                return new ProjectListRow(row.Id, row.Title, $"{step} · {row.Folder}", row.Id == shown, row.HasPendingWrite);
            }).ToList();
            // Rows keep their place, so the keyboard does too.
            for (var index = 0; index < next.Count; index++)
            {
                if (index >= rows.Count) rows.Add(next[index]);
                else if (rows[index] != next[index]) rows[index] = next[index];
            }
            while (rows.Count > next.Count) rows.RemoveAt(rows.Count - 1);
        }
        if (!changes.Any("interrupted", "deletionProblem", "canDelete")) return;
        var items = view.Entries<InterruptedDeletion>("interrupted").ToDictionary(item => item.Id.ToString());
        interrupted.Show([.. items.Keys], (id, card) => card.Show(items[id], canDelete));

        Interrupted.Margin = new Thickness(4, 0, 4, items.Count > 0 ? 12 : 0);
        if (view.Value<string>("deletionProblem") is { Length: > 0 } problem && problem != told) station.Refuse(told = problem);
    }
    string? told;

    void OnNew(object sender, RoutedEventArgs args) => this.OpenProjects("new");
    void OnOlder(object sender, RoutedEventArgs args) => this.OpenProjects("older");
    void OnOpen(object sender, ItemClickEventArgs args) => this.OpenProject(((ProjectListRow)args.ClickedItem).Id);

    void OnRowKey(object sender, KeyRoutedEventArgs args)
    {
        if (args.Key != VirtualKey.Delete || (args.OriginalSource as ListViewItem)?.Content is not ProjectListRow row || !CanDelete(row)) return;
        args.Handled = true;
        Delete(row);
    }

    void OnMenu(UIElement sender, ContextRequestedEventArgs args)
    {
        var source = args.OriginalSource as FrameworkElement;
        if ((source as ListViewItem)?.Content as ProjectListRow is not { } row && (row = source?.DataContext as ProjectListRow) is null) return;
        var delete = new MenuFlyoutItem { Text = T.Of("刪除專案紀錄", "Delete project record"), Icon = new FontIcon { Glyph = "\uE74D" }, IsEnabled = CanDelete(row) };
        delete.Click += (_, _) => Delete(row);
        var menu = new MenuFlyout { Items = { delete } };
        if (args.TryGetPosition(source, out var place)) menu.ShowAt(source, place); else menu.ShowAt(source);
        args.Handled = true;
    }

    bool CanDelete(ProjectListRow row) => canDelete && !row.HasPendingWrite && rows.Any(current => ReferenceEquals(current, row));

    async void Delete(ProjectListRow row)
    {
        bool Current() => IsLoaded && CanDelete(row);
        var request = new { project = row.Id };
        var deleted = await deletion.Run(Current,
            () => station.Ask<string>("projects.deletionNotice", request),
            message => ConfirmDeletion(row.Title, message, Current),
            () => station.Do("projects.delete", request));
        if (deleted && row.IsShown) this.OpenProjects();
    }

    async Task<bool> ConfirmDeletion(string title, string message, Func<bool> current)
    {
        var text = new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
        var dialog = new ContentDialog
        {
            Title = T.Of($"刪除「{title}」的紀錄？", $"Delete the record of “{title}”?"),
            Content = new ScrollViewer { Content = text, MaxWidth = 440, MaxHeight = 320 },
            PrimaryButtonText = T.Of("刪除", "Delete"),
            PrimaryButtonStyle = (Style)Application.Current.Resources["StudioDangerButton"],
            CloseButtonText = T.Of("取消", "Cancel"),
            DefaultButton = ContentDialogButton.Close
        };
        return await Dialogs.Show(dialog, XamlRoot, current) == ContentDialogResult.Primary;
    }
}

/// <summary>One project in the list, ready to draw.</summary>
public sealed record ProjectListRow(Guid Id, string Title, string Detail, bool IsShown, bool HasPendingWrite = false)
{
    public double Highlight => IsShown ? 0.2 : 0;
    public override string ToString() => IsShown ? T.Of($"{Title}，{Detail}，目前開著", $"{Title}, {Detail}, open now") : $"{Title}，{Detail}";
}
