using System.Security.Cryptography;
using System.Text;

namespace AIROOMCore;

public interface ICommandRoomFiles
{
    Task<string> VerifyAsync(CommandRoomSetupRecord room, CancellationToken cancellation);
    Task<CommandRoomFileReview?> ReviewAsync(CommandRoomSetupRecord room, CommandRoomEdit edit, CancellationToken cancellation);
    Task<string> CommitAsync(CommandRoomSetupRecord room, CommandRoomTask task, CommandRoomFileReview review, CancellationToken cancellation);
    Task<string> CommitApprovedAsync(CommandRoomSetupRecord room, CommandRoomTask task, CommandRoomFileReview review,
        Guid approval, CancellationToken cancellation) => CommitAsync(room, task, review, cancellation);
    Task<CommandRoomSetupRecord> RecoverCommitAsync(CommandRoomSetupRecord room, Action<CommandRoomSetupRecord> checkpoint,
        CancellationToken cancellation) => Task.FromResult(room);
}

/// <summary>Resolves a locally created room to its fixed work tree and private Git directory.</summary>
public sealed class CommandRoomLocalCheckout(string storage)
{
    const string Prefix = "command-room/";
    public static bool OwnedBranch(Guid id, string branch)
    {
        if (string.IsNullOrEmpty(branch) || !branch.StartsWith(Prefix, StringComparison.Ordinal)) return false;
        var name = branch[Prefix.Length..];
        return name.Length is > 33 and <= 80 && name.EndsWith("-" + id.ToString("N"), StringComparison.Ordinal)
            && name.All(c => char.IsAsciiLetterOrDigit(c) || c == '-');
    }

    public CommandRoomCheckout Locate(CommandRoomSetupRecord room)
    {
        if (!OwnedBranch(room.Id, room.Branch) || room.Head is not { Length: 40 or 64 }
            || !room.Head.All(char.IsAsciiHexDigit) || !Path.IsPathFullyQualified(room.Folder))
            throw new IOException("此指揮室沒有可驗證的本機工作區。");
        var root = Path.GetFullPath(room.Folder);
        var work = Path.Combine(root, CommandRoomCheckout.WorkArea, room.Branch[Prefix.Length..]);
        var git = Path.Combine(Path.GetFullPath(storage), $"{room.Id:N}.git");
        // The work tree only contains Git's pointer. Use the private directory explicitly for all commands.
        WorkspaceFileTransaction.RequirePlainDirectory(work);
        WorkspaceFileTransaction.RequirePlainDirectory(git);
        var pointer = WorkspaceFileTransaction.ExistingFile(work, ".git");
        if (pointer is null || new FileInfo(pointer).Length > 4096) throw new IOException("指揮室的 .git 指標無效。");
        var line = File.ReadAllText(pointer).TrimEnd('\r', '\n');
        if (!line.StartsWith("gitdir: ", StringComparison.Ordinal)
            || !string.Equals(Path.GetFullPath(line[8..], work), git, StringComparison.OrdinalIgnoreCase)
            || Path.Exists(Path.Combine(git, "commondir")))
            throw new IOException("指揮室的 .git 指標已變更。");
        return new(room.Branch, work, git);
    }
}

/// <summary>Reviews and commits individual text changes in the room's private repository.</summary>
public sealed class CommandRoomFiles(CommandRoomLocalCheckout checkout, ICommandRoomGit git) : ICommandRoomFiles, ICommandRoomWorktree
{
    readonly CommandRoomCommitTransaction commits = new(git);

    public async Task<CommandRoomSetupRecord> RecoverCommitAsync(CommandRoomSetupRecord room,
        Action<CommandRoomSetupRecord> checkpoint, CancellationToken cancellation)
    {
        var local = checkout.Locate(room);
        var intent = CommandRoomCommitTransaction.Read(local, room.Id);
        if (intent is null) return room;
        if (string.Equals(room.Head, intent.Commit, StringComparison.OrdinalIgnoreCase))
        {
            await VerifyAsync(room, cancellation).ConfigureAwait(false);
            return room;
        }
        if (!string.Equals(room.Head, intent.Parent, StringComparison.OrdinalIgnoreCase))
            throw new IOException("提交紀錄的父版本與存檔不符，已保留供核對。");
        // Check the saved task and approval before resuming any Git or file changes.
        var recovered = CommandRoomCommitRecovery.Record(room, intent, DateTimeOffset.UtcNow);
        cancellation.ThrowIfCancellationRequested();
        await commits.PublishAsync(local, intent, CancellationToken.None).ConfigureAwait(false);
        checkpoint(recovered);
        CommandRoomCommitTransaction.Clear(local);
        return recovered;
    }

    public async Task<string> VerifyAsync(CommandRoomSetupRecord room, CancellationToken cancellation)
    {
        var local = checkout.Locate(room);
        var head = (await ScopedAsync(local, ["rev-parse", "--verify", "HEAD^{commit}"], cancellation).ConfigureAwait(false)).Trim();
        var branch = (await ScopedAsync(local, ["symbolic-ref", "HEAD"], cancellation).ConfigureAwait(false)).Trim();
        if (!string.Equals(room.Head, head, StringComparison.OrdinalIgnoreCase) || branch != "refs/heads/" + room.Branch)
            throw new IOException("指揮室分支或 HEAD 已在 App 外變更。");
        if (CommandRoomCommitTransaction.Read(local, room.Id) is { } intent)
        {
            if (!string.Equals(intent.Commit, room.Head, StringComparison.OrdinalIgnoreCase))
                throw new IOException("有已確認的提交等待復原。");
            CommandRoomCommitTransaction.Clear(local);
        }
        return local.Folder;
    }

    public async Task<CommandRoomFileReview?> ReviewAsync(CommandRoomSetupRecord room, CommandRoomEdit edit,
        CancellationToken cancellation)
    {
        var path = CommandRoomPath.Normalize(edit.Path);
        if (path != edit.Path) throw new IOException("提案路徑已變更。");
        var work = await VerifyAsync(room, cancellation).ConfigureAwait(false);
        var local = checkout.Locate(room);
        var status = await ScopedAsync(local, ["--literal-pathspecs", "status", "--porcelain=v1",
            "--untracked-files=all", "--ignored=matching", "-z", "--", path], cancellation).ConfigureAwait(false);
        if (status.Length > 0) throw new IOException($"檔案有未提交或被忽略的變更：{path}");
        var before = Read(work, path);
        if (before.Text == edit.Content) return null;
        return new(edit with { Path = path }, before.Hash, before.Text, CommandRoomPath.Risk(edit, before.Text));
    }

    public Task<string> CommitAsync(CommandRoomSetupRecord room, CommandRoomTask task, CommandRoomFileReview review,
        CancellationToken cancellation) => CommitAsync(room, task, review, null, cancellation);

    public Task<string> CommitApprovedAsync(CommandRoomSetupRecord room, CommandRoomTask task, CommandRoomFileReview review,
        Guid approval, CancellationToken cancellation) => CommitAsync(room, task, review, approval, cancellation);

    async Task<string> CommitAsync(CommandRoomSetupRecord room, CommandRoomTask task, CommandRoomFileReview review,
        Guid? approval, CancellationToken cancellation)
    {
        var path = CommandRoomPath.Normalize(review.Edit.Path);
        if (path != review.Edit.Path) throw new IOException("提案路徑已變更。");
        if (review.AppliedHash is null)
        {
            var current = await ReviewAsync(room, review.Edit, cancellation).ConfigureAwait(false);
            if (current is null || current.BeforeHash != review.BeforeHash || current.Risk != review.Risk)
                throw new IOException("提案的檔案內容已變更，請重新派工。");
        }
        var work = await VerifyAsync(room, cancellation).ConfigureAwait(false);
        var local = checkout.Locate(room);
        var source = Read(work, path);
        var hash = review.AppliedHash ?? review.BeforeHash;
        if (source.Hash != hash || (review.AppliedHash is not null && source.Text != review.Edit.Content))
            throw new IOException("提案的檔案內容已變更。");
        if ((await ScopedAsync(local, ["diff", "--cached", "--name-only", "--no-renames", "-z"], cancellation)
            .ConfigureAwait(false)).Length != 0)
            throw new IOException("指揮室已有暫存變更，請先核對 Git 狀態。");

        var intent = await commits.PrepareAsync(local, room, task, review, approval, cancellation).ConfigureAwait(false);
        await commits.PublishAsync(local, intent, CancellationToken.None).ConfigureAwait(false);
        return intent.Commit;
    }

    public async Task<CommandRoomFileReview?> WriteInPlaceAsync(CommandRoomSetupRecord room, CommandRoomEdit edit,
        CommandRoomFileReview? previous, CancellationToken cancellation)
    {
        var path = CommandRoomPath.Normalize(edit.Path);
        var work = await VerifyAsync(room, cancellation).ConfigureAwait(false);
        var source = Read(work, path);
        if (previous is null)
        {
            previous = await ReviewAsync(room, edit with { Path = path }, cancellation).ConfigureAwait(false);
            if (previous is null) return null;
        }
        if (source.Hash != (previous.AppliedHash ?? previous.BeforeHash) || previous.Edit.Path != path)
            throw new IOException("工作區的檔案已變更，請由擁有者處理。");

        var scratch = Directory.CreateTempSubdirectory("airoom-edit-").FullName;
        var journal = Path.Combine(scratch, "apply.json");
        try
        {
            var data = edit.Content is null ? null : Encoding.UTF8.GetBytes(edit.Content);
            if (data is { Length: > 262_144 } || (edit.Content is { } text && (text.Contains('\0') || PrivacyGuard.ContainsSecrets(text))))
                throw new IOException("檔案過大、含非文字資料或可能含有機密。");
            var after = Directory.CreateDirectory(Path.Combine(scratch, "after")).FullName;
            CommandRoomCommitTransaction.WriteCopy(after, path, data);
            cancellation.ThrowIfCancellationRequested();
            Apply(work, path, source.Bytes, after, scratch, journal);
            return new(edit with { Path = path }, previous.BeforeHash, previous.Before, CommandRoomPath.Risk(edit, previous.Before),
                data is null ? "absent" : Convert.ToHexString(SHA256.HashData(data)));
        }
        finally
        {
            if (!File.Exists(journal)) Directory.Delete(scratch, recursive: true);
        }
    }

    static void Apply(string work, string path, byte[]? source, string after, string scratch, string journal)
    {
        var before = Directory.CreateDirectory(Path.Combine(scratch, "before")).FullName;
        CommandRoomCommitTransaction.WriteCopy(before, path, source);
        WorkspaceFileTransaction.Apply(work, before, after, [path], journal);
    }

    internal async Task<string> ScopedAsync(CommandRoomCheckout local, IReadOnlyList<string> arguments, CancellationToken cancellation)
    {
        var result = await git.RunAsync(local.Folder, ["--git-dir", local.GitDirectory, "--work-tree", local.Folder, .. arguments],
            cancellation).ConfigureAwait(false);
        if (result.ExitCode != 0) throw new IOException($"Git 操作失敗。{CommandRoomProtocol.Text(result.Error.Trim(), 400)}");
        return result.Output;
    }

    static (byte[]? Bytes, string? Text, string Hash) Read(string work, string path)
    {
        var file = WorkspaceFileTransaction.ExistingFile(work, path);
        if (file is null) return (null, null, "absent");
        if (new FileInfo(file).Length > 262_144) throw new IOException($"檔案過大，請由擁有者處理：{path}");
        var data = File.ReadAllBytes(file);
        if (Array.IndexOf(data, (byte)0) >= 0) throw new IOException($"此提案只支援文字檔：{path}");
        var text = new UTF8Encoding(false, true).GetString(data);
        if (PrivacyGuard.ContainsSecrets(text)) throw new IOException($"檔案可能含有機密：{path}");
        return (data, text, Convert.ToHexString(SHA256.HashData(data)));
    }
}
