using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>Asks before something that loses nothing but cannot be taken back either. No button is the
/// default one, so an Enter that was meant for something else answers nothing.</summary>
internal static class CommandQuestion
{
    public static async Task<bool> Ask(XamlRoot root, string title, string text, string action) => await Dialogs.Show(new ContentDialog
    {
        Title = title, Content = new TextBlock { Text = text, Style = CommandLook.Style("StudioBody"), MaxWidth = 440 },
        PrimaryButtonText = action, CloseButtonText = T.Of("取消", "Cancel"), DefaultButton = ContentDialogButton.None,
    }, root) == ContentDialogResult.Primary;
}
