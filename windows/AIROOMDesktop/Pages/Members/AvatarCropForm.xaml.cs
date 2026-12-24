using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>Chooses the circle an avatar is cut from. The picture itself is never changed.</summary>
internal sealed partial class AvatarCropForm : UserControl
{
    const double Diameter = 230;

    readonly AvatarCrop crop;
    readonly ImageSource picture;
    readonly StudioCropView[] views;
    Face draft, dragStart;
    bool isShowing;

    public AvatarCropForm(AvatarCrop crop, ImageSource picture, MemberCard card)
    {
        InitializeComponent();
        (this.crop, this.picture, draft, dragStart) = (crop, picture, crop.Saved, crop.Saved);
        var color = MemberColors.Of(card.Look);
        var big = new StudioCropView(Diameter, color, isDraggable: true);
        views = [big, new StudioCropView(46, color) { VerticalAlignment = VerticalAlignment.Center }, new StudioCropView(88, color)];
        Big.Content = big;
        Previews.Children.Add(views[1]);
        Previews.Children.Add(views[2]);
        big.Dragged += (x, y) =>
        {
            if (x == 0 && y == 0) dragStart = draft;
            Change(crop.Moved(dragStart, x, y, Diameter));
        };
        WhoText.Text = card.Name.Text;
        AutomationProperties.SetName(big, T.Of("拖曳頭像以調整位置", "Drag avatar to reposition"));
        DragText.Text = T.Of("拖曳圓形預覽來移動圖片", "Drag inside the circle to reposition");
        PreviewText.Text = T.Of("小尺寸與大尺寸即時預覽", "Live previews at sidebar and card sizes");
        ZoomLabel.Text = T.Of("縮放", "Zoom");
        XLabel.Text = T.Of("水平位置（精細調整）", "Horizontal position (fine tune)");
        YLabel.Text = T.Of("垂直位置（精細調整）", "Vertical position (fine tune)");
        AutomationProperties.SetName(ZoomSlider, ZoomLabel.Text);
        AutomationProperties.SetName(XSlider, XLabel.Text);
        AutomationProperties.SetName(YSlider, YLabel.Text);
        Note.Text = T.Of("只儲存裁切參數，不修改原始立繪。按「儲存」後會同步更新所有房間的頭像。",
            "Only crop coordinates are saved; original artwork stays intact. Saving updates avatars across all rooms.");
        isShowing = true;
        (ZoomSlider.Minimum, ZoomSlider.Maximum) = (crop.Least, crop.Most);
        Change(crop.Saved);
    }

    public static async Task Show(XamlRoot root, MemberEditing editing, MemberCard card)
    {
        var (station, look) = (editing.Station, card.Look);
        var avatar = look.Avatar is { } id ? await station.Art.Attachment(id) : null;
        var data = avatar ?? await station.Art.Portrait(look);
        if (data is null || await StudioCropView.Decode(data) is not var (picture, width, height))
        {
            station.Refuse(T.Of("這張圖片打不開，沒辦法調整頭像。", "The picture cannot be opened, so the avatar cannot be adjusted."));
            return;
        }
        var crop = AvatarCrop.Of(data, width, height, card, avatar is not null);
        var form = new AvatarCropForm(crop, picture, card);
        var dialog = new ContentDialog
        {
            Title = T.Of("調整頭像", "Adjust Avatar"), Content = form, DefaultButton = ContentDialogButton.Primary,
            PrimaryButtonText = T.Of("儲存", "Save"), SecondaryButtonText = T.Of("恢復預設位置", "Reset to Default"), CloseButtonText = T.Of("取消", "Cancel"),
        };
        dialog.Resources["ContentDialogMaxWidth"] = 720d;
        dialog.SecondaryButtonClick += (_, args) => { args.Cancel = true; form.Change(crop.Default); };
        if (await Dialogs.Show(dialog, root) != ContentDialogResult.Primary) return;
        // The default is saved as none, so it follows the picture when that is replaced.
        await editing.Do("members.crop", new { agent = card.Id, isAvatar = crop.IsAvatar, face = form.draft == crop.Default ? null : form.draft });
    }

    void Change(Face face)
    {
        draft = face;
        foreach (var view in views) view.Show(picture, crop.Width, crop.Height, draft);
        isShowing = true;
        (ZoomSlider.Value, XSlider.Value, YSlider.Value) = (draft.Zoom, draft.X, draft.Y);
        isShowing = false;
        ZoomText.Text = $"{draft.Zoom:0.0}×";
        PlaceText.Text = $"X {draft.X * 100:0.0}%  ·  Y {draft.Y * 100:0.0}%";
    }

    void OnZoom(object sender, RangeBaseValueChangedEventArgs args) { if (!isShowing) Change(crop.Fit(draft with { Zoom = ZoomSlider.Value })); }
    void OnPlace(object sender, RangeBaseValueChangedEventArgs args) { if (!isShowing) Change(crop.Fit(draft with { X = XSlider.Value, Y = YSlider.Value })); }
}
