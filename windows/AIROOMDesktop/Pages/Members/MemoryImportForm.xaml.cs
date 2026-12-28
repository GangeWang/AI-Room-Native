using AIROOM.Client;
using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>Memories the member's program keeps on this computer. Its files are read when this opens,
/// and nothing is added before the owner has picked it.</summary>
internal sealed partial class MemoryImportForm : UserControl
{
    readonly Workstation station;
    readonly string agent;
    readonly List<(CheckBox Box, MemoryCandidate Item)> candidates = [];

    public event Action<int>? PickedChanged;

    public MemoryImportForm(Workstation station, string agent)
    {
        InitializeComponent();
        (this.station, this.agent) = (station, agent);
        NoneText.Text = T.Of("這台電腦上沒有找到可以匯入的記憶。", "No importable memory was found on this computer.");
        SourceLabel.Text = T.Of("來源", "Source");
        PickLabel.Text = T.Of("選擇要加入的條目", "Pick entries to add");
    }

    IEnumerable<MemoryCandidate> Picked => candidates.Where(candidate => candidate.Box.IsChecked == true).Select(candidate => candidate.Item);

    public static async Task Show(XamlRoot root, MemberEditing editing, MemberCard card)
    {
        await editing.Flush();
        var station = editing.Station;
        if (await station.Ask<MemorySources>("members.memorySources", new { agent = card.Id }) is not { } found) return;
        var form = new MemoryImportForm(station, card.Id);
        var dialog = new ContentDialog
        {
            Title = T.Of($"匯入 {card.ImportsFrom} 的記憶", $"Import {card.ImportsFrom} memories"), Content = form,
            CloseButtonText = T.Of("取消", "Cancel"), DefaultButton = ContentDialogButton.Primary,
        };
        dialog.Resources["ContentDialogMaxWidth"] = 620d;
        form.PickedChanged += Count;
        Count(0);
        string? words = null;
        dialog.PrimaryButtonClick += async (_, args) =>
        {
            var deferral = args.GetDeferral();
            try { words = await station.Host.Call<string>("members.importMemories", new { agent = card.Id, items = form.Picked.Select(item => new { text = item.Text, origin = item.Origin }) }); }
            catch (HostException error) { args.Cancel = true; form.Problem(Workstation.Words(error)); }
            deferral.Complete();
        };
        form.Offer(found);
        if (await Dialogs.Show(dialog, root) != ContentDialogResult.Primary || words is null) return;
        await Dialogs.Show(new ContentDialog
        {
            Title = T.Of("匯入完成", "Imported"), Content = new TextBlock { Text = words, Style = (Style)Application.Current.Resources["StudioBody"], MaxWidth = 440 },
            CloseButtonText = T.Of("好", "OK"), DefaultButton = ContentDialogButton.Close,
        }, root);

        void Count(int picked)
        {
            dialog.PrimaryButtonText = T.Of($"匯入 {picked} 條", $"Import {picked}");
            dialog.IsPrimaryButtonEnabled = picked > 0;
        }
    }

    internal void Offer(MemorySources found)
    {
        NoteText.Text = found.Note;
        NoneText.Visibility = When(found.Sources.Count == 0);
        SourcePart.Visibility = When(found.Sources.Count > 0);
        foreach (var source in found.Sources)
        {
            var choice = new RadioButton
            {
                GroupName = "source",
                Content = new TextBlock { Text = T.Of($"{source.Label}（{source.Count} 條）", $"{source.Label} ({source.Count})"), Style = (Style)Application.Current.Resources["StudioBody"] },
            };
            choice.Checked += (_, _) => Read(source.Id);
            Sources.Children.Add(choice);
        }
    }

    string? reading;
    async void Read(string source)
    {
        reading = source;
        Offer([]);
        ProblemText.Visibility = Visibility.Collapsed;
        try
        {
            var items = await station.Host.Call<MemoryCandidate[]>("members.memoriesIn", new { agent, source }) ?? [];
            if (reading != source) return;
            Offer(items);
            if (items.Length == 0) Problem(T.Of("這個來源沒有可匯入的條目。", "Nothing to import from this source."));
        }
        catch (HostException error) { if (reading == source) Problem(Workstation.Words(error)); }
    }

    internal void Offer(IReadOnlyList<MemoryCandidate> items)
    {
        candidates.Clear();
        Candidates.Children.Clear();
        PickPart.Visibility = When(items.Count > 0);
        foreach (var item in items)
        {
            var words = new StackPanel
            {
                Children =
                {
                    new TextBlock { Text = item.Text, Style = (Style)Application.Current.Resources["StudioBody"], MaxLines = 6, TextTrimming = TextTrimming.CharacterEllipsis },
                    new TextBlock { Text = item.Label, Style = (Style)Application.Current.Resources["StudioCaption"] },
                },
            };
            var box = new CheckBox { Content = words, VerticalContentAlignment = VerticalAlignment.Top };
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(box, item.Text);
            box.Checked += (_, _) => Tell();
            box.Unchecked += (_, _) => Tell();
            candidates.Add((box, item));
            Candidates.Children.Add(box);
        }
        Tell();
    }

    void Tell()
    {
        var picked = Picked.Count();
        AllButton.Content = picked == candidates.Count ? T.Of("全不選", "None") : T.Of("全選", "All");
        PickedChanged?.Invoke(picked);
    }

    void Problem(string words)
    {
        ProblemText.Text = words;
        ProblemText.Visibility = Visibility.Visible;
    }

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;

    void OnAll(object sender, RoutedEventArgs args)
    {
        var all = Picked.Count() < candidates.Count;
        foreach (var (box, _) in candidates) box.IsChecked = all;
    }
}
