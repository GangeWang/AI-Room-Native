using Microsoft.UI.Windowing;

namespace AIROOM.Desktop.Shell;

/// <summary>Full screen and back, restoring a maximized window as it was.</summary>
internal sealed class FullScreenToggle(AppWindow window, FullScreenFocus focus)
{
    OverlappedPresenter? previous;
    bool wasMaximized;

    public bool IsOn => window.Presenter.Kind == AppWindowPresenterKind.FullScreen;

    public void Toggle()
    {
        if (window.Presenter is OverlappedPresenter normal)
        {
            focus.Cancel();
            previous = normal;
            wasMaximized = normal.State == OverlappedPresenterState.Maximized;
            window.SetPresenter(AppWindowPresenterKind.FullScreen);
        }
        else if (IsOn && previous is { } back)
        {
            focus.WatchReturn();
            window.SetPresenter(back);
            if (wasMaximized) back.Maximize();
            previous = null;
        }
    }
}
