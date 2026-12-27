using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace AIROOMCore;

/// <summary>Only for disposable copies and retired snapshots, never for a live original.</summary>
internal static class WorkspaceCleanup
{
    public static void DeleteDirectory(string path)
    {
        if (OperatingSystem.IsWindows())
        {
            var directory = new DirectoryInfo(path);
            if (directory.Attributes.HasFlag(FileAttributes.ReparsePoint))
            {
                directory.Delete(recursive: false);
                return;
            }
            // Unlink junctions as leaves. Never enumerate their targets or treat them as mount points.
            var folders = new Stack<DirectoryInfo>();
            folders.Push(directory);
            while (folders.TryPop(out var folder))
            {
                foreach (var item in folder.EnumerateFileSystemInfos())
                {
                    if (item.Attributes.HasFlag(FileAttributes.ReparsePoint)) item.Delete();
                    else if (item is DirectoryInfo child) folders.Push(child);
                    else if (item.Attributes.HasFlag(FileAttributes.ReadOnly)) DeleteReadOnly(item.FullName);
                }
            }
        }
        Directory.Delete(path, recursive: true);
    }

    public static void DeleteFile(string path)
    {
        if (OperatingSystem.IsWindows() &&
            (File.GetAttributes(path) & (FileAttributes.ReadOnly | FileAttributes.ReparsePoint)) == FileAttributes.ReadOnly)
            DeleteReadOnly(path);
        else
            File.Delete(path);
    }

    // Clearing the attribute, even on an apparently ordinary file, changes *every*
    // hard link. Ask Windows to unlink this name without changing the file's attributes.
    static void DeleteReadOnly(string path)
    {
        const uint deleteAccess = 0x00010000, openExisting = 3, openReparsePoint = 0x00200000;
        const int fileDispositionInfoEx = 21;
        const uint delete = 0x1, ignoreReadOnly = 0x10;
        using var handle = CreateFileW(path, deleteAccess, FileShare.ReadWrite | FileShare.Delete,
            IntPtr.Zero, openExisting, openReparsePoint, IntPtr.Zero);
        uint flags = delete | ignoreReadOnly;
        if (handle.IsInvalid || !SetFileInformationByHandle(handle, fileDispositionInfoEx, ref flags, sizeof(uint)))
        {
            var failure = new Win32Exception(Marshal.GetLastPInvokeError());
            throw new IOException(failure.Message, failure);
        }
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    static extern SafeFileHandle CreateFileW(string path, uint access, FileShare share, IntPtr securityAttributes,
        uint creationDisposition, uint flags, IntPtr templateFile);

    [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
    static extern bool SetFileInformationByHandle(SafeFileHandle handle, int informationClass, ref uint flags, uint size);
}
