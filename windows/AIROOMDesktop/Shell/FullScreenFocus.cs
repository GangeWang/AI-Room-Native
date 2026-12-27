using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Input;

namespace AIROOM.Desktop.Shell;

/// <summary>Leaving full screen can move native focus from the XAML child to
/// its frame after the presenter has already changed. Watch just that handoff.</summary>
internal sealed class FullScreenFocus
{
    readonly nint frame;
    readonly FrameworkElement root;
    readonly SubclassProc callback;
    readonly Microsoft.UI.Dispatching.DispatcherQueueTimer expiry;
    nint child;
    FrameworkElement? element;

    public FullScreenFocus(Window window, FrameworkElement root)
    {
        frame = WinRT.Interop.WindowNative.GetWindowHandle(window);
        this.root = root;
        callback = OnMessage;
        expiry = window.DispatcherQueue.CreateTimer();
        expiry.IsRepeating = false;
        // Expire an unused observation. A timeout never moves focus.
        expiry.Interval = TimeSpan.FromSeconds(3);
        expiry.Tick += (_, _) => Cancel();
        window.Activated += (_, args) =>
        {
            if (args.WindowActivationState == WindowActivationState.Deactivated) Cancel();
        };
        window.Closed += (_, _) => Cancel();
        root.GotFocus += (_, _) =>
        {
            if (element != null && !ReferenceEquals(element, Focused)) Cancel();
        };
    }

    FrameworkElement? Focused => root.IsLoaded
        ? FocusManager.GetFocusedElement(root.XamlRoot) as FrameworkElement : null;

    bool Owns(nint target) => target != 0 && GetForegroundWindow() == frame && GetActiveWindow() == frame
        && IsChild(frame, target) && GetWindowThreadProcessId(target, out var process) == GetCurrentThreadId()
        && process == Environment.ProcessId;

    public void WatchReturn()
    {
        Cancel();
        var target = GetFocus();
        if (!Owns(target) || Focused is not { IsLoaded: true } focused) return;
        if (!SetWindowSubclass(frame, callback, 1, 0)) return;
        child = target;
        element = focused;
        expiry.Start();
    }

    public void Cancel()
    {
        if (child == 0) return;
        child = 0;
        element = null;
        expiry.Stop();
        RemoveWindowSubclass(frame, callback, 1);
    }

    nint OnMessage(nint hwnd, uint message, nuint from, nint data, nuint id, nuint context)
    {
        const uint SetFocusMessage = 7, DestroyFrame = 0x82;
        if (message == DestroyFrame) Cancel();
        if (message != SetFocusMessage || child == 0) return DefSubclassProc(hwnd, message, from, data);

        var target = child;
        var original = element;
        Cancel();
        var result = DefSubclassProc(hwnd, message, from, data);
        // Restore only the original native recipient. Re-focusing a control
        // in XAML could change its selection or reopen a dismissed popup.
        try
        {
            if (hwnd == frame && (nint)from == target && original is { IsLoaded: true }
                && ReferenceEquals(original, Focused) && GetFocus() == frame && Owns(target))
                SetFocus(target);
        }
        catch (COMException)
        {
            // The XAML root can close while its frame processes the message.
        }
        return result;
    }

    delegate nint SubclassProc(nint hwnd, uint message, nuint wParam, nint lParam, nuint id, nuint context);
    [DllImport("comctl32.dll")] static extern bool SetWindowSubclass(nint hwnd, SubclassProc proc, nuint id, nuint context);
    [DllImport("comctl32.dll")] static extern bool RemoveWindowSubclass(nint hwnd, SubclassProc proc, nuint id);
    [DllImport("comctl32.dll")] static extern nint DefSubclassProc(nint hwnd, uint message, nuint wParam, nint lParam);
    [DllImport("user32.dll")] static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] static extern nint GetActiveWindow();
    [DllImport("user32.dll")] static extern nint GetFocus();
    [DllImport("user32.dll")] static extern nint SetFocus(nint target);
    [DllImport("user32.dll")] static extern bool IsChild(nint hwnd, nint child);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(nint hwnd, out uint process);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
}
