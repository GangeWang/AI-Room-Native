using System.Runtime.InteropServices.WindowsRuntime;
using AIROOM.Desktop;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Pages;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace AIROOM.Pictures;

/// <summary>
/// AIROOMPictures &lt;samples folder&gt; &lt;output folder&gt; [part of a name]...
///
/// Draws every sample in the light and the dark theme at 1240 x 830. Mica and the caption buttons
/// cannot be captured. Problems are in log.txt; the exit code is 1 when a page failed.
/// </summary>
internal static class Program
{
    // Optional sizes for narrow-window and tall settings-page checks. The
    // default remains stable for existing review images.
    static readonly int Width = Dimension("AIROOM_PICTURE_WIDTH", 1240, 600, 4096);
    static readonly int Height = Dimension("AIROOM_PICTURE_HEIGHT", 830, 460, 4096);
    static int Dimension(string name, int fallback, int min, int max) =>
        int.TryParse(Environment.GetEnvironmentVariable(name), out var value) ? Math.Clamp(value, min, max) : fallback;
    static readonly string[] Themes = ["light", "dark"];
    /// <summary>Portraits are decoded in the background after a page has loaded.</summary>
    static readonly TimeSpan Settle = TimeSpan.FromMilliseconds(1100);

    [STAThread]
    static int Main(string[] args)
    {
        if (args.Length < 2) return 2;
        var output = Directory.CreateDirectory(args[1]).FullName;
        Log.File = Path.Combine(output, "log.txt");
        if (!PictureBatches.IsWorker(args)) File.Delete(Log.File);
        string[] files;
        try
        {
            files = PictureBatches.SelectFiles(args);
            if (PictureBatches.Run(args, files) is int result) return result;
        }
        catch (Exception error) { Log.Write($"FAIL {error}"); return 1; }
        var failures = 0;
        WinRT.ComWrappersSupport.InitializeComWrappers();
        Application.Start(_ =>
        {
            var queue = DispatcherQueue.GetForCurrentThread();
            SynchronizationContext.SetSynchronizationContext(new DispatcherQueueSynchronizationContext(queue));
            var app = new App();
            app.UnhandledException += (_, error) => { Log.Write($"FAIL {error.Exception}"); failures++; error.Handled = true; };
            queue.TryEnqueue(async () =>
            {
                try
                {
                    var stage = new Canvas();
                    var window = new Window { Content = stage };
                    foreach (var file in files)
                    {
                        var sample = Sample.Read(file);
                        sample.RequireInitialViews();
                        foreach (var theme in Themes) await Draw(sample, theme, stage, queue, output);
                    }
                    using var worker = System.Diagnostics.Process.GetCurrentProcess();
                    Log.Write($"Rendered {files.Length} samples, peak working set {worker.PeakWorkingSet64} bytes.");
                    GC.KeepAlive(window);
                }
                catch (Exception error) { Log.Write($"FAIL {error}"); failures++; }
                // The hidden staging window would otherwise keep the program alive.
                Environment.Exit(failures == 0 ? 0 : 1);
            });
        });
        return failures == 0 ? 0 : 1;
    }

    // A run can open an English sample followed by a Chinese one in the same process.
    // Check the first frame's actual shell labels against that sample's host snapshot.
    static void CheckShellLanguage(FrameworkElement root, Workstation station, string name, string theme)
    {
        var english = station.Shell.Value<string>("language") == "en";
        var hint = root.ActualWidth < 820
            ? (english ? "Go to (Ctrl+K)" : "快速導覽（Ctrl+K）")
            : (english ? "Go to a page, member or project (Ctrl+K)" : "前往頁面、成員或專案（Ctrl+K）");
        if (!station.IsOpen || root.FindName("QuickNavigationBox") is not AutoSuggestBox search ||
            root.FindName("MoreButton") is not Button more ||
            search.PlaceholderText != hint ||
            AutomationProperties.GetName(search) != (english ? "Quick navigation" : "快速導覽") ||
            AutomationProperties.GetName(more) != (english ? "More" : "更多"))
            throw new InvalidOperationException($"Wrong shell language or missing controls in {name} ({theme}).");
    }

    static async Task Draw(Sample sample, string theme, Canvas stage, DispatcherQueue queue, string output)
    {
        var station = new Workstation(() => new SampleHost(sample), @"C:\sample", action => queue.TryEnqueue(() => action()));
        var preferences = new Preferences(Path.Combine(output, "no-preferences")) { Theme = theme };
        var window = new MainWindow(station, preferences);
        try
        {
            await Render(window, station, sample, theme, stage, output);
        }
        finally
        {
            // Each sample owns a native frame, a client and two in-memory pipes.
            // Detaching the rendered content alone keeps those alive for the run.
            stage.Children.Clear();
            try { await station.Host.Quit(force: true); }
            finally { window.Close(); }
        }
    }

    static async Task Render(MainWindow window, Workstation station, Sample sample, string theme, Canvas stage, string output)
    {
        // The window itself is never shown; its content is drawn on a stage of its own.
        var content = (FrameworkElement)window.Content;
        window.Content = null;
        (content.Width, content.Height) = (Width, Height);
        stage.Children.Add(content);
        stage.UpdateLayout();
        // Mica is drawn behind the window and is absent from RenderTargetBitmap.
        // Use the chosen theme's sidebar color behind the transparent shell here.
        if (content is Panel root && root.Background is null)
            root.Background = StudioTheme.Brush(content, "StudioSidebarBrush");
        station.Host.Start();
        for (var wait = 0; !station.IsOpen && wait < 200; wait++) await Task.Delay(10);
        if (!station.IsOpen) throw new InvalidOperationException($"Shell did not open for {sample.Name}.");
        SidebarTarget place = sample.Route switch
        {
            "desk" => new SidebarTarget.Member(sample.Key),
            "projects" when Guid.TryParse(sample.Key, out var project) => new SidebarTarget.Project(project),
            _ => new SidebarTarget.Route(sample.Route, sample.Key),
        };
        window.Open(place);
        // The shell may be ready before the detached XAML namescope is
        // available. A missing frame is transient. Never keep a failed lookup.
        HostPage? Current(FrameworkElement root) =>
            station.IsOpen && root.FindName("ContentFrame") is Frame { Content: HostPage page }
            && page.IsShowing(sample.Route, sample.Key) && page.ActualWidth > 0 && page.ActualHeight > 0 ? page : null;

        var ready = Current(content);
        for (var wait = 0; ready is null && wait < 400; wait++)
        {
            await Task.Delay(10);
            ready = Current(content);
        }
        if (ready is null) throw new InvalidOperationException($"Requested view did not open for {sample.Name}.");

        if (sample.Route == "live")
        {
            if (ready is not LivePage live)
                throw new InvalidOperationException("The live page did not open.");
            for (var wait = 0; !live.HasContent && wait < 200; wait++) await Task.Delay(10);
            if (!live.HasContent) throw new InvalidOperationException("The live page did not receive a snapshot.");
            if (sample.Name.StartsWith("live-stage", StringComparison.Ordinal)) live.SelectStage(true);
            if (sample.Name == "live-on-air-summary") live.ExpandSummary();
        }
        await Task.Delay(Settle);
        CheckShellLanguage(content, station, sample.Name, theme);
        if (sample.Name == "home-normal") QuickNavigationChecks.Run();
        if (sample.Route == "settings") await ViewportChecks.PositionSettings(content, sample.Name);
        if (sample.Name.StartsWith("projects-writer-", StringComparison.Ordinal) ||
            sample.Name.StartsWith("project-write-", StringComparison.Ordinal))
            await ViewportChecks.PositionWriting(content, sample.Name);
        await WrapPanelChecks.PositionBroadcast(content, sample.Name);
        var bitmap = new RenderTargetBitmap();
        if (sample.Route == "live")
        {
            // A hidden compositor can defer the first checked-state animation
            // to the very first raster pass. Give the controls one frame first.
            await bitmap.RenderAsync(content);
            await Task.Delay(320);
        }
        await bitmap.RenderAsync(content);
        if (!ReferenceEquals(ready, Current(content)))
            throw new InvalidOperationException($"Requested view not visible in {sample.Name}.");
        Log.Write($"Verified view {sample.Route} in {sample.Name} {theme}.");
        using var stream = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, (uint)bitmap.PixelWidth, (uint)bitmap.PixelHeight, 96, 96,
            (await bitmap.GetPixelsAsync()).ToArray());
        await encoder.FlushAsync();
        stream.Seek(0);
        await using (var file = File.Create(Path.Combine(output, $"{sample.Name}-{theme}.png"))) await stream.AsStreamForRead().CopyToAsync(file);
        await ViewportChecks.Verify(content, sample.Name);
        WrapPanelChecks.Verify(content, sample.Name);
        Log.Write($"{sample.Name} {theme} {bitmap.PixelWidth}x{bitmap.PixelHeight}");
    }
}
