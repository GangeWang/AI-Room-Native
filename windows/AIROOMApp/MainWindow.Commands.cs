using AIROOMApp.Views;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace AIROOMApp;

public sealed partial class MainWindow
{
    TextBox? editTarget;
    (string Label, object Target)[] quickNavigationChoices = [];

    void SetEditTarget(TextBox? box)
    {
        if (editTarget is not null)
        {
            editTarget.SelectionChanged -= OnEditStateChanged;
            editTarget.TextChanged -= OnEditStateChanged;
        }

        editTarget = box;
        if (box is not null)
        {
            box.SelectionChanged += OnEditStateChanged;
            box.TextChanged += OnEditStateChanged;
        }
        UpdateTextCommands();
    }

    void OnEditStateChanged(object sender, RoutedEventArgs e) => UpdateTextCommands();

    void UpdateTextCommands()
    {
        var editable = editTarget is { IsReadOnly: false };
        var hasSelection = editTarget?.SelectionLength > 0;
        UndoCommand.IsEnabled = editable && editTarget!.CanUndo;
        RedoCommand.IsEnabled = editable && editTarget!.CanRedo;
        CutCommand.IsEnabled = editable && hasSelection;
        CopyCommand.IsEnabled = hasSelection;
        PasteCommand.IsEnabled = editable;
        SelectAllCommand.IsEnabled = editTarget?.Text.Length > 0;
    }

    void OnTextCommand(object sender, RoutedEventArgs e)
    {
        if (editTarget is not { } box || sender is not MenuFlyoutItem { Tag: string command }) return;
        box.Focus(FocusState.Programmatic);
        switch (command)
        {
            case "undo": box.Undo(); break;
            case "redo": box.Redo(); break;
            case "cut": box.CutSelectionToClipboard(); break;
            case "copy": box.CopySelectionToClipboard(); break;
            case "paste": box.PasteFromClipboard(); break;
            case "selectAll": box.SelectAll(); break;
        }
        UpdateTextCommands();
    }

    void OnNewTopicCommand(object sender, RoutedEventArgs e)
    {
        if (ContentFrame.Content is WorkstationPage workstation) workstation.OpenNewTopic();
        else if (ContentFrame.Content is LoungePage lounge) lounge.OpenNewTopic();
    }

    void OnNavigateCommand(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem { Tag: string tag }) NavigateTo(tag);
    }

    void OnToggleSidebar(object sender, RoutedEventArgs e)
    {
        var expanded = Sidebar.Visibility != Visibility.Visible;
        Sidebar.Visibility = expanded ? Visibility.Visible : Visibility.Collapsed;
        SidebarColumn.Width = new GridLength(expanded ? 240 : 0);
        ToolbarSidebarColumn.Width = new GridLength(expanded ? 230 : 36);
    }

    void OnCloseWindow(object sender, RoutedEventArgs e) => Close();

    void OnMinimizeWindow(object sender, RoutedEventArgs e)
    {
        if (AppWindow.Presenter is OverlappedPresenter window) window.Minimize();
    }

    void OnToggleWindowSize(object sender, RoutedEventArgs e)
    {
        if (AppWindow.Presenter is not OverlappedPresenter window) return;
        if (window.State == OverlappedPresenterState.Maximized) window.Restore();
        else window.Maximize();
    }

    OverlappedPresenter? previousPresenter;
    bool wasMaximized;

    void OnToggleFullScreen(object sender, RoutedEventArgs e) => ToggleFullScreen();

    void OnFullScreenKey(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    {
        ToggleFullScreen();
        args.Handled = true;
    }

    void ToggleFullScreen()
    {
        if (AppWindow.Presenter is OverlappedPresenter normal)
        {
            previousPresenter = normal;
            wasMaximized = normal.State == OverlappedPresenterState.Maximized;
            AppWindow.SetPresenter(AppWindowPresenterKind.FullScreen);
        }
        else if (AppWindow.Presenter.Kind == AppWindowPresenterKind.FullScreen && previousPresenter is { } previous)
        {
            AppWindow.SetPresenter(previous);
            if (wasMaximized) previous.Maximize();
            previousPresenter = null;
        }
    }

    void UpdateWindowChrome()
    {
        FullScreenCommand.Text = AppWindow.Presenter.Kind == AppWindowPresenterKind.FullScreen
            ? "離開全螢幕" : "進入全螢幕";
        var dark = Shell.ActualTheme != ElementTheme.Light;
        var bar = AppWindow.TitleBar;
        bar.ButtonBackgroundColor = Microsoft.UI.Colors.Transparent;
        bar.ButtonInactiveBackgroundColor = Microsoft.UI.Colors.Transparent;
        bar.ButtonForegroundColor = dark ? Microsoft.UI.Colors.White : Microsoft.UI.Colors.Black;
        bar.ButtonInactiveForegroundColor = dark ? Microsoft.UI.Colors.LightGray : Microsoft.UI.Colors.DimGray;
    }

    void OnQuickNavigation(object sender, RoutedEventArgs e) => ShowQuickNavigation();

    void OnQuickNavigationKey(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    {
        ShowQuickNavigation();
        args.Handled = true;
    }

    void ShowQuickNavigation()
    {
        if (QuickNavigationPanel.Visibility != Visibility.Visible)
        {
            quickNavigationChoices = routeRows.Where(entry => entry.Key != "workstation" || memberRows.Count == 0)
                .Select(entry => (entry.Value.Title, (object)entry.Key))
                .Concat(memberRows.Select(entry => (entry.Value.Name, (object)entry.Key))).ToArray();
            QuickNavigationInput.ItemsSource = quickNavigationChoices.Select(item => item.Label).ToArray();
            QuickNavigationPanel.Visibility = Visibility.Visible;
            QuickNavigationButton.Visibility = Visibility.Collapsed;
        }
        QuickNavigationPanel.UpdateLayout();
        if (FocusManager.FindFirstFocusableElement(QuickNavigationInput) is Control editor)
            editor.Focus(FocusState.Programmatic);
    }

    void OnQuickNavigationTextChanged(AutoSuggestBox sender, AutoSuggestBoxTextChangedEventArgs args)
    {
        if (args.Reason != AutoSuggestionBoxTextChangeReason.UserInput) return;
        var query = sender.Text.Trim();
        sender.ItemsSource = quickNavigationChoices.Select(item => item.Label)
            .Where(label => label.Contains(query, StringComparison.CurrentCultureIgnoreCase)).ToArray();
    }

    void OnQuickNavigationSubmitted(AutoSuggestBox sender, AutoSuggestBoxQuerySubmittedEventArgs args)
    {
        var query = args.ChosenSuggestion as string ?? args.QueryText.Trim();
        if (query.Length == 0) return;
        var hit = quickNavigationChoices.FirstOrDefault(item => item.Label.Equals(query, StringComparison.CurrentCultureIgnoreCase));
        if (hit.Target is null)
            hit = quickNavigationChoices.FirstOrDefault(item => item.Label.Contains(query, StringComparison.CurrentCultureIgnoreCase));
        if (hit.Target is null) return;
        CloseQuickNavigation();
        if (hit.Target is string route) NavigateTo(route);
        else if (hit.Target is AIROOMCore.MemberID member) NavigateToMember(member);
    }

    void OnQuickNavigationInputKeyDown(object sender, KeyRoutedEventArgs args)
    {
        if (args.Key != Windows.System.VirtualKey.Escape) return;
        CloseQuickNavigation();
        args.Handled = true;
    }

    void OnCloseQuickNavigation(object sender, RoutedEventArgs e) => CloseQuickNavigation();

    void CloseQuickNavigation()
    {
        QuickNavigationInput.IsSuggestionListOpen = false;
        QuickNavigationInput.Text = "";
        QuickNavigationButton.Visibility = Visibility.Visible;
        QuickNavigationPanel.Visibility = Visibility.Collapsed;
        QuickNavigationButton.UpdateLayout();
        QuickNavigationButton.Focus(FocusState.Programmatic);
    }

    async void OnOpenHelp(object sender, RoutedEventArgs e) =>
        await Windows.System.Launcher.LaunchUriAsync(new Uri("https://github.com/GangeWang/AI-Room-Native#readme"));
}
