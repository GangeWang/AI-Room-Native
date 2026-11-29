using System.Text.Json;
using AIROOMCore;
using Xunit;

// Ported from macOS LiveRoomTests (PR #44) and the LivePoseTests/NativeVTSTests
// additions of PR #47 (blink-only bodies, brow angle, expressions, motions).

public class LiveRoomTests
{
    [Fact]
    public void LiveRoomIsNotALoungeTopic()
    {
        Assert.True(new TeamRoom().IsLounge);
        Assert.False(new TeamRoom { Title = "直播間", IsLiveRoom = true }.IsLounge);
    }

    [Fact]
    public void RoomsSavedBeforeTheLiveRoomDecodeAsLoungeTopics()
    {
        var options = new JsonSerializerOptions { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };
        var json = JsonSerializer.Deserialize<JsonElement>(JsonSerializer.Serialize(new TeamRoom(), options));
        var stripped = new Dictionary<string, JsonElement>();
        foreach (var property in json.EnumerateObject())
        {
            if (property.Name != "isLiveRoom") stripped[property.Name] = property.Value.Clone();
        }
        var old = JsonSerializer.Deserialize<TeamRoom>(JsonSerializer.Serialize(stripped, options), options)!;
        Assert.False(old.IsLiveRoom);
        Assert.True(old.IsLounge);
    }

    [Fact]
    public void LiveRoomSurvivesSaving()
    {
        var room = new TeamRoom { Title = "直播間", Participants = [MemberID.Claude], IsLiveRoom = true };
        var options = new JsonSerializerOptions { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };
        var copy = JsonSerializer.Deserialize<TeamRoom>(JsonSerializer.Serialize(room, options), options)!;
        Assert.True(copy.IsLiveRoom);
    }

    [Fact]
    public void BackupCountsLeaveTheLiveRoomOut()
    {
        var state = new SavedState();
        var lounges = state.Rooms?.Count(room => room.IsLounge) ?? 0;
        state.Rooms ??= [];
        state.Rooms.Add(new TeamRoom
        {
            Title = "直播間",
            Entries = [new RoomEntry { Speaker = Speaker.System, DisplayName = "AIROOM LIVE", Body = "x" }],
            IsLiveRoom = true,
        });
        Assert.Equal(lounges, state.Rooms.Count(room => room.IsLounge));
    }
}

public class LiveBodyCoreTests
{
    [Fact]
    public void BlinkOnlyAnimatorBlinksWithoutSwayOrBreathing()
    {
        var animator = new LivePoseAnimator(idle: false, blinks: true);
        // The blink envelope closes and reopens the eyes across the cycle; the
        // head stays exactly where the pose put it, with no breathing drift.
        animator.Apply(new LivePose(headX: 5), 0);
        double? closed = null, open = null;
        for (var time = 0.0; time < 6.0; time += 0.02)
        {
            var eyes = animator.Frame(time).First(item => item.Item1 == LivePoseAnimator.Input.EyeOpenLeft).Item2;
            open = Math.Max(open ?? 0, eyes);
            if (eyes < (closed ?? 1)) closed = eyes;
        }
        Assert.True(open is { } high && high > 0.5, $"eyes should open wide, saw {open}");
        Assert.True(closed is { } low && low < 0.2, $"eyes should blink shut, saw {closed}");
        var head = animator.Frame(2.0).First(item => item.Item1 == LivePoseAnimator.Input.HeadX).Item2;
        Assert.Equal(5, head); // no sway: the agent owns the head
    }

    [Fact]
    public void BrowAngleIsAClampedCustomInputPerMember()
    {
        Assert.Equal("AIROOMcodexBrowAngle", LivePoseAnimator.BrowAngleInput(MemberID.Codex));
        Assert.Equal("AIROOMclaudeBrowAngle", LivePoseAnimator.BrowAngleInput(MemberID.Claude));
        var animator = new LivePoseAnimator(idle: false);
        animator.Apply(new LivePose(browAngle: -0.5), 0);
        var frame = animator.Frame(0.5, browAngle: LivePoseAnimator.BrowAngleInput(MemberID.Codex))
            .ToDictionary(item => item.Item1, item => item.Item2);
        Assert.Equal(-0.5, frame["AIROOMcodexBrowAngle"]);
        // Without the input name the value is simply not sent.
        Assert.DoesNotContain(animator.Frame(0.5), item => item.Item1.Contains("BrowAngle"));
    }

    [Fact]
    public void PosesYieldHeadAndArmsToAMotionButKeepTheFace()
    {
        var animator = new LivePoseAnimator(idle: false);
        animator.Apply(new LivePose(headX: 10, smile: 0.8, armL: 0.4), 0);
        var arms = new LivePoseAnimator.ArmInputs(MemberID.Codex);
        var frame = animator.Frame(0.5, browAngle: LivePoseAnimator.BrowAngleInput(MemberID.Codex));
        var yielded = LivePoseAnimator.YieldingToMotion(frame, arms).ToDictionary(item => item.Item1, item => item.Item2);
        // Head angles and the arm inputs yield; the face keeps moving
        // (mouth, eyes, brows, smile — and the brow-angle custom input).
        Assert.DoesNotContain(yielded, item => item.Key.StartsWith("FaceAngle"));
        Assert.All(arms.All, name => Assert.False(yielded.ContainsKey(name)));
        Assert.Equal(0.8, yielded["MouthSmile"]);
        Assert.Equal(0, yielded["AIROOMcodexBrowAngle"]);
        Assert.True(yielded.ContainsKey("MouthOpen"));
    }
}
