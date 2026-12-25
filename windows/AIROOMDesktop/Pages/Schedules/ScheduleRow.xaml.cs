using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Schedules;

/// <summary>One schedule: on or off, when, what and when next.</summary>
public sealed partial class ScheduleRow : UserControl
{
    ScheduleItem item = null!;

    public ScheduleRow() => InitializeComponent();

    public event Action<ScheduleItem>? EditAsked;
    public event Action<ScheduleItem>? DeleteAsked;
    public event Action<ScheduleItem, bool>? Switched;

    public void Show(ScheduleItem item, bool canEdit)
    {
        this.item = item;
        NameText.Text = item.Name;
        // A list says it in one paragraph, however the text was written.
        WhatText.Text = $"{item.When} · {item.Text.ReplaceLineEndings(" ")}";
        ToolTipService.SetToolTip(WhatText, item.Text);
        NextText.Text = item.NextAt is { } next ? T.Of("下次：", "Next: ") + next.ToLocalTime().ToString("g") : "";
        NextText.Visibility = item.NextAt is null ? Visibility.Collapsed : Visibility.Visible;
        OnBox.IsChecked = item.IsEnabled;
        AutomationProperties.SetName(OnBox, T.Of($"啟用「{item.Name}」", $"Turn on “{item.Name}”"));
        ToolTipService.SetToolTip(OnBox, item.IsEnabled ? T.Of("已啟用", "On") : T.Of("已關閉", "Off"));
        EditButton.Content = T.Of("編輯", "Edit");
        EditButton.IsEnabled = canEdit;
        AutomationProperties.SetName(EditButton, T.Of($"編輯「{item.Name}」", $"Edit “{item.Name}”"));
        var delete = T.Of($"刪除「{item.Name}」", $"Delete “{item.Name}”");
        AutomationProperties.SetName(DeleteButton, delete);
        ToolTipService.SetToolTip(DeleteButton, delete);
    }

    void OnSwitched(object sender, RoutedEventArgs args) => Switched?.Invoke(item, OnBox.IsChecked == true);
    void OnEdit(object sender, RoutedEventArgs args) => EditAsked?.Invoke(item);
    void OnDelete(object sender, RoutedEventArgs args) => DeleteAsked?.Invoke(item);
}
