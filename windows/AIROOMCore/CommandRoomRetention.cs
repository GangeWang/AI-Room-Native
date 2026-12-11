namespace AIROOMCore;

/// <summary>Retains both workspace directories after delivery so they can be restored to their original paths.</summary>
public static class CommandRoomRetention
{
    public static CommandRoomDeliveryRecord Retain(CommandRoomCheckout local, CommandRoomDeliveryRecord result)
    {
        if (result.Problems.Count != 0) return result;
        if (!string.Equals(Path.GetPathRoot(local.Folder), Path.GetPathRoot(local.GitDirectory), StringComparison.OrdinalIgnoreCase))
            return Problem(result, "工作區與 Git 資料在不同磁碟，已保留原始路徑。");
        var root = Path.GetDirectoryName(local.GitDirectory)!;
        var retained = Path.Combine(root, "retained");
        var target = Path.Combine(retained, $"{Path.GetFileNameWithoutExtension(local.GitDirectory)}-{Guid.NewGuid():N}");
        try
        {
            WorkspaceFileTransaction.RequirePlainDirectory(local.Folder);
            WorkspaceFileTransaction.RequirePlainDirectory(local.GitDirectory);
            Directory.CreateDirectory(retained);
            WorkspaceFileTransaction.RequirePlainDirectory(retained);
            Directory.CreateDirectory(target);
            var workspace = Path.Combine(target, "workspace");
            Directory.Move(local.Folder, workspace);
            try { Directory.Move(local.GitDirectory, Path.Combine(target, "git")); }
            catch
            {
                Directory.Move(workspace, local.Folder);
                throw;
            }
            return result with { Retired = true, RetainedFolder = target };
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or WorkspaceError)
        {
            return Problem(result, $"未能完整移到保留區。{CommandRoomProtocol.Text(error.Message, 300)}")
                with { RetainedFolder = Directory.Exists(target) ? target : null };
        }
    }

    static CommandRoomDeliveryRecord Problem(CommandRoomDeliveryRecord result, string message) =>
        result with { Problems = [.. result.Problems, message] };
}
