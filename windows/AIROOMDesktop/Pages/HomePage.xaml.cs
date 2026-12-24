namespace AIROOM.Desktop.Pages;

/// <summary>Not built yet.</summary>
public sealed partial class HomePage : HostPage
{
    public HomePage() => InitializeComponent();

    protected override string ViewName => "home";

    protected override void Opened() => Empty.Title = T.Of("這一頁還在做", "This page is not ready yet");
}
