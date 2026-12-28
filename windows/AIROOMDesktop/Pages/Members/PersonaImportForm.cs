using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>A program's instruction file is not always a persona: show it whole before it replaces anything.</summary>
internal static class PersonaImportForm
{
    public static async Task<bool> Show(XamlRoot root, FoundPersona found, int limit)
    {
        var dialog = new ContentDialog
        {
            Title = T.Of("匯入前先看看", "Check before importing"),
            Content = Content(found, limit),
            PrimaryButtonText = T.Of("用這段作為人設", "Use as persona"),
            CloseButtonText = T.Of("不匯入", "Don't import"),
            DefaultButton = ContentDialogButton.Primary,
        };
        dialog.Resources["ContentDialogMaxWidth"] = 660d;
        return await Dialogs.Show(dialog, root) == ContentDialogResult.Primary;
    }

    internal static StackPanel Content(FoundPersona found, int limit)
    {
        var mono = new FontFamily("Consolas, Microsoft JhengHei UI");
        var warning = T.Of("確認這是一段人設（身分、語氣、稱呼）。如果是工作規則或工具說明就不要匯入，否則成員可能照著去做。匯入會取代目前的人設。",
            "Make sure this is a persona (identity, voice, how to address you). Don't import work rules or tool instructions, or the member may follow them. Importing replaces the current persona.");
        if (found.Truncated) warning += T.Of($"檔案較長，只保留前 {limit} 字。", $" The file is long; only the first {limit} characters are kept.");
        return new StackPanel
        {
            Spacing = 12, Width = 560,
            Children =
            {
                new TextBlock { Text = found.Path.Replace('/', '\\'), Style = Look("StudioCaption"), FontFamily = mono, IsTextSelectionEnabled = true },
                new TextBlock { Text = warning, Style = Look("StudioBody") },
                new Border
                {
                    Style = (Style)Application.Current.Resources["StudioWell"], Height = 280, Padding = new Thickness(0),
                    Child = new ScrollViewer
                    {
                        Padding = new Thickness(12, 10, 12, 10),
                        // Reachable by Tab, so a long file can be read with the keyboard.
                        IsTabStop = true,
                        Content = new TextBlock { Text = found.Text, Style = Look("StudioBody"), FontFamily = mono, IsTextSelectionEnabled = true },
                    },
                },
            },
        };
    }

    static Style Look(string key) => (Style)Application.Current.Resources[key];
}
