namespace AIROOM.Desktop.Pages;

/// <summary>Not built yet.</summary>
public sealed partial class LoungePage : HostPage
{
    public LoungePage() => InitializeComponent();

    protected override string ViewName => "lounge";

    protected override void Opened() => Empty.Title = T.Of("這一頁還在做", "This page is not ready yet");
}
