using System.Collections.ObjectModel;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Controls;

/// <summary>
/// A conversation, oldest first. It stays at the end while the reader is there and leaves them alone
/// when they have scrolled up. Give it every message each time; only those that changed are drawn.
/// </summary>
public sealed partial class MessageList : UserControl
{
    /// <summary>This close to the end still counts as reading the end.</summary>
    const double NearEnd = 32;

    ObservableCollection<MessageCell> cells = [];
    readonly Dictionary<string, object> versions = [];
    ScrollViewer? scroller;
    string? thread;
    bool isAtEnd = true;
    double extent, viewport;
    long lastInput = long.MinValue / 2;

    public MessageList()
    {
        InitializeComponent();
        List.ItemsSource = cells;
        var name = T.Of("跳到最新訊息", "Go to the latest message");
        AutomationProperties.SetName(ToEndButton, name);
        ToolTipService.SetToolTip(ToEndButton, name);
        AutomationProperties.SetName(List, T.Of("對話", "Conversation"));
    }

    /// <summary>Another look for the rows. Its data is a <see cref="MessageCell"/>.</summary>
    public DataTemplate RowTemplate { get => List.ItemTemplate; set => List.ItemTemplate = value; }

    /// <summary>Shows a conversation. An entry whose value equals the one given last time is not read again;
    /// <paramref name="readAll"/> reads every one, for a change that is not in the values, such as the member's name.</summary>
    public void Show<TValue>(string conversation, IReadOnlyList<KeyValuePair<string, TValue>> values, Func<TValue, MessageEntry> read, MessageSetting setting,
        bool readAll = false) where TValue : notnull
    {
        var isSame = conversation == thread && cells.Count > 0 && values.Count > 0 && cells[0].Setting == setting;
        thread = conversation;
        if (!isSame)
        {
            // Another conversation starts at its end. A new collection is quicker than many single changes.
            versions.Clear();
            foreach (var (id, value) in values) versions[id] = value;
            cells = new(values.Select(value => new MessageCell(value.Key, read(value.Value), setting, isArriving: false)));
            List.ItemsSource = cells;
            GoToEnd();
            return;
        }
        var ids = values.Select(value => value.Key).ToHashSet();
        for (var index = 0; index < values.Count; index++)
        {
            var (id, value) = values[index];
            while (index < cells.Count && cells[index].Id != id && !ids.Contains(cells[index].Id)) RemoveAt(index);
            if (index < cells.Count && cells[index].Id == id)
            {
                if (!readAll && versions.TryGetValue(id, out var before) && before.Equals(value)) continue;
                var entry = read(value);
                if (entry != cells[index].Entry) cells[index].Entry = entry;
            }
            else cells.Insert(index, new MessageCell(id, read(value), setting, isArriving: index == cells.Count));
            versions[id] = value;
        }
        while (cells.Count > values.Count) RemoveAt(cells.Count - 1);
        if (isAtEnd) GoToEnd();

        void RemoveAt(int index)
        {
            versions.Remove(cells[index].Id);
            cells.RemoveAt(index);
        }
    }

    /// <summary>For when the owner has just written something: they want to see the answer.</summary>
    public void GoToEnd()
    {
        isAtEnd = true;
        ToEndButton.Visibility = Visibility.Collapsed;
        if (cells.Count == 0 || scroller is null) return;
        // Rows above the screen have guessed heights, so first the last row, then the very end.
        List.ScrollIntoView(cells[^1], ScrollIntoViewAlignment.Default);
        DispatcherQueue.TryEnqueue(Settle);
    }

    void Settle()
    {
        if (!isAtEnd || scroller is not { } view) return;
        view.ChangeView(null, view.ScrollableHeight, null, disableAnimation: true);
    }

    void OnListLoaded(object sender, RoutedEventArgs args)
    {
        if (scroller is not null) return;
        scroller = Find(List);
        if (scroller is null) return;
        foreach (var input in new[] { PointerWheelChangedEvent, PointerPressedEvent, PointerMovedEvent })
            List.AddHandler(input, new PointerEventHandler((_, args) => { if (args.Pointer.IsInContact || args.GetCurrentPoint(null).Properties.MouseWheelDelta != 0) NoteInput(); }), handledEventsToo: true);
        List.AddHandler(KeyDownEvent, new KeyEventHandler((_, _) => NoteInput()), handledEventsToo: true);
        scroller.ViewChanged += (_, _) => OnMoved(scroller);
        scroller.SizeChanged += (_, _) => Settle();
        GoToEnd();
    }

    /// <summary>The place in the list changes for the reader, for a reply or an editor that grew, and for rows
    /// whose guessed height turned out different. Only the reader decides to leave the end.</summary>
    void OnMoved(ScrollViewer view)
    {
        var isReader = Math.Abs(view.ExtentHeight - extent) < 1 && Math.Abs(view.ViewportHeight - viewport) < 1 || Environment.TickCount64 - lastInput < 600;
        (extent, viewport) = (view.ExtentHeight, view.ViewportHeight);
        if (view.VerticalOffset >= view.ScrollableHeight - NearEnd) isAtEnd = true;
        else if (isReader) isAtEnd = false;
        else if (isAtEnd) Settle();
        ToEndButton.Visibility = isAtEnd ? Visibility.Collapsed : Visibility.Visible;
    }

    /// <summary>The wheel, a finger, the scroll bar or a key.</summary>
    internal void NoteInput() => lastInput = Environment.TickCount64;

    /// <summary>A growing reply, or guessed heights that turned out different.</summary>
    void OnContentSizeChanged(object sender, SizeChangedEventArgs args) => Settle();
    void OnToEnd(object sender, RoutedEventArgs args) => GoToEnd();

    static ScrollViewer? Find(DependencyObject parent)
    {
        for (var index = 0; index < VisualTreeHelper.GetChildrenCount(parent); index++)
        {
            var child = VisualTreeHelper.GetChild(parent, index);
            if ((child as ScrollViewer ?? Find(child)) is { } found) return found;
        }
        return null;
    }
}
