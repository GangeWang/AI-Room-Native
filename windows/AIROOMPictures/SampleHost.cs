using System.IO.Pipelines;
using System.Text.Json;
using AIROOM.Client;

namespace AIROOM.Pictures;

/// <summary>A picture's content: the page and the lines the host's test recorded for it.</summary>
internal sealed record Sample(string Name, string Route, string Key, IReadOnlyList<JsonElement> Lines, IReadOnlyDictionary<string, string> Attachments,
    IReadOnlyDictionary<string, string> Answers)
{
    public void RequireInitialViews()
    {
        var views = new HashSet<(string? Name, string? Key)>();
        foreach (var line in Lines)
        {
            var view = (line.GetProperty("view").GetString(), line.GetProperty("key").GetString());
            if (views.Add(view) && (!line.TryGetProperty("reset", out var reset) || !reset.GetBoolean()))
                throw new InvalidDataException($"First update is not a complete view in {Name}.");
        }
        if (!views.Contains(("shell", "")) || !views.Contains((Route, Key)))
            throw new InvalidDataException($"Missing initial shell or requested view in {Name}.");
    }

    public static Sample Read(string file)
    {
        var json = JsonDocument.Parse(File.ReadAllText(file)).RootElement;
        return new(Path.GetFileNameWithoutExtension(file), json.GetProperty("route").GetString()!, json.GetProperty("key").GetString()!,
            [.. json.GetProperty("lines").EnumerateArray()],
            json.TryGetProperty("attachments", out var files) ? files.EnumerateObject().ToDictionary(file => file.Name, file => file.Value.GetString()!, StringComparer.OrdinalIgnoreCase) : new Dictionary<string, string>(),
            json.TryGetProperty("answers", out var answers) ? answers.EnumerateObject().ToDictionary(answer => answer.Name, answer => answer.Value.GetRawText()) : new Dictionary<string, string>());
    }
}

/// <summary>Plays the host: opens the recorded pages and says yes to everything else.</summary>
internal sealed class SampleHost : IHostProcess
{
    readonly Pipe toHost = new(), toClient = new();
    public Stream Input => toHost.Writer.AsStream();
    public Stream Output { get; }

    public SampleHost(Sample sample)
    {
        Output = toClient.Reader.AsStream();
        _ = Task.Run(async () =>
        {
            using var calls = new StreamReader(toHost.Reader.AsStream());
            await using var lines = new StreamWriter(toClient.Writer.AsStream()) { AutoFlush = true, NewLine = "\n" };
            await lines.WriteLineAsync($$$"""{"hello":{"protocol":{{{HostWire.Version}}},"version":"sample"}}""");
            while (await calls.ReadLineAsync() is { } line)
            {
                var call = JsonDocument.Parse(line).RootElement;
                var (id, name) = (call.GetProperty("id").GetInt32(), call.GetProperty("call").GetString());
                var answer = name == "oldApp.look" ? """{"found":false,"isUnfinished":false,"isNew":false}""" : "{}";
                // What the page asks for while it is drawn, such as a report that is open.
                if (sample.Answers.TryGetValue(name!, out var recordedAnswer)) answer = recordedAnswer;
                if (name == "attachment.read") answer = JsonSerializer.Serialize(sample.Attachments.GetValueOrDefault(call.GetProperty("with").GetProperty("id").GetString()!, ""));
                await lines.WriteLineAsync($$$"""{"id":{{{id}}},"ok":{{{answer}}}}""");
                if (name != "open") continue;
                var with = call.GetProperty("with");
                foreach (var recorded in sample.Lines)
                    if (recorded.GetProperty("view").GetString() == with.GetProperty("view").GetString() && recorded.GetProperty("key").GetString() == with.GetProperty("key").GetString())
                        await lines.WriteLineAsync(JsonSerializer.Serialize(recorded));
            }
        });
    }

    public void Kill() { }
    public void Dispose() { }
}
