namespace AIROOMCore;

/// <summary>
/// Member-desk working folders, as upstream AIROOM defines them:
/// - the member's **personal folder** is edited in place;
/// - **any other folder** is edited in a per-topic task copy, written back only
///   on request (conflict-checked by WorkspaceStaging).
/// Each round that may write is preceded by a snapshot, so "undo last round"
/// restores the working folder and, if that round was already written back,
/// the original files too.
/// </summary>
public sealed class DeskWorkspace
{
    const string ManifestName = "written-paths.json";

    public string Root { get; }
    public WorkspaceStaging Staging { get; }

    public DeskWorkspace(string root)
    {
        Root = Path.GetFullPath(root);
        Directory.CreateDirectory(Root);
        Staging = new WorkspaceStaging(Path.Combine(Root, "copies"));
    }

    public string PersonalFolder(MemberID agent)
    {
        var folder = Path.Combine(Root, "members", agent.Handle, "home");
        Directory.CreateDirectory(folder);
        return folder;
    }

    public bool HasCopy(Guid topic) => Directory.Exists(Staging.WorkingDirectory(topic));

    /// <summary>The folder the CLI works in for this topic (creating the task copy on first use).</summary>
    public string WorkingFolder(Guid topic, MemberID agent, string original)
    {
        EnsureNoRecovery(topic);
        if (string.IsNullOrEmpty(original)) return PersonalFolder(agent);
        if (HasCopy(topic)) return Staging.WorkingDirectory(topic);
        return Staging.Prepare(topic, original);
    }

    public List<FileChange> Changes(Guid topic) =>
        HasCopy(topic) ? Staging.Changes(topic) : [];

    // MARK: Rounds and undo

    string RoundDirectory(Guid topic) => Path.Combine(Root, "rounds", topic.ToString("D"));

    public bool CanUndo(Guid topic)
    {
        var round = RoundDirectory(topic);
        return File.Exists(Path.Combine(round, "ready"))
            && (Directory.Exists(Path.Combine(round, "baseline"))
                || Directory.Exists(Path.Combine(round, "personal-after")));
    }

    void EnsureNoRecovery(Guid topic)
    {
        var journal = new[]
        {
            Path.Combine(Staging.StageDirectory(topic), "write-back.json"),
            Path.Combine(RoundDirectory(topic), "undo.json"),
            Path.Combine(RoundDirectory(topic), "undo-work.json"),
            Path.Combine(RoundDirectory(topic), "undo-baseline.json"),
        }.FirstOrDefault(File.Exists);
        if (journal is not null) throw WorkspaceError.UnsafeFile($"上次操作仍待回復：{journal}");
    }

    /// <summary>Snapshot before a writing round; replaces the previous round's snapshot.</summary>
    public void BeginRound(Guid topic, MemberID agent, string original, CancellationToken cancellation = default)
    {
        cancellation.ThrowIfCancellationRequested();
        EnsureNoRecovery(topic);
        var round = RoundDirectory(topic);
        if (Directory.Exists(round))
        {
            if (CanUndo(topic)) Directory.Delete(round, recursive: true);
            else Directory.Move(round, Path.Combine(Path.GetDirectoryName(round)!, $"retained-{topic:N}-{Guid.NewGuid():N}"));
        }
        Directory.CreateDirectory(round);
        if (string.IsNullOrEmpty(original))
        {
            CopyDirectory(PersonalFolder(agent), Path.Combine(round, "work"), cancellation);
        }
        else
        {
            if (!HasCopy(topic)) Staging.Prepare(topic, original, cancellation);
            CopyDirectory(Staging.WorkingDirectory(topic), Path.Combine(round, "work"), cancellation);
            CopyDirectory(Staging.BaselineDirectory(topic), Path.Combine(round, "baseline"), cancellation);
        }
        File.WriteAllText(Path.Combine(round, "ready"), "");
    }

    public void CompleteRound(Guid topic, MemberID agent, string original)
    {
        if (!string.IsNullOrEmpty(original)) return;
        var round = RoundDirectory(topic);
        var staged = Path.Combine(round, "personal-after-next");
        CopyDirectory(PersonalFolder(agent), staged);
        Directory.Move(staged, Path.Combine(round, "personal-after"));
    }

    /// <summary>
    /// Writes the copy's changes back to the original folder, then treats the
    /// written state as the new baseline so later rounds diff from here.
    /// </summary>
    public List<FileChange> Apply(Guid topic, string original)
    {
        EnsureNoRecovery(topic);
        var folder = Path.GetFullPath(original);
        var manifest = Path.Combine(RoundDirectory(topic), ManifestName);
        var previous = File.Exists(manifest) ? File.ReadAllText(manifest) : null;
        return Staging.Apply(topic, folder, applied =>
        {
            if (applied.Count == 0) return;
            if (!CanUndo(topic))
            {
                Staging.Rebaseline(topic);
                return;
            }
            var known = previous is null ? [] : CoreJson.Deserialize<List<string>>(previous);
            var paths = known.Concat(applied.Select(change => change.Path)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            WriteManifest(manifest, CoreJson.Serialize(paths));
            try { Staging.Rebaseline(topic); }
            catch
            {
                if (previous is null) File.Delete(manifest);
                else WriteManifest(manifest, previous);
                throw;
            }
        });
    }

    static void WriteManifest(string path, string text)
    {
        var temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllText(temporary, text);
            File.Move(temporary, path, overwrite: true);
        }
        finally { File.Delete(temporary); }
    }

    /// <summary>
    /// Restores the state from before the last writing round. If that round was
    /// already written back, the original files are restored as well — but only
    /// when they still hold exactly what AIROOM wrote.
    /// </summary>
    public void UndoRound(Guid topic, MemberID agent, string original)
    {
        EnsureNoRecovery(topic);
        var round = RoundDirectory(topic);
        if (!CanUndo(topic)) throw WorkspaceError.InvalidPhase;
        var journal = Path.Combine(round, "undo.json");
        var workBefore = Path.Combine(round, "work");
        var manifest = Path.Combine(round, ManifestName);
        if (string.IsNullOrEmpty(original))
        {
            var after = Path.Combine(round, "personal-after");
            WorkspaceFileTransaction.Apply(PersonalFolder(agent), after, workBefore,
                FilesUnder(workBefore).Union(FilesUnder(after), StringComparer.OrdinalIgnoreCase).ToList(), journal);
        }
        else
        {
            var baselineBefore = Path.Combine(round, "baseline");
            var paths = File.Exists(manifest) ? CoreJson.Deserialize<List<string>>(File.ReadAllText(manifest)) : [];
            var work = Staging.WorkingDirectory(topic);
            var baseline = Staging.BaselineDirectory(topic);
            var workJournal = Path.Combine(round, "undo-work.json");
            var baselineJournal = Path.Combine(round, "undo-baseline.json");
            var currentWork = Path.Combine(round, $"undo-work-{Guid.NewGuid():N}");
            var currentBaseline = Path.Combine(round, $"undo-baseline-{Guid.NewGuid():N}");
            CopyDirectory(work, currentWork);
            CopyDirectory(baseline, currentBaseline);
            try
            {
                WorkspaceFileTransaction.Apply(Path.GetFullPath(original), currentBaseline, baselineBefore, paths, journal,
                    () => WorkspaceFileTransaction.Apply(baseline, currentBaseline, baselineBefore,
                        FilesUnder(currentBaseline).Union(FilesUnder(baselineBefore), StringComparer.OrdinalIgnoreCase).ToList(),
                        baselineJournal, () => WorkspaceFileTransaction.Apply(work, currentWork, workBefore,
                            FilesUnder(currentWork).Union(FilesUnder(workBefore), StringComparer.OrdinalIgnoreCase).ToList(), workJournal)));
            }
            finally
            {
                if (!File.Exists(journal) && !File.Exists(baselineJournal) && !File.Exists(workJournal))
                {
                    Directory.Delete(currentWork, recursive: true);
                    Directory.Delete(currentBaseline, recursive: true);
                }
            }
        }
        Directory.Delete(round, recursive: true);
    }

    /// <summary>Drops the task copy (and any undo snapshot). The original is untouched.</summary>
    public void Discard(Guid topic)
    {
        EnsureNoRecovery(topic);
        Staging.Discard(topic);
        var round = RoundDirectory(topic);
        if (Directory.Exists(round)) Directory.Delete(round, recursive: true);
    }

    static void CopyDirectory(string source, string destination, CancellationToken cancellation = default)
    {
        Directory.CreateDirectory(destination);
        foreach (var relative in FilesUnder(source))
        {
            cancellation.ThrowIfCancellationRequested();
            var file = WorkspaceFileTransaction.ExistingFile(source, relative) ?? throw WorkspaceError.Missing(relative);
            var target = Path.Combine(destination, relative);
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            File.Copy(file, target, overwrite: false);
        }
    }

    static IEnumerable<string> FilesUnder(string root) => Directory.EnumerateFiles(root, "*", new EnumerationOptions
    {
        RecurseSubdirectories = true,
        IgnoreInaccessible = false,
        AttributesToSkip = FileAttributes.ReparsePoint,
    }).Select(file => Path.GetRelativePath(root, file));
}
