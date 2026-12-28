using AIROOM.Client;
using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;

namespace AIROOM.Desktop.Pages;

/// <summary>What a page is opened with: the connection, and which member, project and so on.</summary>
public sealed record PageTarget(Workstation Station, string Key = "", string Detail = "");

/// <summary>
/// A page that shows one of the host's views. It opens the view when the owner comes and closes it
/// when they leave. Override <see cref="ViewName"/> and <see cref="Show"/>; Show gets the names of
/// the parts that changed and reads them from <see cref="View"/>. A page keeps what the owner is
/// typing itself: the host may be restarted at any time.
/// </summary>
public class HostPage : Page
{
    protected Workstation Station { get; private set; } = null!;
    protected HostView View { get; private set; } = null!;
    protected PageTarget Target { get; private set; } = null!;
    protected virtual string ViewName => throw new NotSupportedException();

    protected override void OnNavigatedTo(NavigationEventArgs args)
    {
        base.OnNavigatedTo(args);
        Target = (PageTarget)args.Parameter;
        Station = Target.Station;
        View = Station.Host.Open(ViewName, Target.Key);
        View.Changed += OnChanged;
        Opened();
        if (View.IsCurrent) Show(new Changes(null));
    }

    protected override void OnNavigatedFrom(NavigationEventArgs args)
    {
        base.OnNavigatedFrom(args);
        View.Changed -= OnChanged;
        Left();
        Station.Host.Close(View);
    }

    void OnChanged(IReadOnlySet<string> parts)
    {
        // While the host is being restarted the page keeps what it shows, but takes no input.
        IsEnabled = View.IsCurrent;
        if (View.IsCurrent && !View.IsGone) Show(new Changes(parts));
    }

    /// <summary>Once, before the first <see cref="Show"/>.</summary>
    protected virtual void Opened() { }

    internal bool IsShowing(string name, string key) =>
        IsLoaded && View is { IsCurrent: true, IsGone: false } && View.Name == name && View.Key == key;

    protected virtual void Show(Changes changes) { }
    protected virtual void Left() { }
    /// <summary>Sends what the owner typed a moment ago and the page has not sent yet. Called before the window closes.</summary>
    internal virtual Task Flush() => Task.CompletedTask;

    protected static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;
}

/// <summary>Which parts of a view changed; all of them when a page is opened.</summary>
public readonly struct Changes(IReadOnlySet<string>? parts)
{
    public bool Any(params ReadOnlySpan<string> names)
    {
        if (parts is null) return true;
        foreach (var name in names) if (parts.Contains(name)) return true;
        return false;
    }
}
