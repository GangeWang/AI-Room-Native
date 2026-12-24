using System.Globalization;
using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Settings;

/// <summary>Asks for a password and stays open until it works or the owner cancels. `submit` answers
/// with the reason it did not work, or null. The password goes nowhere else and is not kept.</summary>
internal sealed class PasswordDialog
{
    readonly ContentDialog dialog;
    readonly PasswordBox password = new(), again = new();
    readonly TextBlock problem;
    readonly StackPanel problemRow;
    readonly int minimum;
    readonly bool isNew;
    bool isSubmitting;

    public PasswordDialog(string title, string message, string action, int minimum, bool isNew, Func<string, Task<string?>> submit)
    {
        (this.minimum, this.isNew) = (minimum, isNew);
        password.PlaceholderText = T.Of("密碼", "Password");
        again.PlaceholderText = T.Of("再輸入一次", "Repeat password");
        AutomationProperties.SetName(password, password.PlaceholderText);
        AutomationProperties.SetName(again, again.PlaceholderText);
        // Styled in XAML so that the words follow the theme of the dialog.
        var words = (StackPanel)Microsoft.UI.Xaml.Markup.XamlReader.Load("""
            <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Orientation="Horizontal" Spacing="8" Visibility="Collapsed">
                <FontIcon Glyph="&#xE7BA;" FontSize="14" VerticalAlignment="Top" Margin="0,2,0,0" Foreground="{ThemeResource StudioWarningTextBrush}" />
                <TextBlock Style="{StaticResource StudioCaption}" MaxWidth="320" Foreground="{ThemeResource StudioWarningTextBrush}" AutomationProperties.LiveSetting="Assertive" />
            </StackPanel>
            """);
        (problemRow, problem) = (words, (TextBlock)words.Children[1]);
        var form = new StackPanel { Spacing = 12, Width = 360, Children = { new TextBlock { Text = message, Style = (Style)Application.Current.Resources["StudioSubtitle"] }, password } };
        if (isNew) form.Children.Add(again);
        form.Children.Add(problemRow);
        dialog = new ContentDialog
        {
            Title = title, Content = form, PrimaryButtonText = action, CloseButtonText = T.Of("取消", "Cancel"),
            DefaultButton = ContentDialogButton.Primary, IsPrimaryButtonEnabled = false,
        };
        password.PasswordChanged += (_, _) => Typed();
        again.PasswordChanged += (_, _) => Typed();
        dialog.Opened += (_, _) => password.Focus(FocusState.Programmatic);
        dialog.PrimaryButtonClick += async (_, args) =>
        {
            var deferral = args.GetDeferral();
            isSubmitting = true;
            Typed();
            var reason = await submit(password.Password);
            isSubmitting = false;
            args.Cancel = reason is not null;
            Typed();
            if (reason is not null) Say(reason);
            deferral.Complete();
        };
    }

    /// <summary>True when the password worked.</summary>
    public async Task<bool> Ask(XamlRoot root)
    {
        var done = await Dialogs.Show(dialog, root) == ContentDialogResult.Primary;
        password.Password = again.Password = "";
        return done;
    }

    void Typed()
    {
        // The host counts what the owner sees as one character, and checks again.
        var isLong = new StringInfo(password.Password).LengthInTextElements >= minimum;
        var differs = isNew && again.Password != password.Password;
        dialog.IsPrimaryButtonEnabled = isLong && !differs && !isSubmitting;
        Say(isLong && differs && again.Password.Length > 0 ? T.Of("兩次輸入的密碼不一樣。", "The passwords don't match.") : null);
    }

    void Say(string? words)
    {
        problem.Text = words ?? "";
        problemRow.Visibility = words is null ? Visibility.Collapsed : Visibility.Visible;
    }
}
