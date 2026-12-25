using System.Globalization;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>How many calls a room may make, 0 for no limit, with a few words after it. A number box tells
/// its value only when it is left; here every key counts, so that the button beside it is right at once.</summary>
internal sealed partial class CommandBudgetBox : UserControl
{
    readonly NumberBox box = new()
    {
        Minimum = 0, Maximum = 10_000, SmallChange = 5, LargeChange = 20, Width = 132, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline,
        ValidationMode = NumberBoxValidationMode.InvalidInputOverwritten,
    };
    readonly TextBlock words = new() { Style = CommandLook.Style("StudioCaption"), VerticalAlignment = VerticalAlignment.Center };
    bool isHooked;

    public CommandBudgetBox()
    {
        IsTabStop = false;
        Content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, Children = { box, words } };
        Label = T.Of("預算", "Budget");
        box.ValueChanged += (_, _) => Take(double.IsNaN(box.Value) ? null : (int)box.Value);
        box.Loaded += (_, _) =>
        {
            if (isHooked || Find(box) is not { } input) return;
            isHooked = true;
            input.TextChanged += (_, _) => Take(int.TryParse(input.Text, NumberStyles.None, CultureInfo.CurrentCulture, out var typed) && typed <= box.Maximum ? typed : null);
        };
    }

    public event Action? Changed;

    /// <summary>Null while there is no number.</summary>
    public int? Value { get; private set; }
    public string Label { set => AutomationProperties.SetName(box, value); }
    /// <summary>What stands after the number, by its value.</summary>
    public Func<int?, string> Words { get; set { field = value; words.Text = value(Value); } } = _ => "";

    public void Set(int value)
    {
        box.Value = value;
        Take(value);
    }

    void Take(int? value)
    {
        if (Value == value) return;
        Value = value;
        words.Text = Words(value);
        Changed?.Invoke();
    }

    static TextBox? Find(DependencyObject parent)
    {
        for (var index = 0; index < VisualTreeHelper.GetChildrenCount(parent); index++)
        {
            var child = VisualTreeHelper.GetChild(parent, index);
            if ((child as TextBox ?? Find(child)) is { } found) return found;
        }
        return null;
    }
}
