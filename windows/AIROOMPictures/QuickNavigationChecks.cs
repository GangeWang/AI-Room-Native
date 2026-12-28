using AIROOM.Desktop;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Pictures;

/// A chosen suggestion must not be available to reopen when focus returns
/// from the popup. Exercise a real AutoSuggestBox, without typing in the user's window.
internal static class QuickNavigationChecks
{
    internal static void Run()
    {
        var target = new SidebarTarget.Route("projects");
        foreach (var fromList in new[] { true, false })
        {
            var box = new AutoSuggestBox { Text = "專案", ItemsSource = Array.Empty<object>() };
            var navigation = new QuickNavigation(box, () => [("專案工作區", target)]);
            navigation.UpdateChoices();
            if (box.Items.Count != 1) throw new InvalidOperationException("Missing navigation suggestion.");
            var count = 0;
            navigation.Chosen += destination =>
            {
                if (destination != target || box.IsSuggestionListOpen || box.Items.Count != 0 || box.Text.Length != 0)
                    throw new InvalidOperationException("A submitted suggestion was still available during navigation.");
                count++;
            };
            navigation.Submit(fromList ? box.Items[0] : null, box.Text);
            if (count != 1) throw new InvalidOperationException("Expected one navigation.");
        }
        Log.Write("Verified suggestion and query dismissal.");
    }
}
