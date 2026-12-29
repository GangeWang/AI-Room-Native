using System.Text.Json;
using AIROOM.Desktop.Controls;
using Xunit;

namespace AIROOM.Client.Tests;

public sealed class DeskDiscardTests
{
    [Theory]
    [InlineData(false, true, true)]
    [InlineData(true, false, true)]
    [InlineData(true, true, false)]
    public async Task CancellingOrLeavingTheTopicNeverDiscards(bool current, bool accept, bool stay)
    {
        var request = new DeskDiscard("claude", Guid.NewGuid(), 42);
        int questions = 0;
        bool active = current;
        Assert.False(await request.Run(() => active, () =>
        {
            questions++;
            active = stay;
            return Task.FromResult(accept);
        }, (_, _) => throw new InvalidOperationException("The copy must stay in place.")));
        Assert.Equal(current ? 1 : 0, questions);
    }

    [Theory]
    [InlineData(null, true)]
    [InlineData(42, false)]
    public async Task ARefusalNeverOffersPermanentDeletion(int? comparison, bool success)
    {
        var request = new DeskDiscard("claude", Guid.NewGuid(), comparison);
        int questions = 0, calls = 0;
        var result = await request.Run(() => true, () => Task.FromResult(++questions == 1), (call, item) =>
        {
            calls++;
            Assert.Equal("desk.discard", call);
            var json = JsonSerializer.SerializeToElement(item, JsonSerializerOptions.Web);
            Assert.Equal(["agent", "comparison", "topic"], json.EnumerateObject().Select(field => field.Name).Order());
            Assert.Equal(request.Topic, json.GetProperty("topic").GetGuid());
            Assert.Equal(request.Agent, json.GetProperty("agent").GetString());
            Assert.Equal(comparison, json.GetProperty("comparison").Deserialize<int?>());
            return Task.FromResult(success);
        });
        Assert.Equal(success, result);
        Assert.Equal(1, questions);
        Assert.Equal(1, calls);
    }
}
