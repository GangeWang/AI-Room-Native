using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Backend;

/// <summary>WinUI closes the app when a second dialog opens over the first, so they take turns.</summary>
internal static class Dialogs
{
    static readonly SemaphoreSlim Turn = new(1);
    static ContentDialog? open;

    public static async Task<ContentDialogResult> Show(ContentDialog dialog, XamlRoot root, Func<bool>? stillCurrent = null)
    {
        await Turn.WaitAsync();
        try
        {
            // Another question can supersede this one while it waits its turn.
            if (stillCurrent is not null && !stillCurrent()) return ContentDialogResult.None;
            dialog.XamlRoot = root;
            // WinUI writes a title in SemiBold, which smears Chinese.
            if (dialog.Title is string title)
            {
                dialog.Title = new TextBlock { Text = title, Style = (Style)Application.Current.Resources["StudioDialogTitle"] };
                AutomationProperties.SetName(dialog, title);
            }
            if (root.Content is FrameworkElement content) dialog.RequestedTheme = content.ActualTheme;
            open = dialog;
            return await dialog.ShowAsync();
        }
        finally
        {
            open = null;
            Turn.Release();
        }
    }

    /// <summary>Closes the open dialog as if cancelled, for a question that cannot wait its turn.</summary>
    public static void Interrupt() => open?.Hide();

    /// <summary>Asks before something that cannot be taken back. Cancel is the default.</summary>
    public static async Task<bool> Confirm(XamlRoot root, string title, string text, string action, bool isDestructive = true)
    {
        var dialog = new ContentDialog
        {
            Title = title,
            Content = new TextBlock { Text = text, Style = (Style)Application.Current.Resources["StudioBody"], MaxWidth = 440 },
            PrimaryButtonText = action,
            CloseButtonText = T.Of("取消", "Cancel"),
            DefaultButton = isDestructive ? ContentDialogButton.Close : ContentDialogButton.Primary,
        };
        if (isDestructive) dialog.PrimaryButtonStyle = (Style)Application.Current.Resources["StudioDangerButton"];
        return await Show(dialog, root) == ContentDialogResult.Primary;
    }
}
