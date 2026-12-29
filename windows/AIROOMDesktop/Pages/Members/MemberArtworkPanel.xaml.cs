using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>The member's own pictures, and how the portrait sits in its frame.</summary>
internal sealed partial class MemberArtworkPanel : UserControl
{
    sealed record Framing(string Agent, double Scale, double X, double Y);

    MemberEditing editing = null!;
    Action adjustAvatar = null!;
    DraggedValue<Framing> drag = null!;
    MemberCard card = null!;
    bool isShowing;

    public MemberArtworkPanel() => InitializeComponent();

    public void Attach(MemberEditing editing, Action adjustAvatar)
    {
        (this.editing, this.adjustAvatar) = (editing, adjustAvatar);
        drag = new DraggedValue<Framing>(DispatcherQueue, editing, Save);
        TitleText.Text = T.Of("立繪與頭像", "Portrait & avatar");
        OriginalButton.Content = T.Of("用回原版立繪", "Use the original portrait");
        NoAvatarButton.Content = T.Of("移除頭像", "Remove avatar");
        CropButtonText.Text = T.Of("調整頭像…", "Adjust avatar…");
        NameButton(CropButton, CropButtonText.Text);
        ScaleLabel.Text = T.Of("立繪大小", "Portrait size");
        XLabel.Text = T.Of("左右位置", "Horizontal");
        YLabel.Text = T.Of("上下位置", "Vertical");
        AutomationProperties.SetName(ScaleSlider, ScaleLabel.Text);
        AutomationProperties.SetName(XSlider, XLabel.Text);
        AutomationProperties.SetName(YSlider, YLabel.Text);
        ResetFrameButton.Content = T.Of("立繪位置恢復預設", "Reset portrait framing");
        NoteText.Text = T.Of("圖片會加密複製到 AIROOM 的資料夾，原檔不會被改動。支援 PNG、JPG、WebP，8 MB 以內。沒有單獨頭像時，頭像從立繪裁切。",
            "Pictures are copied, encrypted, into AIROOM's folder; the originals stay untouched. PNG, JPG or WebP up to 8 MB. Without a separate avatar, the avatar is cut from the portrait.");
    }

    public void Show(MemberCard card, MemberFacts facts)
    {
        var isOther = this.card?.Id != card.Id;
        this.card = card;
        Frame.Background = MemberColors.Brush(card.Look, 20);
        Avatar.Set(editing.Station.Art, card.Look, 44, card.IsBusy);
        PortraitButtonText.Text = card.Look.Portrait is null ? T.Of("上傳立繪…", "Upload portrait…") : T.Of("更換立繪…", "Replace portrait…");
        AvatarButtonText.Text = card.Look.Avatar is null ? T.Of("上傳單獨頭像…", "Upload separate avatar…") : T.Of("更換頭像…", "Replace avatar…");
        NameButton(PortraitButton, PortraitButtonText.Text);
        NameButton(AvatarButton, AvatarButtonText.Text);
        OriginalButton.Visibility = When(card.Look.Portrait is not null);
        NoAvatarButton.Visibility = When(card.Look.Avatar is not null);
        ResetFrameButton.Visibility = When(card.IsFramed);
        // A new picture is a file of its own, so it needs the disk. The rest only changes the card.
        PortraitButton.IsEnabled = AvatarButton.IsEnabled = facts.CanStorePictures;
        CropButton.IsEnabled = facts.CanEdit && AvatarCrop.HasPicture(card.Look);
        foreach (Control control in new Control[] { OriginalButton, NoAvatarButton, ResetFrameButton, ScaleSlider, XSlider, YSlider }) control.IsEnabled = facts.CanEdit;
        if (drag.IsPending && !isOther) return;
        isShowing = true;
        (ScaleSlider.Value, XSlider.Value, YSlider.Value) = (card.Look.Scale * 100, card.Look.OffsetX * 100, card.Look.OffsetY * 100);
        isShowing = false;
        Draw();
    }

    /// <summary>A button that holds an icon and words has no name of its own.</summary>
    static void NameButton(Button button, string name)
    {
        AutomationProperties.SetName(button, name);
        ToolTipService.SetToolTip(button, name);
    }

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;

    void Draw()
    {
        Portrait.Set(editing.Station.Art, card.Look with { Scale = ScaleSlider.Value / 100, OffsetX = XSlider.Value / 100, OffsetY = YSlider.Value / 100 });
        ScaleText.Text = $"{ScaleSlider.Value:0}%";
        XText.Text = $"{XSlider.Value:+0;-0;0}%";
        YText.Text = $"{YSlider.Value:+0;-0;0}%";
    }

    void OnFrame(object sender, RangeBaseValueChangedEventArgs args)
    {
        if (isShowing || card is null) return;
        Draw();
        drag.Change(new Framing(card.Id, ScaleSlider.Value / 100, XSlider.Value / 100, YSlider.Value / 100));
    }

    Task<SaveResult> Save(Framing to) => editing.Save("members.frame", new { agent = to.Agent, scale = to.Scale, x = to.X, y = to.Y });

    async void OnResetFrame(object sender, RoutedEventArgs args) => await editing.Do("members.frame", new { agent = card.Id, scale = 1, x = 0, y = 0 });
    void OnCrop(object sender, RoutedEventArgs args) => adjustAvatar();
    void OnPickPortrait(object sender, RoutedEventArgs args) => Pick(isAvatar: false);
    void OnPickAvatar(object sender, RoutedEventArgs args) => Pick(isAvatar: true);

    async void Pick(bool isAvatar)
    {
        var agent = card.Id;
        if (await PickerSelection.Single(() => PictureFile.Pick(XamlRoot), editing.Station.Refuse) is not { } path) return;
        // The host has no picture decoder, so a file that does not open has to be found here.
        if (!await PictureFile.Opens(path))
        {
            editing.Station.Refuse(T.Of("這個檔案打不開，沒有換掉原來的圖片。請選 PNG、JPG 或 WebP。", "This file does not open as a picture, so nothing was changed. Choose a PNG, JPG or WebP."));
            return;
        }
        await editing.Do("members.picture", new { agent, isAvatar, path = path.Replace('\\', '/') });
    }

    async void OnRemovePortrait(object sender, RoutedEventArgs args) => await Remove(isAvatar: false,
        T.Of("用回原版立繪？", "Use the original portrait?"),
        T.Of("上傳的立繪、它的位置和頭像裁切會從人物卡拿掉。你電腦裡的原檔不受影響。", "The uploaded portrait, its framing and the avatar crop leave the card. The original file on your computer stays."),
        T.Of("用回原版立繪", "Use the original portrait"));

    async void OnRemoveAvatar(object sender, RoutedEventArgs args) => await Remove(isAvatar: true,
        T.Of("移除頭像？", "Remove the avatar?"),
        T.Of("上傳的頭像和它的裁切會從人物卡拿掉，頭像改從立繪裁切。你電腦裡的原檔不受影響。", "The uploaded avatar and its crop leave the card, and the avatar is cut from the portrait. The original file on your computer stays."),
        T.Of("移除頭像", "Remove avatar"));

    async Task Remove(bool isAvatar, string title, string text, string action)
    {
        var agent = card.Id;
        if (await Dialogs.Confirm(XamlRoot, title, text, action)) await editing.Do("members.removePicture", new { agent, isAvatar });
    }
}
