using AIROOM.Desktop;
using AIROOM.Desktop.Pages.Projects;
using Xunit;

namespace AIROOM.Client.Tests;

[Collection(nameof(ProjectWritePromptTests))]
public sealed class ProjectDeletionReviewTests
{
    readonly ProjectDeletionReview review = new();
    const string Notice = "刪除後仍會保留下列復原備份。\nD:\\測試\\round-recovery\\one\n283 位元組";
    readonly List<string> prompts = [];
    int queries, deletions;
    bool current = true;

    Task<bool> Run(string? notice = Notice, bool accept = true, Action? reading = null, Action? showing = null) =>
        review.Run(() => current, () =>
        {
            queries++;
            reading?.Invoke();
            return Task.FromResult(notice);
        }, message =>
        {
            prompts.Add(message);
            showing?.Invoke();
            return Task.FromResult(accept);
        }, () => { deletions++; return Task.FromResult(true); });

    [Theory]
    [InlineData(false, "副本會移到 AI Room 回收區，原始資料夾不受影響。")]
    [InlineData(true, "Its copies go to AI Room Trash. The original folder stays untouched.")]
    public async Task ConfirmationIncludesTheExactNoticeAndAnEmptyResultUsesOnlyTheUsualWarning(bool english, string copies)
    {
        var original = T.English;
        T.English = english;
        try
        {
            var notice = english ? "Total file size is unknown.\nD:\\test\\round-recovery\\one" : Notice;
            Assert.True(await Run(notice));
            Assert.Equal(copies + "\n\n" + notice, Assert.Single(prompts));
            Assert.True(await Run(""));
            Assert.Equal(copies, prompts.Last());
            Assert.Equal(2, deletions);
        }
        finally { T.English = original; }
    }

    [Fact]
    public async Task AFailedQueryOrCancellationNeverDeletesAndAnotherAttemptChecksAgain()
    {
        Assert.False(await Run(null));
        Assert.Empty(prompts);
        Assert.False(await Run(accept: false));
        Assert.EndsWith(Notice, Assert.Single(prompts));
        Assert.Equal(0, deletions);
        Assert.True(await Run("new backup"));
        Assert.EndsWith("new backup", prompts.Last());
        Assert.Equal(3, queries);
        Assert.Equal(1, deletions);
    }

    [Fact]
    public async Task AnOutdatedRowCannotDisplayOrConfirmDeletion()
    {
        Assert.False(await Run(reading: () => current = false));
        Assert.False(await Run());
        Assert.Equal(1, queries);
        Assert.Empty(prompts);
        current = true;
        Assert.False(await Run(showing: () => current = false));
        Assert.Single(prompts);
        Assert.Equal(0, deletions);
    }

    [Fact]
    public async Task RepeatedDeleteWhileCheckingOrConfirmingCannotOpenAnotherPrompt()
    {
        Task<bool>? first = null, second = null;
        Assert.True(await Run(reading: () => first = Run(), showing: () => second = Run()));
        Assert.False(await first!);
        Assert.False(await second!);
        Assert.Equal(1, queries);
        Assert.Single(prompts);
        Assert.Equal(1, deletions);
    }
}
