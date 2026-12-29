using System.Runtime.InteropServices.WindowsRuntime;
using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Pages.Settings;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Storage.Streams;

namespace AIROOM.Desktop.Pages.Lounge;

/// <summary>What Codex is to draw, with a few pictures to go by. The dialog stays open until the request is taken.</summary>
public sealed partial class DrawForm : UserControl
{
    sealed record Pick(RoomPicture Picture, string Bytes);

    readonly Workstation station;
    readonly Thumbnails pictures;
    readonly Guid room;
    readonly int limit;
    readonly ContentDialog dialog;
    /// <summary>In order. True for one from the disk, which the host holds until the dialog closes.</summary>
    readonly List<(Guid Id, bool IsPicked)> references = [];
    bool canDraw, isSending;

    public DrawForm(Workstation station, Thumbnails pictures, Guid room, int limit, bool canDraw, string text, RoomPicture? original)
    {
        (this.station, this.pictures, this.room, this.limit, this.canDraw) = (station, pictures, room, limit, canDraw);
        InitializeComponent();
        NoteText.Text = T.Of("只打開 Codex 的圖片工具；不執行命令、不讀寫檔案、不上網搜尋。會用掉 Codex 的額度，失敗不會自動重送。",
            "Only Codex's image tool is on: no commands, files or web search. Uses Codex quota; a failure is never re-sent.");
        var title = T.Of("請 Codex 畫圖", "Ask Codex for a picture");
        AutomationProperties.SetName(RequestBox, title);
        AddText.Text = T.Of("加參考圖…", "Add reference…");
        AutomationProperties.SetName(AddButton, AddText.Text);
        dialog = new ContentDialog
        {
            Title = title, Content = this, PrimaryButtonText = T.Of("請 Codex 畫", "Draw"), CloseButtonText = T.Of("取消", "Cancel"),
            DefaultButton = ContentDialogButton.Primary,
        };
        dialog.Resources["ContentDialogMaxWidth"] = 600d;
        dialog.Opened += (_, _) => { RequestBox.Focus(FocusState.Programmatic); RequestBox.Select(RequestBox.Text.Length, 0); };
        dialog.PrimaryButtonClick += OnDraw;
        RequestBox.Text = text;
        if (original is not null) Add(original, pictures.Of(original.Id), isPicked: false);
        ShowState();
    }

    public async Task Ask(XamlRoot root)
    {
        await Dialogs.Show(dialog, root);
        station.Quietly("lounge.dropReferences");
    }

    /// <summary>Someone in the room began or stopped talking while the form was open.</summary>
    public void Allow(bool canDraw)
    {
        this.canDraw = canDraw;
        ShowState();
    }

    void ShowState()
    {
        dialog.IsPrimaryButtonEnabled = canDraw && !isSending && !string.IsNullOrWhiteSpace(RequestBox.Text);
        AddButton.IsEnabled = canDraw && !isSending && references.Count < limit;
        References.Visibility = references.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    void Say(string? words)
    {
        Problem.Text = words ?? "";
        Problem.Visibility = words is null ? Visibility.Collapsed : Visibility.Visible;
    }

    void OnTyped(object sender, TextChangedEventArgs args) => ShowState();

    async void OnDraw(ContentDialog sender, ContentDialogButtonClickEventArgs args)
    {
        var deferral = args.GetDeferral();
        isSending = true;
        ShowState();
        var text = RequestBox.Text.Replace("\r\n", "\n").Replace('\r', '\n');
        var (problem, _) = await station.Try("lounge.draw", new { room, text, references = references.Select(one => one.Id) });
        isSending = false;
        args.Cancel = problem is not null;
        Say(problem);
        ShowState();
        deferral.Complete();
    }

    async void OnAdd(object sender, RoutedEventArgs args)
    {
        Say(null);
        foreach (var file in (await SystemFiles.PickFiles(XamlRoot, Say, ".png", ".jpg", ".jpeg", ".webp")).Take(limit - references.Count))
        {
            try
            {
                if (await station.Host.Call<Pick>("lounge.pickReference", new { file = SystemFiles.ToHost(file) }) is { } pick)
                    Add(pick.Picture, Decode(Convert.FromBase64String(pick.Bytes)), isPicked: true);
            }
            catch (HostException error) { Say(Workstation.Words(error)); }
        }
        ShowState();
    }

    void Add(RoomPicture picture, Task<ImageSource?> source, bool isPicked)
    {
        references.Add((picture.Id, isPicked));
        ReferenceTile tile = null!;
        tile = new ReferenceTile(picture, source, () =>
        {
            references.RemoveAll(one => one.Id == picture.Id);
            References.Children.Remove(tile);
            if (isPicked) _ = station.Try("lounge.dropReference", new { picture = picture.Id });
            ShowState();
        });
        References.Children.Add(tile);
    }

    static async Task<ImageSource?> Decode(byte[] bytes)
    {
        try
        {
            using var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(bytes.AsBuffer());
            stream.Seek(0);
            var picture = new BitmapImage { DecodePixelHeight = 180 };
            await picture.SetSourceAsync(stream);
            return picture;
        }
        catch (System.Runtime.InteropServices.COMException error) { Log.Write($"reference 0x{error.HResult:X8}"); return null; }
    }
}

/// <summary>A picture to go by, small, with a button that takes it out again.</summary>
public sealed partial class ReferenceTile : UserControl
{
    public ReferenceTile(RoomPicture picture, Task<ImageSource?> source, Action remove)
    {
        IsTabStop = false;
        (Width, Height) = (72, 72);
        var face = new Border { CornerRadius = new CornerRadius(10), Child = new ProgressRing { Width = 20, Height = 20, MinWidth = 20, MinHeight = 20 } };
        var button = new Button
        {
            Style = (Style)Application.Current.Resources["StudioIconButton"], Content = new FontIcon { Glyph = "\uE711", FontSize = 9 }, Width = 22, Height = 22, MinHeight = 0,
            CornerRadius = new CornerRadius(11), Margin = new Thickness(0, 4, 4, 0), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
        };
        var label = T.Of($"移除「{picture.FileName}」", $"Remove “{picture.FileName}”");
        AutomationProperties.SetName(button, label);
        ToolTipService.SetToolTip(button, label);
        button.Click += (_, _) => remove();
        Content = new Grid { Children = { face, button } };
        ToolTipService.SetToolTip(face, picture.FileName);
        // Over a picture the button needs a face of its own.
        Loaded += (_, _) => button.Background = StudioTheme.Brush(this, "StudioSurfaceBrush");
        Show();

        async void Show()
        {
            if (await source is { } made) (face.Child, face.Background) = (null, new ImageBrush { ImageSource = made, Stretch = Stretch.UniformToFill });
            else face.Child = new FontIcon { Glyph = "\uE91B", FontSize = 20 };
        }
    }
}
