using System.Collections.Concurrent;
using System.Diagnostics;
using System.Text;
using System.Text.Json;

namespace AIROOMCore;

/// <summary>
/// One-shot CLI bridge. Does not depend on a shell, Node, or CLI internals.
/// It intentionally does not claim equivalence to AIROOM's original persistent
/// sessions. The prompt is transmitted through stdin, never as an argument
/// visible to other processes.
/// </summary>
public sealed class CliProcessRunner(TimeSpan? codexInactivity = null)
{
    const int MaxStderrBytes = 32_768;
    const long MaxSingleLineBytes = 4 * 1024 * 1024;

    readonly object gate = new();
    readonly Dictionary<MemberID, (Executor Executor, string Model, string Effort)> memberDefaults = [];
    readonly ConcurrentDictionary<Guid, CancellationTokenSource> activeCalls = [];
    readonly ConcurrentDictionary<string, SemaphoreSlim> deepSeekStages = new(StringComparer.OrdinalIgnoreCase);
    readonly string deepSeekRun = Guid.NewGuid().ToString("N");

    /// <summary>Receives one attempt, at most one delivered, then completed /
    /// notSent / unknown for every request. Called from background threads.</summary>
    public Action<MemberID, CallEvent>? Observer { get; set; }

    /// <summary>Each member's program, default model and effort (used where a call doesn't choose).</summary>
    public void SetDefaults(MemberID agent, Executor? executor, string model, string effort)
    {
        lock (gate)
        {
            memberDefaults.TryGetValue(agent, out var existing);
            var resolved = executor
                ?? (existing.Executor != default ? existing.Executor : agent.BuiltInExecutor)
                ?? Executor.Claude;
            memberDefaults[agent] = (resolved, model, effort);
        }
    }

    (Executor, string, string) Defaults(MemberID agent)
    {
        lock (gate)
        {
            if (memberDefaults.TryGetValue(agent, out var existing)) return existing;
        }
        return (agent.BuiltInExecutor ?? Executor.Claude, "", "");
    }

    /// <summary>The program a member runs on.</summary>
    public Executor ExecutorFor(MemberID agent) => Defaults(agent).Item1;

    public async Task<string> RunAsync(
        Guid? id = null, MemberID agent = default, string prompt = "", NativeSettings? settings = null,
        string fallbackWorkspace = "", ExecutionAccess access = ExecutionAccess.ReadOnly,
        CLIRunOptions? options = null, Action<string>? onUpdate = null, CancellationToken cancellationToken = default)
    {
        var result = await RunDetailedAsync(id ?? Guid.NewGuid(), agent, prompt, settings ?? new NativeSettings(),
            fallbackWorkspace, access, options, onUpdate, cancellationToken);
        return result.Text;
    }

    /// <summary>Like RunAsync, with per-topic model/effort, image/PDF attachments,
    /// and the model the CLI reported back.</summary>
    public async Task<CLIRunResult> RunDetailedAsync(
        Guid id, MemberID agent, string prompt, NativeSettings settings,
        string fallbackWorkspace, ExecutionAccess access = ExecutionAccess.ReadOnly,
        CLIRunOptions? options = null, Action<string>? onUpdate = null, CancellationToken cancellationToken = default)
    {
        using var cancellation = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        if (!activeCalls.TryAdd(id, cancellation)) throw NativeCLIError.ProcessFailed("這個執行識別碼仍在使用。");
        try
        {
            return await RunWithRecoveryAsync(agent, prompt, settings, fallbackWorkspace, access,
                options, onUpdate, cancellation.Token);
        }
        finally { activeCalls.TryRemove(id, out _); }
    }

    async Task<CLIRunResult> RunWithRecoveryAsync(
        MemberID agent, string prompt, NativeSettings settings, string fallbackWorkspace,
        ExecutionAccess access, CLIRunOptions? options, Action<string>? onUpdate, CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        if (string.IsNullOrWhiteSpace(prompt) || prompt.Length > CommandPlan.MaxPromptCharacters)
        {
            throw NativeCLIError.InvalidPrompt;
        }
        PrivacyGuard.ValidatePrompt(prompt);
        var (executor, defaultModel, defaultEffort) = Defaults(agent);
        var effective = (options ?? new CLIRunOptions()).Inheriting(defaultModel, defaultEffort);
        try
        {
            return await RunObservedAsync(agent, executor, prompt, settings, fallbackWorkspace, access, effective, onUpdate, cancellationToken);
        }
        catch (SessionUnavailable)
        {
            cancellationToken.ThrowIfCancellationRequested();
            // The earlier conversation is gone and the model was never reached:
            // start a new one with the full prompt. Any other error is not retried.
            if (effective.Session is null) throw;
            var fresh = new CLIRunOptions(effective.Model, effective.Effort, effective.Attachments,
                new SessionPlan(null, effective.Session.FallbackPrompt));
            return await RunWithRecoveryAsync(agent, effective.Session.FallbackPrompt, settings,
                fallbackWorkspace, access, fresh, onUpdate, cancellationToken);
        }
    }

    async Task<CLIRunResult> RunObservedAsync(
        MemberID agent, Executor executor, string prompt, NativeSettings settings,
        string fallbackWorkspace, ExecutionAccess access, CLIRunOptions options,
        Action<string>? onUpdate, CancellationToken cancellationToken)
    {
        var observer = Observer;
        var delivered = false;
        observer?.Invoke(agent, CallEvent.Attempt);
        try
        {
            var result = await PerformAsync(agent, executor, prompt, settings, fallbackWorkspace,
                access, options, () => { if (!delivered) { delivered = true; observer?.Invoke(agent, CallEvent.Delivered); } },
                onUpdate, cancellationToken);
            observer?.Invoke(agent, CallEvent.Completed);
            return result with { Resumed = options.Session?.ResumeID is { Length: > 0 } };
        }
        catch (SessionUnavailable)
        {
            // The model was not reached: sent but refused before it.
            if (delivered) observer?.Invoke(agent, CallEvent.NotReached);
            throw;
        }
        catch (OperationCanceledException)
        {
            observer?.Invoke(agent, delivered ? CallEvent.Unknown : CallEvent.NotSent);
            throw;
        }
        catch
        {
            // Sent but unconfirmed is "unknown": it may have been processed.
            observer?.Invoke(agent, delivered ? CallEvent.Unknown : CallEvent.NotSent);
            throw;
        }
    }

    async Task<CLIRunResult> PerformAsync(
        MemberID agent, Executor executor, string prompt, NativeSettings settings,
        string fallbackWorkspace, ExecutionAccess access, CLIRunOptions options,
        Action delivered, Action<string>? onUpdate, CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        if (!executor.AcceptsFiles() && options.Attachments.Count > 0)
        {
            throw AttachmentError.FilesNotSupported(options.Attachments[0].Attachment.FileName);
        }
        var binary = CommandPlan.ResolveExecutable(executor, settings)
            ?? throw NativeCLIError.ExecutableMissing(executor.ExecutableName());
        var requestedCwd = CommandPlan.WorkingDirectory(settings, fallbackWorkspace);

        // DSH ties resumed sessions to the working path. Rebuild the filtered copy at the same
        // path for this runner. Concurrent calls for that member and source take turns.
        string? stageKey = executor == Executor.DeepSeek && options.Session is not null
            && access is not (ExecutionAccess.StagedWrite or ExecutionAccess.CommandRoomWrite)
            ? Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(
                Encoding.UTF8.GetBytes(agent.RawValue + "\n" + requestedCwd.ToUpperInvariant()))) : null;
        var stageGate = stageKey is null ? null : deepSeekStages.GetOrAdd(stageKey, _ => new SemaphoreSlim(1));
        if (stageGate is not null) await stageGate.WaitAsync(cancellationToken).ConfigureAwait(false);
        string? scratch = null;
        try
        {
            var actualCwd = requestedCwd;
            List<string>? withheld = access == ExecutionAccess.Scratch ? [] : null;
            if (access is not (ExecutionAccess.StagedWrite or ExecutionAccess.CommandRoomWrite))
            {
                scratch = Path.Combine(Path.GetTempPath(), stageKey is null ? "airoom-turn-" + Guid.NewGuid().ToString("D")
                    : "airoom-dsh-turn-" + deepSeekRun + "-" + stageKey);
                var copy = new WorkspaceStaging(scratch);
                var stageID = stageKey is null ? Guid.NewGuid() : Guid.Empty;
                actualCwd = copy.PrepareTemporary(stageID, requestedCwd, cancellationToken, withheld);
            }
            cancellationToken.ThrowIfCancellationRequested();
            var result = await ExecuteAsync(executor, binary, actualCwd, requestedCwd, prompt, access,
                options, delivered, onUpdate, cancellationToken).ConfigureAwait(false);
            if (executor == Executor.Antigravity
                && Antigravity.LostConversation(options.Session?.ResumeID, result.SessionID))
            {
                // agy started a fresh conversation instead of continuing the original one.
                throw new SessionUnavailable();
            }
            return withheld is null ? result : result with { WithheldFiles = withheld };
        }
        finally
        {
            if (scratch is not null) TryDelete(scratch);
            stageGate?.Release();
        }
    }

    async Task<CLIRunResult> ExecuteAsync(
        Executor executor, string binary, string cwd, string sourceFolder, string prompt,
        ExecutionAccess access, CLIRunOptions options, Action delivered,
        Action<string>? onUpdate, CancellationToken cancellationToken)
    {
        if (executor == Executor.ZCode)
        {
            // The app-server speaks its own stdio protocol: zcode.cjs on a
            // plain Node (v22+) or, failing that, the desktop's own executable,
            // account config pushed per run, model auth answered as an interaction.
            var auth = ZCode.LoadAuth()
                ?? throw NativeCLIError.ProcessFailed("ZCode 需要先安裝並登入桌面版（找不到 ~/.zcode/v2/credentials.json）");
            var runtime = ZCode.ResolveRuntime(binary)
                ?? throw NativeCLIError.ProcessFailed("ZCode 的 CLI 需要 Node.js 22 以上，或安裝 ZCode 桌面版");
            var modelId = options.Model.Length > 0 ? options.Model : ZCode.DefaultModelId;
            var reasoning = options.Effort.Length > 0 ? options.Effort : "max";
            var zcodeResult = await ZCodeAppServerClient.RunAsync(runtime, binary, auth, prompt, cwd, access, modelId,
                reasoning, options.Session?.ResumeID, delivered, onUpdate, cancellationToken);
            return zcodeResult with { Resumed = options.Session?.ResumeID is { Length: > 0 } };
        }

        using var patch = executor == Executor.DeepSeek ? new DeepSeekPatch(options.Model) : null;
        var arguments = CommandPlan.Arguments(executor, access, options, sourceFolder, patch?.Path);
        if (executor == Executor.DeepSeek && DeepSeekHarness.InstalledNodeLauncher(binary) is { } script)
        {
            arguments.Insert(0, script);
            binary = DeepSeekHarness.ResolveNode();
        }
        var startInfo = BuildStartInfo(binary, arguments, cwd);
        if (access is ExecutionAccess.Scratch or ExecutionAccess.CommandRoomRead or ExecutionAccess.CommandRoomWrite || executor == Executor.DeepSeek)
            startInfo.Environment.Clear();
        foreach (var pair in PrivacyGuard.CliEnvironment(
                     Environment.GetEnvironmentVariables().Cast<System.Collections.DictionaryEntry>()
                         .ToDictionary(e => (string)e.Key, e => e.Value as string ?? ""), binary))
        {
            startInfo.Environment[pair.Key] = pair.Value;
        }

        if (executor == Executor.DeepSeek)
        {
            startInfo.Environment["DSH_PERMISSION_MODE"] = DeepSeekHarness.PermissionMode(access);
            startInfo.Environment["DSH_TELEMETRY_DISABLED"] = "1";
            if (DeepSeekHarness.ConfiguredHome() is { } home) startInfo.Environment["DSH_HOME"] = home;
        }
        using var idle = executor == Executor.Codex ? new CancellationTokenSource() : null;
        var idleLimit = codexInactivity ?? TimeSpan.FromMinutes(5);
        using var linked = idle is null ? null : CancellationTokenSource.CreateLinkedTokenSource(idle.Token, cancellationToken);
        var operationToken = linked?.Token ?? cancellationToken;
        cancellationToken.ThrowIfCancellationRequested();
        using var process = new Process { StartInfo = startInfo };
        if (!process.Start()) throw NativeCLIError.ProcessFailed($"{executor.ShortName()} 無法啟動");
        try
        {
            idle?.CancelAfter(idleLimit);
            var parser = new CliEventAccumulator(executor);
            var stderrTask = process.StandardError.ReadToEndAsync(operationToken);
            var readTask = PumpStdoutAsync(process, parser, onUpdate, operationToken, idle, idleLimit);
            // Prompt is transmitted through stdin, not as an argument visible to other processes.
            var input = executor == Executor.Antigravity ? Antigravity.UserMessage(prompt)
                : options.Attachments.Count > 0 ? ClaudeStreamInput.UserMessage(prompt, options.Attachments)
                : Encoding.UTF8.GetBytes(prompt);
            IOException? inputError = null;
            try
            {
                operationToken.ThrowIfCancellationRequested();
                await process.StandardInput.BaseStream.WriteAsync(input, operationToken);
                delivered();
                process.StandardInput.Close();
            }
            catch (IOException error) { inputError = error; }

            await readTask.WaitAsync(operationToken);
            await process.WaitForExitAsync(operationToken);
            var stderrText = await stderrTask.WaitAsync(operationToken);
            operationToken.ThrowIfCancellationRequested();

            if (process.ExitCode != 0 || parser.Failure is not null || inputError is not null)
            {
                if (options.Session?.ResumeID is { Length: > 0 }
                    && (stderrText.Contains("No conversation found", StringComparison.OrdinalIgnoreCase)
                        || parser.EndedBeforeModel && parser.Text.Length == 0
                        || executor == Executor.DeepSeek && parser.SessionID is null && DeepSeekHarness.UnknownSession(stderrText)))
                {
                    throw new SessionUnavailable();
                }
                var message = parser.Failure ?? (string.IsNullOrWhiteSpace(stderrText) ? inputError?.Message ?? "" : stderrText.Trim());
                throw NativeCLIError.ProcessFailed(
                    $"{executor.ShortName()} 執行失敗（exit {process.ExitCode}）：{PrivacyGuard.Redact(message).Truncate(2_000)}");
            }
            if (string.IsNullOrWhiteSpace(parser.Text))
            {
                var detail = stderrText.Trim();
                throw NativeCLIError.NoResponse(executor.ShortName())
                    .With(detail.Length > 0 ? $"（{PrivacyGuard.Redact(detail).Truncate(300)}）" : "");
            }
            return new CLIRunResult(PrivacyGuard.Redact(parser.Text), parser.Model, parser.SessionID);
        }
        catch (OperationCanceledException) when (idle?.IsCancellationRequested == true && !cancellationToken.IsCancellationRequested)
        {
            throw NativeCLIError.ProcessFailed("Codex 持續未回傳任何進度，已停止這一輪。");
        }
        finally
        {
            if (!process.HasExited)
            {
                try
                {
                    process.Kill(entireProcessTree: true);
                    await process.WaitForExitAsync(CancellationToken.None).WaitAsync(TimeSpan.FromSeconds(5));
                }
                catch (Exception error) when (error is InvalidOperationException or System.ComponentModel.Win32Exception or TimeoutException)
                { /* already exited, or Windows refused to terminate the process */ }
            }
        }
    }

    /// <summary>Reads stdout lines until EOF, emitting parsed text as it arrives.
    /// Bound untrusted output if a program never emits a newline.</summary>
    async Task PumpStdoutAsync(Process process, CliEventAccumulator parser, Action<string>? onUpdate,
                               CancellationToken cancellationToken, CancellationTokenSource? idle, TimeSpan idleLimit)
    {
        var buffer = new List<byte>(64 * 1024);
        var stream = process.StandardOutput.BaseStream;
        var chunk = new byte[8192];
        while (true)
        {
            var read = await stream.ReadAsync(chunk, cancellationToken);
            if (read == 0) break;
            idle?.CancelAfter(idleLimit);
            buffer.AddRange(chunk[..read]);
            int newline;
            while ((newline = buffer.IndexOf((byte)0x0A)) >= 0)
            {
                var line = Encoding.UTF8.GetString(buffer.Take(newline).ToArray());
                buffer.RemoveRange(0, newline + 1);
                Emit(parser, line, onUpdate);
            }
            if (buffer.Count > MaxSingleLineBytes)
            {
                try { process.Kill(entireProcessTree: true); } catch { /* already gone */ }
                throw NativeCLIError.ProcessFailed("CLI 輸出單行過長，已停止執行");
            }
        }
        if (buffer.Count > 0)
        {
            Emit(parser, Encoding.UTF8.GetString(buffer.ToArray()), onUpdate);
        }
    }

    static void Emit(CliEventAccumulator parser, string line, Action<string>? onUpdate)
    {
        if (parser.Consume(line) is { } text)
        {
            onUpdate?.Invoke(PrivacyGuard.Redact(text));
        }
    }

    sealed class DeepSeekPatch : IDisposable
    {
        public string Path { get; } = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "airoom-dsh-" + Guid.NewGuid().ToString("N") + ".yml");

        public DeepSeekPatch(string model)
        {
            using var file = new FileStream(Path, FileMode.CreateNew, FileAccess.Write, FileShare.None);
            file.Write(Encoding.UTF8.GetBytes(DeepSeekHarness.Patch(model)));
        }

        public void Dispose()
        {
            try { File.Delete(Path); } catch (IOException) { }
        }
    }

    static ProcessStartInfo BuildStartInfo(string binary, List<string> arguments, string cwd)
    {
        var extension = Path.GetExtension(binary).ToLowerInvariant();
        var startInfo = new ProcessStartInfo
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            WorkingDirectory = cwd,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
        };
        if (extension is ".cmd" or ".bat")
        {
            // npm-style shims must run through the shell; `call` returns the
            // shim's own exit code instead of cmd.exe's.
            startInfo.FileName = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.System), "cmd.exe");
            startInfo.Arguments = "/d /c call \"" + binary + "\" " + string.Join(' ', arguments.Select(QuoteArgument));
        }
        else
        {
            startInfo.FileName = binary;
            foreach (var argument in arguments) startInfo.ArgumentList.Add(argument);
        }
        return startInfo;
    }

    static string QuoteArgument(string argument) => '"' + argument.Replace("\"", "\\\"") + '"';

    static void TryDelete(string? directory)
    {
        if (directory is null) return;
        try { Directory.Delete(directory, recursive: true); } catch { /* best effort */ }
    }

    /// <summary>
    /// Asks Claude Code for its model catalog through the SDK `initialize`
    /// control request. No user message is sent and no tokens are spent.
    /// </summary>
    public async Task<List<ModelChoice>> ClaudeModelsAsync(NativeSettings settings, int timeoutMilliseconds = 10_000)
    {
        var binary = CommandPlan.ResolveExecutable(Executor.Claude, settings)
            ?? throw NativeCLIError.ExecutableMissing("claude");
        var arguments = new List<string>
        {
            "-p", "--verbose", "--input-format", "stream-json", "--output-format", "stream-json",
            "--tools", "", "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}",
        };
        var startInfo = BuildStartInfo(binary, arguments, Path.GetTempPath());
        foreach (var pair in PrivacyGuard.CliEnvironment(
                     Environment.GetEnvironmentVariables().Cast<System.Collections.DictionaryEntry>()
                         .ToDictionary(e => (string)e.Key, e => e.Value as string ?? ""), binary))
        {
            startInfo.Environment[pair.Key] = pair.Value;
        }
        using var process = new Process { StartInfo = startInfo };
        if (!process.Start()) throw NativeCLIError.ProcessFailed("Claude 無法啟動");
        var requestID = Guid.NewGuid().ToString("D");
        var request = JsonSerializer.Serialize(new
        {
            type = "control_request",
            request_id = requestID,
            request = new { subtype = "initialize" },
        }) + "\n";
        await process.StandardInput.BaseStream.WriteAsync(Encoding.UTF8.GetBytes(request));
        process.StandardInput.Close();

        var lines = ChannelOfLines(process.StandardOutput.BaseStream);
        var deadline = TimeSpan.FromMilliseconds(timeoutMilliseconds);
        using var timeout = new CancellationTokenSource(deadline);
        while (true)
        {
            string? line;
            try
            {
                line = await ReadLineAsync(lines, timeout.Token);
            }
            catch (OperationCanceledException)
            {
                try { process.Kill(entireProcessTree: true); } catch { /* already gone */ }
                throw NativeCLIError.ProcessFailed("讀取模型清單逾時");
            }
            if (line is null) break;
            try
            {
                using var document = JsonDocument.Parse(line);
                var root = document.RootElement;
                if (root.ValueKind != JsonValueKind.Object
                    || !root.TryGetProperty("type", out var type) || type.GetString() != "control_response"
                    || !root.TryGetProperty("response", out var response) || response.ValueKind != JsonValueKind.Object
                    || !response.TryGetProperty("request_id", out var responseID)
                    || responseID.GetString() != requestID)
                {
                    continue;
                }
                if (response.TryGetProperty("response", out var inner) && inner.ValueKind == JsonValueKind.Object
                    && inner.TryGetProperty("models", out var models) && models.ValueKind == JsonValueKind.Array)
                {
                    return ModelCatalog.ClaudeModelsFrom(models.Clone());
                }
                return [];
            }
            catch (JsonException)
            {
                // not the frame we are waiting for
            }
        }
        try { process.Kill(entireProcessTree: true); } catch { /* already gone */ }
        throw NativeCLIError.ProcessFailed("讀取模型清單失敗");
    }

    /// <summary>Cancels preparation and the CLI turn; process cleanup is best effort.</summary>
    public bool Cancel(Guid id)
    {
        if (activeCalls.TryGetValue(id, out var cancellation))
        {
            try { cancellation.Cancel(); return true; }
            catch (ObjectDisposedException) { return false; }
        }
        return false;
    }

    public void CancelAll()
    {
        foreach (var id in activeCalls.Keys) Cancel(id);
    }

    // -- line channel helpers -------------------------------------------------

    static System.Threading.Channels.Channel<string> ChannelOfLines(Stream stream)
    {
        var channel = System.Threading.Channels.Channel.CreateUnbounded<string>(new System.Threading.Channels.UnboundedChannelOptions
        {
            SingleReader = true,
        });
        _ = Task.Run(async () =>
        {
            var builder = new StringBuilder();
            var buffer = new byte[8192];
            try
            {
                while (await stream.ReadAsync(buffer) is { } read && read > 0)
                {
                    builder.Append(Encoding.UTF8.GetString(buffer, 0, read));
                    while (true)
                    {
                        var text = builder.ToString();
                        var newline = text.IndexOf('\n');
                        if (newline < 0) break;
                        channel.Writer.TryWrite(text[..newline].TrimEnd('\r'));
                        builder.Clear();
                        builder.Append(text[(newline + 1)..]);
                    }
                }
                var rest = builder.ToString();
                if (rest.Length > 0) channel.Writer.TryWrite(rest);
            }
            catch
            {
                // stream closed
            }
            channel.Writer.Complete();
        });
        return channel;
    }

    static async Task<string?> ReadLineAsync(System.Threading.Channels.Channel<string> channel, CancellationToken cancellationToken)
    {
        var reader = channel.Reader;
        if (await reader.WaitToReadAsync(cancellationToken) && reader.TryRead(out var line)) return line;
        return null;
    }
}

file static class StringExtensions
{
    public static string Truncate(this string text, int max) =>
        text.Length <= max ? text : text[..max];
}
