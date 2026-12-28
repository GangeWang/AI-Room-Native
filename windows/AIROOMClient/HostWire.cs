using System.Text.Json;
using System.Text.Json.Serialization;

namespace AIROOM.Client;

/// <summary>The same lines as `HostWire` in cli/Sources/AIROOMHostKit. The two ship together.</summary>
public static class HostWire
{
    public const int Version = 1;

    internal static readonly JsonSerializerOptions Options = new(JsonSerializerDefaults.Web)
    {
        Converters = { new MillisecondsConverter() },
        NumberHandling = JsonNumberHandling.AllowNamedFloatingPointLiterals
    };

    private sealed class MillisecondsConverter : JsonConverter<DateTimeOffset>
    {
        public override DateTimeOffset Read(ref Utf8JsonReader reader, Type type, JsonSerializerOptions options) =>
            DateTimeOffset.FromUnixTimeMilliseconds((long)Math.Round(reader.GetDouble()));

        public override void Write(Utf8JsonWriter writer, DateTimeOffset value, JsonSerializerOptions options) =>
            writer.WriteNumberValue(value.ToUnixTimeMilliseconds());
    }
}

/// <summary>The host did not carry out a call. Decide by <see cref="Code"/>.</summary>
public sealed class HostException(string code, string message) : Exception(message.Length > 0 ? $"{code}: {message}" : code)
{
    /// <summary>The host ended before it answered. Whether it carried the call out is not known.</summary>
    public const string Gone = "hostGone";
    public string Code { get; } = code;
    public string Detail { get; } = message;
}
