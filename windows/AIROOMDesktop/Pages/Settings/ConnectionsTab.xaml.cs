using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Settings;

/// <summary>連接與版本: the official programs members run on.</summary>
public sealed partial class ConnectionsTab : UserControl
{
    KeyedChildren<ProgramCard> cards = null!;

    public ConnectionsTab() => InitializeComponent();

    public void Open(Workstation station)
    {
        cards = new KeyedChildren<ProgramCard>(Programs, _ => new ProgramCard(station));
        Notice.Text = T.Of("請只選擇你信任的官方 CLI。自訂路徑可能執行任意程式碼，外部 CLI 不受完整 OS 沙箱限制。",
            "Select trusted official CLIs only. Custom executables can run arbitrary code and are not protected by a full OS sandbox.");
    }

    public void Show(HostView view, Changes changes)
    {
        if (!changes.Any("programs", "canEdit")) return;
        var programs = view.Entries<ProgramLook>("programs").ToDictionary(program => program.Name);
        var canEdit = view.Value<bool>("canEdit");
        cards.Show([.. programs.Keys], (name, card) => card.Show(programs[name], canEdit));
    }
}
