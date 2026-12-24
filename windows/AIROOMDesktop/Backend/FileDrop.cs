using Microsoft.UI.Xaml;
using Windows.ApplicationModel.DataTransfer;

namespace AIROOM.Desktop.Backend;

/// <summary>Lets files be dropped on a part of a page.</summary>
internal static class FileDrop
{
    public static void Attach(UIElement target, Func<bool> takes, Func<string> caption, Action<bool> hover, Func<IReadOnlyList<string>, Task> drop)
    {
        target.AllowDrop = true;
        // A text box takes these events for itself, but knows only text.
        target.AddHandler(UIElement.DragOverEvent, new DragEventHandler((_, args) =>
        {
            if (!args.DataView.Contains(StandardDataFormats.StorageItems) || !takes()) return;
            args.AcceptedOperation = DataPackageOperation.Copy;
            args.DragUIOverride.Caption = caption();
            args.Handled = true;
            hover(true);
        }), handledEventsToo: true);
        target.AddHandler(UIElement.DragLeaveEvent, new DragEventHandler((_, _) => hover(false)), handledEventsToo: true);
        target.AddHandler(UIElement.DropEvent, new DragEventHandler(async (_, args) =>
        {
            hover(false);
            if (!args.DataView.Contains(StandardDataFormats.StorageItems) || !takes()) return;
            args.Handled = true;
            var deferral = args.GetDeferral();
            IReadOnlyList<string> files;
            try { files = PastedFiles.Dropped(await args.DataView.GetStorageItemsAsync()); }
            finally { deferral.Complete(); }
            if (files.Count > 0) await drop(files);
        }), handledEventsToo: true);
    }
}
