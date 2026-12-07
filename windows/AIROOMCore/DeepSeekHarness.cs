using System.Text.Json;

namespace AIROOMCore;

/// <summary>Native Windows launcher for the official DSH headless profile.</summary>
public static class DeepSeekHarness
{
    static readonly string[] MissingSessionMessages = ["unknown", "not found", "no such", "was recorded in"];

    public static readonly ModelChoice[] Models =
    [
        new("deepseek-flash", "DeepSeek-V4.1-Flash", [], IsDefault: true),
        new("deepseek-v4-pro", "DeepSeek-V4-Pro", []),
    ];

    public static List<string> Arguments(ExecutionAccess access, CLIRunOptions options, string? patch)
    {
        var arguments = new List<string> { "--profile", "headless" };
        if (patch is not null) arguments.AddRange(["--patch", patch]);
        arguments.AddRange(["--json", "--permission-mode", PermissionMode(access), "--approval-policy", "never"]);
        if (options.Session?.ResumeID is { Length: > 0 } resume) arguments.AddRange(["--session-id", resume]);
        arguments.Add("-");
        return arguments;
    }

    public static string PermissionMode(ExecutionAccess access) => access.AllowsWrites() ? "workspace-write" : "read-only";

    public static string Patch(string model)
    {
        var chosen = ModelCatalog.Sanitize(model);
        if (chosen.Length == 0) chosen = Models[0].Id;
        return "- id: credentials\n  disabled: false\n- id: agent-default-model\n  config:\n"
            + "    provider: deepseek-official\n    model: " + JsonSerializer.Serialize(chosen) + "\n";
    }

    public static string? InstalledNodeLauncher(string shim)
    {
        if (!Path.GetExtension(shim).Equals(".cmd", StringComparison.OrdinalIgnoreCase)) return null;
        var folder = Path.GetDirectoryName(shim)!;
        var packages = Path.GetFileName(folder).Equals(".bin", StringComparison.OrdinalIgnoreCase)
            ? Path.GetDirectoryName(folder)! : Path.Combine(folder, "node_modules");
        var script = Path.Combine(packages, "@deepseek-ai", "dsh", "lib", "bin.js");
        return File.Exists(script) ? script : null;
    }

    public static string ResolveNode()
    {
        var installed = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        var paths = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator)
            .Select(path => path.Trim().Trim('"')).Where(Path.IsPathFullyQualified);
        return paths.Prepend(Path.Combine(installed, "nodejs")).Select(path => Path.Combine(path, "node.exe"))
            .FirstOrDefault(File.Exists) ?? throw NativeCLIError.ProcessFailed("DeepSeek Harness 需要 Node.js。");
    }

    internal static string? ConfiguredHome()
    {
        var configured = Environment.GetEnvironmentVariable("DSH_HOME");
        return !string.IsNullOrWhiteSpace(configured) && Path.IsPathFullyQualified(configured) ? configured : null;
    }

    public static bool HasSavedCredentials(string? home = null)
    {
        var directory = home is null && ConfiguredHome() is { } configured ? configured
            : Path.Combine(home ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".dsh");
        return File.Exists(Path.Combine(directory, ".credentials.yaml"));
    }

    public static bool UnknownSession(string error) =>
        error.Contains("session", StringComparison.OrdinalIgnoreCase)
        && MissingSessionMessages
            .Any(item => error.Contains(item, StringComparison.OrdinalIgnoreCase));
}
