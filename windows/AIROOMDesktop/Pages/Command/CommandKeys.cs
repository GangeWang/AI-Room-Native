using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;
using Windows.UI.Core;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>Enter sends and Escape cancels, except while an input method is choosing characters: the Enter
/// that takes a word, and the one that ends the choosing, belong to the input method.</summary>
internal static class CommandKeys
{
    public static void Submits(TextBox box, Action submit)
    {
        var isComposing = false;
        box.TextCompositionStarted += (_, _) => isComposing = true;
        // The same key press may still arrive here after the composition has ended.
        box.TextCompositionEnded += (_, _) => box.DispatcherQueue.TryEnqueue(() => isComposing = false);
        box.PreviewKeyDown += (_, args) =>
        {
            if (isComposing || !IsPlainEnter(args)) return;
            args.Handled = true;
            if (!args.KeyStatus.WasKeyDown) submit();
        };
    }

    /// <summary>For Escape pressed anywhere inside; a list or an input method that is open takes it first.</summary>
    public static void Cancels(UIElement element, Action cancel) => element.KeyDown += (_, args) =>
    {
        if (args.Key != VirtualKey.Escape) return;
        args.Handled = true;
        cancel();
    };

    /// <summary>With Shift it is a new line; with Ctrl or Alt it means something else.</summary>
    public static bool IsPlainEnter(KeyRoutedEventArgs args) => args.Key == VirtualKey.Enter && !IsDown(VirtualKey.Shift) && !IsDown(VirtualKey.Control) && !IsDown(VirtualKey.Menu);

    static bool IsDown(VirtualKey key) => InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);
}
