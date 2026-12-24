namespace AIROOM.Desktop.Pages;

/// <summary>Not built yet.</summary>
public sealed partial class QuotasPage : HostPage
{
    public QuotasPage() => InitializeComponent();

    protected override string ViewName => "quotas";

    protected override void Opened() => Empty.Title = T.Of("這一頁還在做", "This page is not ready yet");
}
