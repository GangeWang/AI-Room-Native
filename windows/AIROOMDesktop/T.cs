namespace AIROOM.Desktop;

/// <summary>Words of the interface in the language the owner chose, not the system's.</summary>
internal static class T
{
    public static bool English { get; set; }
    public static string Of(string chinese, string english) => English ? english : chinese;
}
