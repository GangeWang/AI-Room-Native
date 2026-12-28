using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Controls;

public sealed record ModelOption(string Id, string Title);

/// <summary>What the pickers offer. `DeskModels.Content` in AIROOMHostKit.</summary>
public sealed record ModelOffer(IReadOnlyList<ModelOption> Choices, IReadOnlyList<string> Efforts, string? ProgramDefault, string MemberDefault,
    string MemberEffort, bool IsLoading, bool CanReload);

/// <summary>Model and effort side by side, with a button that asks the program for its list again.
/// An empty choice goes by the member's default, or the program's.</summary>
public sealed partial class ModelBar : UserControl
{
    readonly ComboBox models = new() { Width = 190, IsTextSearchEnabled = true }, efforts = new() { Width = 140 };
    readonly Button reload = new() { Style = (Style)Application.Current.Resources["StudioIconButton"] };
    readonly ProgressRing ring = new() { Width = 14, Height = 14, MinWidth = 14, MinHeight = 14 };
    readonly FontIcon arrow = new() { Glyph = "\uE72C", FontSize = 14 };
    bool isShowing;

    public ModelBar()
    {
        IsTabStop = false;
        reload.Resources["ButtonBorderBrushDisabled"] = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        Content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { models, reload, efforts } };
        models.SelectionChanged += (_, _) => { if (!isShowing && models.SelectedItem is ComboBoxItem { Tag: string id }) ModelChosen?.Invoke(id); };
        efforts.SelectionChanged += (_, _) => { if (!isShowing && efforts.SelectedItem is ComboBoxItem { Tag: string id }) EffortChosen?.Invoke(id); };
        reload.Click += (_, _) => ReloadRequested?.Invoke();
    }

    // Keep the controls alive during resize so their selection is not lost.
    public void SetCompact(bool compact)
    {
        models.Width = compact ? 132 : 190;
        efforts.Width = compact ? 108 : 140;
    }

    public event Action<string>? ModelChosen;
    public event Action<string>? EffortChosen;
    public event Action? ReloadRequested;

    public void Show(ModelOffer offer, string model, string effort)
    {
        isShowing = true;
        List<ModelOption> choices =
        [
            new("", offer.MemberDefault.Length > 0 ? T.Of($"成員預設（{offer.MemberDefault}）", $"Member default ({offer.MemberDefault})")
                : T.Of("預設模型", "Default model") + (offer.ProgramDefault is { } known ? T.Of($"（{known}）", $" ({known})") : "")),
            .. offer.Choices,
        ];
        // A saved model the program no longer lists stays chosen until the owner picks another.
        if (choices.All(choice => choice.Id != model)) choices.Add(new(model, model));
        Fill(models, choices, model);
        List<ModelOption> degrees =
        [
            new("", offer.MemberEffort.Length > 0 ? T.Of($"成員預設（{offer.MemberEffort}）", $"Member default ({offer.MemberEffort})") : T.Of("預設思考", "Default effort")),
            .. offer.Efforts.Select(one => new ModelOption(one, one)),
        ];
        if (degrees.All(choice => choice.Id != effort)) degrees.Add(new(effort, effort));
        Fill(efforts, degrees, effort);
        isShowing = false;
        efforts.IsEnabled = offer.Efforts.Count > 0;
        reload.IsEnabled = !offer.IsLoading;
        reload.Visibility = offer.CanReload ? Visibility.Visible : Visibility.Collapsed;
        reload.Content = offer.IsLoading ? ring : arrow;
        var only = T.Of("只套用在這個話題", "Applies to this topic only");
        Name(models, T.Of("模型", "Model"), only);
        Name(efforts, T.Of("思考程度", "Effort"), only);
        Name(reload, T.Of("重新讀取模型清單", "Reload the model list"),
            T.Of("重新向官方 CLI 讀取模型清單（CLI 更新後會出現新模型）", "Reload the model list from the official CLI (new models appear after a CLI update)"));

        static void Name(FrameworkElement part, string name, string tip)
        {
            AutomationProperties.SetName(part, name);
            ToolTipService.SetToolTip(part, tip);
        }
    }

    /// <summary>An open list is left alone unless it would show something else.</summary>
    static void Fill(ComboBox box, List<ModelOption> choices, string chosen)
    {
        if (!box.Items.Cast<ComboBoxItem>().Select(item => new ModelOption((string)item.Tag, (string)item.Content)).SequenceEqual(choices))
        {
            box.Items.Clear();
            foreach (var choice in choices) box.Items.Add(new ComboBoxItem { Content = choice.Title, Tag = choice.Id });
        }
        box.SelectedIndex = choices.FindIndex(choice => choice.Id == chosen);
    }
}
