using Microsoft.UI.Input;
using Microsoft.UI.Xaml.Controls;
using Windows.System;
using Windows.UI.Core;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>Enter sends a text of more than one line, Shift+Enter starts a new line.</summary>
internal static class EnterKey
{
    public static void Submits(TextBox box, Action submit, Action? cancel = null)
    {
        // The Enter that ends a composition belongs to the input method.
        var isComposing = false;
        box.TextCompositionStarted += (_, _) => isComposing = true;
        box.TextCompositionEnded += (_, _) => isComposing = false;
        box.PreviewKeyDown += (_, args) =>
        {
            if (isComposing) return;
            if (args.Key == VirtualKey.Escape && cancel is not null) { args.Handled = true; cancel(); }
            if (args.Key != VirtualKey.Enter || InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down)) return;
            args.Handled = true;
            submit();
        };
    }
}
