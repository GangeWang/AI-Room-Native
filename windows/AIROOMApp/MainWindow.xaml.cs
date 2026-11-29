using System.ComponentModel;

using AIROOMApp.ViewModels;
using AIROOMApp.Views;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;

namespace AIROOMApp;

public sealed partial class MainWindow : Window
{
    public MainWindow()
    {
        InitializeComponent();
        Title = "AI Room Native";
        AppWindow.Resize(new SizeInt32(1120, 760));
        AppWindow.SetIcon(System.IO.Path.Combine(
            AppContext.BaseDirectory, "Assets", "airoom.ico"));

        // System material for the shell (the macOS side uses the system
        // material for its sidebar): Mica shows through the pane and the
        // title bar; pages carry the warm paper themselves.
        SystemBackdrop = new MicaBackdrop();
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(TitleBar);

        App.Model.PropertyChanged += OnModelPropertyChanged;
        Closed += (_, _) => App.Model.StopAll();
        Navigate("home");
    }

    void OnModelPropertyChanged(object? sender, PropertyChangedEventArgs args)
    {
        if (args.PropertyName is nameof(WorkbenchModel.AttentionCount) or null)
        {
            DispatcherQueue.TryEnqueue(() =>
            {
                // NavigationViewItem has no badge in WinUI 3; reflect the count in the label.
                AttentionItem.Content = App.Model.AttentionCount > 0
                    ? $"待你處理（{App.Model.AttentionCount}）" : "待你處理";
            });
        }
        if (args.PropertyName is nameof(WorkbenchModel.StatusMessage) or null)
        {
            DispatcherQueue.TryEnqueue(() =>
            {
                if (App.Model.StatusMessage is { Length: > 0 } message)
                {
                    StatusBanner.Title = message;
                    StatusBanner.IsOpen = true;
                    App.Model.StatusMessage = null;
                }
            });
        }
    }

    void OnStatusBannerClosed(Microsoft.UI.Xaml.Controls.InfoBar sender, object e) { }

    public void BringToFront()
    {
        Activate();
        AppWindow.Show();
    }

    void OnNavSelectionChanged(NavigationView sender, NavigationViewSelectionChangedEventArgs args)
    {
        if (args.SelectedItem is NavigationViewItem item && item.Tag is string tag)
        {
            Navigate(tag);
            TitleText.Text = item.Content as string ?? "";
        }
    }

    /// <summary>Public entry point for in-app navigation (dashboard buttons,
    /// preflight links): switches the nav selection, which drives the frame.</summary>
    public void NavigateTo(string tag)
    {
        var item = Nav.MenuItems.OfType<NavigationViewItem>().FirstOrDefault(candidate => (string?)candidate.Tag == tag)
            ?? Nav.FooterMenuItems.OfType<NavigationViewItem>().FirstOrDefault(candidate => (string?)candidate.Tag == tag);
        if (item is not null) Nav.SelectedItem = item;
        else Navigate(tag);
    }

    void Navigate(string tag)
    {
        var place = Nav.MenuItems.OfType<NavigationViewItem>()
            .Concat(Nav.FooterMenuItems.OfType<NavigationViewItem>())
            .FirstOrDefault(candidate => (string?)candidate.Tag == tag)?.Content as string;
        TitleText.Text = place ?? "";
        ContentFrame.Navigate(tag switch
        {
            "home" => typeof(DashboardPage),
            "lounge" => typeof(LoungePage),
            "quotas" => typeof(QuotasPage),
            "roundtable" => typeof(RoundtablePage),
            "projects" => typeof(ProjectsPage),
            "automation" => typeof(AutomationPage),
            "live" => typeof(LiveStagePage),
            "attention" => typeof(AttentionPage),
            "members" => typeof(MembersPage),
            "settings" => typeof(SettingsPage),
            _ => typeof(WorkstationPage),
        });
    }

    void OnStopAllTapped(object sender, Microsoft.UI.Xaml.Input.TappedRoutedEventArgs e)
    {
        App.Model.StopAll();
        Services.Notifier.Post("AIROOM", "已中止所有執行中的工作。");
    }
}
