using AIROOM.Desktop.Pages.Live;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class LiveStateTests
{
    static LiveState Idle => new(
        new ShowStatus(Guid.NewGuid(), null, "Tea", [], 5, 80, 120, false, 0, null, "", null, "",
            CanEdit: true, CanSave: true, CanStart: false, RoomBusy: false, DuplicatePort: false),
        new StageStatus(false, true, false, false, false, false, null, null, null, "", null),
        new BroadcastStatus(true, 4455, true, "none", false, "connected", null, null, null, null,
            Pending: false, CanRetry: false, CanConfirm: false),
        [], []);

    [Theory]
    [InlineData(false, false)]
    [InlineData(false, true)]
    [InlineData(true, false)]
    [InlineData(true, true)]
    public void DisconnectingAnIdleStudioDoesNotRequireOrGrantWriteAccess(bool canEdit, bool canSave)
    {
        var stage = Idle;
        stage = stage with { Show = stage.Show with { CanEdit = canEdit, CanSave = canSave } };
        Assert.True(stage.CanDisconnect);
        Assert.Equal(canEdit && canSave, stage.CanSetUp);
    }

    [Theory]
    [InlineData(true, false, false)]
    [InlineData(false, true, false)]
    [InlineData(false, false, true)]
    public void DoNotInterruptAnActiveShowDeviceOperationOrUnconfirmedOutput(bool active, bool busy, bool pending)
    {
        var stage = Idle;
        stage = stage with
        {
            Show = stage.Show with { Active = active },
            Stage = stage.Stage with { Busy = busy },
            Obs = stage.Obs with { Pending = pending }
        };
        Assert.False(stage.CanDisconnect);
        Assert.False(stage.CanSetUp);
    }
}
