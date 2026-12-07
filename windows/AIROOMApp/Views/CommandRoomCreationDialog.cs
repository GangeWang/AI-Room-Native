using AIROOMApp.Controls;
using AIROOMCore;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Storage;
using Windows.Storage.Pickers;

namespace AIROOMApp.Views;

internal sealed class CommandRoomCreationDialog
{
    readonly TextBox title = new() { Header = "指揮室名稱", MaxLength = CommandRoomDraft.MaximumTitleLength };
    readonly TextBox goal = new()
    {
        Header = "目標", AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MinHeight = 88,
        MaxLength = CommandRoomDraft.MaximumGoalLength,
    };
    readonly ComboBox commander = new() { Header = "指揮官", HorizontalAlignment = HorizontalAlignment.Stretch };
    readonly NumberBox budget = new() { Header = "預算次數（0 為無上限）", Minimum = 0, Maximum = int.MaxValue, Value = 0 };
    readonly TextBlock folderLabel = new() { Text = "尚未選擇資料夾", TextWrapping = TextWrapping.Wrap };
    readonly InfoBar error = new() { Severity = InfoBarSeverity.Error, IsClosable = false };
    StorageFolder? folder;

    public async Task<(CommandRoomDraft Draft, CommandRoomRepository Repository)?> ShowAsync(XamlRoot xamlRoot, MainWindow window)
    {
        var model = App.Model;
        var enabled = model.EnabledMemberIDs;
        foreach (var member in enabled.Where(id => CommandRoomDraft.CanCommand(model.ExecutorOf(id))))
            commander.Items.Add(new ComboBoxItem { Content = model.MemberName(member), Tag = member });
        if (commander.Items.Count == 0)
            throw new InvalidOperationException("請先在人物卡啟用一位使用 Claude Code 或 Codex 的成員。");
        commander.SelectedIndex = 0;
        var members = new StudioMemberPicker(model);
        var browse = new Button { Content = "選擇 Git 專案資料夾…" };
        browse.Click += async (_, _) =>
        {
            try
            {
                var picker = new FolderPicker();
                picker.FileTypeFilter.Add("*");
                WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(window));
                if (await picker.PickSingleFolderAsync() is not { } picked) return;
                folder = picked;
                folderLabel.Text = picked.Path;
            }
            catch (Exception failure)
            {
                error.Title = failure.Message;
                error.IsOpen = true;
            }
        };

        var dialog = new ContentDialog
        {
            XamlRoot = xamlRoot, Title = "新增指揮室", PrimaryButtonText = "檢查專案",
            CloseButtonText = "取消", DefaultButton = ContentDialogButton.Primary,
            Content = new ScrollViewer
            {
                Content = new StackPanel
                {
                    Spacing = 9, Children =
                    {
                        title, goal, browse, folderLabel, commander,
                        new TextBlock { Text = "參與成員" }, members, budget, error,
                    },
                },
            },
        };
        CommandRoomDraft? draft = null;
        CommandRoomRepository? repository = null;
        dialog.PrimaryButtonClick += async (_, args) =>
        {
            var deferral = args.GetDeferral();
            dialog.IsPrimaryButtonEnabled = false;
            browse.IsEnabled = false;
            error.IsOpen = false;
            try
            {
                if (string.IsNullOrWhiteSpace(title.Text) || string.IsNullOrWhiteSpace(goal.Text))
                    throw new ArgumentException("請填寫指揮室名稱與目標。");
                if (folder is null) throw new ArgumentException("請選擇 Git 專案資料夾。");
                if (commander.SelectedItem is not ComboBoxItem { Tag: MemberID lead }
                    || !members.SelectedMembers.Contains(lead))
                    throw new ArgumentException("請將指揮官加入參與成員。");
                if (!double.IsFinite(budget.Value) || budget.Value < 0 || budget.Value > int.MaxValue
                    || double.Truncate(budget.Value) != budget.Value)
                    throw new ArgumentException("預算必須是 0 或正整數。");
                draft = new(title.Text, goal.Text, lead, members.SelectedMembers, (int)budget.Value);
                repository = await App.CommandRooms.InspectAsync(folder.Path);
            }
            catch (Exception failure)
            {
                args.Cancel = true;
                error.Title = failure.Message;
                error.IsOpen = true;
            }
            finally
            {
                browse.IsEnabled = true;
                dialog.IsPrimaryButtonEnabled = true;
                deferral.Complete();
            }
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary || draft is null || repository is null) return null;

        var confirmation = new ContentDialog
        {
            XamlRoot = xamlRoot, Title = "準備指揮室工作區", PrimaryButtonText = "建立", CloseButtonText = "取消",
            DefaultButton = ContentDialogButton.Close,
            Content = new TextBlock
            {
                TextWrapping = TextWrapping.Wrap,
                Text = repository.Commit.Length == 0
                    ? $"{repository.Root}\n\n資料夾尚未使用 Git。確認後會初始化 Git，排除敏感檔案，建立第一筆提交及獨立工作區。"
                    : $"{repository.Root}\n\n將從提交 {repository.Commit[..12]} 建立獨立副本。"
                        + "這間指揮室會放在專案的 .airoom-wip，並在 Git 的本機排除清單登記。",
            },
        };
        return await confirmation.ShowAsync() == ContentDialogResult.Primary ? (draft, repository) : null;
    }
}
