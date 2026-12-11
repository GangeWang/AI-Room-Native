using System.Text;

namespace AIROOMCore;

/// <summary>Builds the first commit from the existing filtered workspace inventory.</summary>
internal sealed class CommandRoomGitInitializer(ICommandRoomGit git)
{
    public async Task<CommandRoomRepository> InitializeAsync(string root, CancellationToken cancellation)
    {
        var temp = Directory.CreateTempSubdirectory("airoom-init-").FullName;
        try
        {
            var stage = new WorkspaceStaging(temp);
            var id = Guid.NewGuid();
            var filtered = stage.Prepare(id, root, cancellation);
            var eligible = Directory.EnumerateFiles(filtered, "*", SearchOption.AllDirectories)
                .Select(path => CommandRoomPath.Normalize(Path.GetRelativePath(filtered, path))).ToArray();
            if (Path.Exists(Path.Combine(root, ".git"))) throw new IOException("資料夾已經有 Git 紀錄。");
            await CheckAsync(root, ["init", "--quiet", "--template="], cancellation).ConfigureAwait(false);
            var info = Directory.CreateDirectory(Path.Combine(root, ".git", "info")).FullName;
            WorkspaceFileTransaction.RequirePlainDirectory(info);
            var exclude = Path.Combine(info, "exclude");
            if (Path.Exists(exclude)) throw new IOException("Git 排除清單已存在，已保留原檔案。");
            await using (var output = new FileStream(exclude, FileMode.CreateNew, FileAccess.Write, FileShare.Read))
            {
                var lines = stage.Withheld(id).Select(path => path.Replace('\\', '/'))
                    .Where(path => !path.Any(char.IsControl))
                    .Select(path => "/" + string.Concat(path.Select(c => "\\*?[]!# ".Contains(c) ? "\\" + c : c.ToString())));
                var data = Encoding.UTF8.GetBytes("# Excluded by AI Room\n/.airoom-wip/\n" + string.Join('\n', lines) + "\n");
                await output.WriteAsync(data, cancellation).ConfigureAwait(false);
            }

            var untracked = (await CheckAsync(root, ["ls-files", "--others", "--exclude-standard", "-z"], cancellation)
                .ConfigureAwait(false)).Split('\0', StringSplitOptions.RemoveEmptyEntries).ToHashSet(StringComparer.Ordinal);
            var selected = eligible.Where(untracked.Contains).ToArray();
            foreach (var path in selected)
            {
                var actual = WorkspaceFileTransaction.ExistingFile(root, path);
                var expected = WorkspaceFileTransaction.ExistingFile(filtered, path);
                if (!WorkspaceStaging.EqualFiles(actual, expected))
                    throw new IOException("檔案在初始化前已變更，請檢查 Git 暫存區。");
            }
            foreach (var group in selected.Chunk(48))
                await CheckAsync(root, ["--literal-pathspecs", "add", "--", .. group], cancellation).ConfigureAwait(false);
            // Validate the immutable tree rather than rereading a mutable index before commit-tree.
            var tree = (await CheckAsync(root, ["write-tree"], cancellation).ConfigureAwait(false)).Trim();
            var entries = (await CheckAsync(root, ["ls-tree", "-rz", tree], cancellation).ConfigureAwait(false))
                .Split('\0', StringSplitOptions.RemoveEmptyEntries);
            var blobs = new Dictionary<string, string>(StringComparer.Ordinal);
            foreach (var entry in entries)
            {
                var tab = entry.IndexOf('\t');
                var metadata = tab > 0 ? entry[..tab].Split(' ') : [];
                if (metadata.Length != 3 || metadata[1] != "blob" || metadata[0] is not ("100644" or "100755")
                    || !blobs.TryAdd(entry[(tab + 1)..], metadata[2]))
                    throw new IOException("Git 暫存區含有未核對的檔案類型。");
            }
            if (!blobs.Keys.ToHashSet(StringComparer.Ordinal).SetEquals(selected))
                throw new IOException("Git 暫存區不符合初始化的檔案清單。");
            foreach (var path in selected)
            {
                var snapshot = Path.Combine(filtered, path);
                var hash = (await CheckAsync(filtered, ["hash-object", "--no-filters", "--", snapshot], cancellation).ConfigureAwait(false)).Trim();
                if (blobs[path] != hash) throw new IOException($"Git 暫存內容與確認的檔案不同：{path}");
            }
            var commit = (await CheckAsync(root, ["-c", "user.name=AI Room", "-c", "user.email=airoom@localhost",
                "-c", "commit.gpgsign=false", "commit-tree", tree, "-m", "AI Room: initial commit"],
                cancellation).ConfigureAwait(false)).Trim();
            await CheckAsync(root, ["update-ref", "HEAD", commit, new string('0', commit.Length)], cancellation)
                .ConfigureAwait(false);
            return new(root, commit);
        }
        finally
        {
            Directory.Delete(temp, recursive: true);
        }
    }

    async Task<string> CheckAsync(string folder, IReadOnlyList<string> arguments, CancellationToken cancellation)
    {
        var result = await git.RunAsync(folder, arguments, cancellation).ConfigureAwait(false);
        if (result.ExitCode != 0)
            throw new IOException($"Git 初始化失敗。{CommandRoomProtocol.Text(result.Error.Trim(), 500)}");
        return result.Output;
    }
}
