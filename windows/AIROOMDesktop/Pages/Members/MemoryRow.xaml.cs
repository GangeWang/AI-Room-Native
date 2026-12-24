using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>One memory: on or off, and its text, which can be changed in place.</summary>
internal sealed partial class MemoryRow : UserControl
{
    readonly MemberEditing editing = null!;
    MemoryItem memory = null!;
    bool isEditing;

    public MemoryRow(MemberEditing editing)
    {
        InitializeComponent();
        this.editing = editing;
        SaveButton.Content = T.Of("儲存", "Save");
        CancelButton.Content = T.Of("取消", "Cancel");
        AutomationProperties.SetName(EditBox, T.Of("修改這條記憶", "Change this memory"));
        EnterKey.Submits(EditBox, Save, () => Edit(false));
    }

    public void Show(MemoryItem memory, bool canEdit)
    {
        this.memory = memory;
        MemoryText.Text = memory.Text;
        MemoryText.Style = (Style)Application.Current.Resources[memory.IsOn ? "StudioBody" : "StudioSubtitle"];
        SourceText.Text = memory.Note;
        OnSwitch.IsOn = memory.IsOn;
        OnSwitch.IsEnabled = EditButton.IsEnabled = RemoveButton.IsEnabled = canEdit;
        AutomationProperties.SetName(OnSwitch, T.Of($"啟用：{memory.Text}", $"On: {memory.Text}"));
        Label(EditButton, T.Of("編輯", "Edit"));
        Label(RemoveButton, T.Of("刪除", "Delete"));

        void Label(Button button, string label)
        {
            AutomationProperties.SetName(button, $"{label}：{memory.Text}");
            ToolTipService.SetToolTip(button, label);
        }
    }

    void Edit(bool on)
    {
        isEditing = on;
        MemoryText.Visibility = EditButton.Visibility = RemoveButton.Visibility = on ? Visibility.Collapsed : Visibility.Visible;
        EditPart.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        if (!on) { EditButton.Focus(FocusState.Programmatic); return; }
        EditBox.Text = memory.Text;
        EditBox.Select(EditBox.Text.Length, 0);
        EditBox.Focus(FocusState.Programmatic);
    }

    async void Save()
    {
        if (!isEditing || string.IsNullOrWhiteSpace(EditBox.Text)) return;
        if (await editing.Do("members.editMemory", new { agent = memory.Member, id = memory.Id, text = EditBox.Text.Replace('\r', '\n') })) Edit(false);
    }

    // What equals the saved value was set by Show, not by the owner.
    async void OnSwitched(object sender, RoutedEventArgs args)
    {
        if (memory is null || OnSwitch.IsOn == memory.IsOn) return;
        var on = OnSwitch.IsOn;
        if (!await editing.Do("members.switchMemory", new { agent = memory.Member, id = memory.Id, on })) OnSwitch.IsOn = memory.IsOn;
    }

    void OnEditChanged(object sender, TextChangedEventArgs args) => SaveButton.IsEnabled = !string.IsNullOrWhiteSpace(EditBox.Text);
    void OnSave(object sender, RoutedEventArgs args) => Save();
    void OnCancel(object sender, RoutedEventArgs args) => Edit(false);
    void OnEdit(object sender, RoutedEventArgs args) => Edit(true);

    async void OnRemove(object sender, RoutedEventArgs args)
    {
        var gone = memory;
        if (await Dialogs.Confirm(XamlRoot, T.Of("刪除這條記憶？", "Delete this memory?"),
            gone.Text.Length > 200 ? gone.Text[..200] + "…" : gone.Text, T.Of("刪除", "Delete")))
            await editing.Do("members.removeMemory", new { agent = gone.Member, id = gone.Id });
    }
}
