namespace AIROOM.Desktop.Pages.Schedules;

// What the schedules view holds, as `SchedulesPage` in AIROOMHostKit sends it.
public sealed record ScheduleItem(Guid Id, string Name, string Text, string Action, string Kind, int Hour, int Minute, DateTimeOffset? OnceAt,
    int IntervalMinutes, string? Target, bool IsEnabled, DateTimeOffset? NextAt)
{
    /// <summary>When it goes off, in the formats this Windows is set to.</summary>
    public string When => Kind switch
    {
        "once" => T.Of("一次 · ", "Once · ") + (OnceAt?.ToLocalTime().ToString("g") ?? "—"),
        "interval" => T.Of($"每 {IntervalMinutes} 分鐘", $"Every {IntervalMinutes} min"),
        _ => T.Of("每天 ", "Daily ") + new TimeOnly(Math.Clamp(Hour, 0, 23), Math.Clamp(Minute, 0, 59)).ToString("t"),
    };
}
public sealed record ScheduleRun(Guid Id, string Name, DateTimeOffset At, string Outcome, string Reason);
public sealed record ScheduleMember(string Id, string Name);
public sealed record IntervalRange(int Least, int Most);
public sealed record IdleChat(bool IsOn, int IntervalMinutes, int DailyLimit);
