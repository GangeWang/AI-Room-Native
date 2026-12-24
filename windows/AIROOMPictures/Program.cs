using System.Runtime.InteropServices.WindowsRuntime;
using AIROOM.Desktop;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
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
    const int Width = 1240, Height = 830;
    static readonly string[] Themes = ["light", "dark"];
    /// <summary>Portraits are decoded in the background after a page has loaded.</summary>
    static readonly TimeSpan Settle = TimeSpan.FromMilliseconds(1100);

    [STAThread]
    static int Main(string[] args)
    {
        if (args.Length < 2) return 2;
        var output = Directory.CreateDirectory(args[1]).FullName;
        Log.File = Path.Combine(output, "log.txt");
        File.Delete(Log.File);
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
                    foreach (var file in Directory.GetFiles(args[0], "*.json").Order())
                    {
                        if (args.Length > 2 && !args[2..].Any(part => Path.GetFileName(file).Contains(part))) continue;
                        var sample = Sample.Read(file);
                        foreach (var theme in Themes) await Draw(sample, theme, stage, queue, output);
                    }
                    GC.KeepAlive(window);
                }
                catch (Exception error) { Log.Write($"FAIL {error}"); failures++; }
                // The windows that were never shown would keep the program alive.
                Environment.Exit(failures == 0 ? 0 : 1);
            });
        });
        return failures == 0 ? 0 : 1;
    }

    static async Task Draw(Sample sample, string theme, Canvas stage, DispatcherQueue queue, string output)
    {
        var station = new Workstation(() => new SampleHost(sample), @"C:\sample", action => queue.TryEnqueue(() => action()));
        var preferences = new Preferences(Path.Combine(output, "no-preferences")) { Theme = theme };
        var window = new MainWindow(station, preferences);
        // The window itself is never shown; its content is drawn on a stage of its own.
        var content = (FrameworkElement)window.Content;
        window.Content = null;
        (content.Width, content.Height) = (Width, Height);
        stage.Children.Clear();
        stage.Children.Add(content);
        stage.UpdateLayout();
        station.Host.Start();
        for (var wait = 0; !station.IsOpen && wait < 200; wait++) await Task.Delay(10);
        SidebarTarget place = sample.Route switch
        {
            "desk" => new SidebarTarget.Member(sample.Key),
            "projects" when Guid.TryParse(sample.Key, out var project) => new SidebarTarget.Project(project),
            _ => new SidebarTarget.Route(sample.Route, sample.Key),
        };
        window.Open(place);
        await Task.Delay(Settle);
        var bitmap = new RenderTargetBitmap();
        await bitmap.RenderAsync(content);
        using var stream = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, (uint)bitmap.PixelWidth, (uint)bitmap.PixelHeight, 96, 96,
            (await bitmap.GetPixelsAsync()).ToArray());
        await encoder.FlushAsync();
        stream.Seek(0);
        await using (var file = File.Create(Path.Combine(output, $"{sample.Name}-{theme}.png"))) await stream.AsStreamForRead().CopyToAsync(file);
        Log.Write($"{sample.Name} {theme} {bitmap.PixelWidth}x{bitmap.PixelHeight}");
        stage.Children.Clear();
    }
}
