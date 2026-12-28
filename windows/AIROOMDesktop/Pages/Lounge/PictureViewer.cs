using System.Runtime.InteropServices.WindowsRuntime;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage.Streams;

namespace AIROOM.Desktop.Pages.Lounge;

/// <summary>A picture from the room as large as the window allows, to keep, to copy or to have changed.</summary>
internal sealed class PictureViewer
{
    readonly Workstation station;
    readonly RoomPicture picture;
    readonly ContentDialog dialog;
    readonly Border stage = new() { MinHeight = 200, CornerRadius = new CornerRadius(10), Child = new ProgressRing { Width = 28, Height = 28 } };
    readonly Button save, copy, edit;
    byte[]? bytes;
    bool wantsEdit, canSave, loaded;

    public PictureViewer(Workstation station, RoomPicture picture, bool canDraw, bool canSave)
    {
        (this.station, this.picture) = (station, picture);
        save = Tool("\uE74E", T.Of("另存新檔…", "Save As…"), Save);
        copy = Tool("\uE8C8", T.Of("拷貝", "Copy"), Copy);
        edit = Tool("\uE70F", T.Of("以這張修改", "Edit from this"), () => { wantsEdit = true; dialog!.Hide(); });
        save.IsEnabled = copy.IsEnabled = false;
        Allow(canDraw, canSave);
        var content = new StackPanel { Spacing = 12, Width = 680, Children = { stage } };
        if (picture.Prompt is { } prompt)
        {
            // Long descriptions scroll instead of pushing the buttons away.
            var words = new TextBlock { Text = T.Of("Codex 實際使用的描述：", "Prompt Codex used: ") + prompt, Style = (Style)Application.Current.Resources["StudioCaption"], IsTextSelectionEnabled = true };
            content.Children.Add(new ScrollViewer { MaxHeight = 64, Content = words });
        }
        content.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { save, copy, edit } });
        dialog = new ContentDialog { Title = picture.FileName, Content = content, CloseButtonText = T.Of("關閉", "Close"), DefaultButton = ContentDialogButton.Close };
        dialog.Resources["ContentDialogMaxWidth"] = 760d;
        AutomationProperties.SetName(stage, picture.Prompt ?? picture.FileName);
    }

    /// <summary>True when the owner wants another picture made from this one.</summary>
    public async Task<bool> Show(XamlRoot root)
    {
        Load();
        await Dialogs.Show(dialog, root);
        return wantsEdit;
    }

    public void Allow(bool canDraw, bool canSave)
    {
        this.canSave = canSave;
        edit.IsEnabled = canDraw;
        save.IsEnabled = canSave && loaded;
    }

    static Button Tool(string glyph, string text, Action action)
    {
        var button = new Button
        {
            Style = (Style)Application.Current.Resources["StudioButton"],
            Content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { new FontIcon { Glyph = glyph, FontSize = 14 }, new TextBlock { Text = text } } },
        };
        AutomationProperties.SetName(button, text);
        button.Click += (_, _) => action();
        return button;
    }

    async void Load()
    {
        try
        {
            bytes = Convert.FromBase64String(await station.Host.Call<string>("attachment.read", new { id = picture.Id }) ?? "");
            using var stream = await Stream(bytes);
            var source = new BitmapImage();
            await source.SetSourceAsync(stream);
            stage.Child = new Image { Source = source, MaxHeight = 460, Stretch = Stretch.Uniform };
            loaded = copy.IsEnabled = true;
            save.IsEnabled = canSave;
        }
        catch (Exception error) when (error is Client.HostException or FormatException or System.Runtime.InteropServices.COMException)
        {
            Log.Write($"picture 0x{error.HResult:X8}");
            stage.Child = MissingPicture.Words();
        }
    }

    static async Task<InMemoryRandomAccessStream> Stream(byte[] bytes)
    {
        var stream = new InMemoryRandomAccessStream();
        await stream.WriteAsync(bytes.AsBuffer());
        stream.Seek(0);
        return stream;
    }

    async void Save()
    {
        if (!canSave || !loaded) return;
        var extension = picture.MediaType switch { "image/jpeg" => ".jpg", "image/webp" => ".webp", _ => ".png" };
        await NewFile.Save(stage, Path.GetFileNameWithoutExtension(picture.FileName), T.Of("圖片", "Picture"), extension,
            path => station.Do("lounge.savePicture", new { picture = picture.Id, path }));
    }

    async void Copy()
    {
        if (bytes is null) return;
        // The clipboard reads it later, so this stream stays open with the package.
        var package = new DataPackage();
        package.SetBitmap(RandomAccessStreamReference.CreateFromStream(await Stream(bytes)));
        Clipboard.SetContent(package);
    }
}
