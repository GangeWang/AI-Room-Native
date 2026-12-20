# 從乾淨副本重跑

先保留本頁和 [baseline.json](baseline.json)，從倉庫根目錄執行。下列指令把合併點解到新位置，不在現有工作樹增加測試。後續驗收若換候選，先逐項核對樹與固定檔案，再重跑。

```bash
set -euo pipefail
repo="$PWD"
rev=ed1b22c57fb657457efdcc8807f6df7fe2e617fe
run="$(mktemp -d)"
git archive "$rev" macos AGENTS.md | tar xf - -C "$run"
cd "$run/macos"
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
python3 Scripts/check-core-graph.py
swift test -j 6
bash Scripts/test-headless.sh
swift test -j 6 -c release --filter 'SavedStateCompatibilityTests|LaunchSequenceTests|StopAllTests|CLIPlatformTests|WorkstationTests|CoreTests.CoreTests|ClaudeDesktopLayoutTests|OfficialCLIAccountChecksTests|WorkstationHostTests|ZCodeTests|DeepSeekHarnessTests|ArchitectureBudgetTests|SecurityTests|CLIExecutorRoutingTests|CLIOutputIntegrationTests|ExecutionAdapterTests|AccountQuotaTests|QuotaProcessTests|ZCodeResumeTests|CallEventTests|DeskReplayTests|LiveShowEngineTests|WorkbenchHostBindingTests|AgentSessionTests|AgentSessionReplyTests'
for suite in workspace media material execution; do
  bash "Scripts/test-$suite.sh"
done
swift test --package-path Packages/AIROOMFiles -j 4
swift test --package-path Packages/AIROOMCrypto -j 4
for mode in debug release; do
  bash Scripts/test-swiftpm-consumers.sh "$mode"
  bash Scripts/test-companions.sh "$mode"
done
python3 "$repo/docs/verification/Execution285/companions.py" debug release
```

本次獨立套件組在第二份乾淨副本執行。SwiftPM 外部客戶端在臨時套件編譯。另以 `cmp` 比對 `Package.resolved`。無畫面腳本為每次執行新建只含共用模組的目標，檢查相依圖和連結庫。

## Linux、Windows

從同一提交取出 macos 目錄的 Package.swift、Package.resolved、Packages、Scripts、Sources、Tests。這次傳送時移除 Sources 下的 AIROOMBody、AIROOMCommand、AIROOMNative、AIROOMApplePDF、AIROOMAppleStorage、AIROOMAppleStage、AIROOMSpeech 和 Tests/AIROOMNativeTests。未帶入已有的建置快取。兩台先核對封包 SHA-256，結束時由主機逐檔計算雜湊，包含下方兩份臨時測試共 347 份。

Linux 從套件根目錄執行。

```bash
python3 Scripts/check-core-graph.py
swift test -j 5
swift test --skip-build --filter 'DeskReplayTests|WorkstationHostTests|SavedStateCompatibilityTests|LaunchSequenceTests|RestoreCoordinatorTests|StopAllTests|CallEventTests'
swift build -j 5 -c release --target AIROOMCore
```

Windows 用 NTFS 的獨立暫存目錄。全量和第一組定向都有已知失敗，請分開取結束碼。

```powershell
$env:AIROOM_TEST_FILESYSTEM = 'NTFS'
$env:AIROOM_TEST_GIT = (Get-Command git.exe).Source
swift test -j 8
swift test --skip-build --filter "DeskReplayTests|WorkstationHostTests|SavedStateCompatibilityTests|LaunchSequenceTests|RestoreCoordinatorTests|StopAllTests|CallEventTests"
swift test --skip-build --filter "AntigravityTests.testAttachmentsAreListedByPathAndTheirFolderJoinsTheWorkspace"
```

第一組定向實際選到工位重播 5、工作站 12、舊檔 4、啟動 4 和 CLI 呼叫事件 3 項。測試篩選是正規表示式，實際執行名稱見逐案表。Mac 全量也含這些測試。

## 第二組定向與純 Core 補驗

以下 Python 只產生暫存測資，用 `python3` 在另一份乾淨副本的 macos 目錄執行。兩個產出檔都以獨佔建立，已有檔案時停止。重用現有工位斷言和替身，將另一個入口接到公開 WorkstationHost。新增的舊檔測試會為每一版建立不同目錄，第二次啟動重新建立工作站和存檔服務，不重用已解碼狀態。

```python
from pathlib import Path
root = Path('Tests/AIROOMCoreTests')
replay = (root / 'DeskReplayTests.swift').read_text()
adapter = (root / 'CoreReplayHost.swift').read_text()
def once(text, old, new):
    assert text.count(old) == 1, old
    return text.replace(old, new)
adapter = once(adapter, 'private let desk: HeadlessDeskHost', 'private let desk: WorkstationHost')
adapter = once(adapter, 'desk = HeadlessDeskHost(store: store, runner: runner, scheduler: clock)', '''let services = WorkstationServices(
            runner: runner, quotaReader: CountingQuotaReader(), stage: { SilentStage() },
            broadcast: RecordingBroadcast(), draftScheduler: clock,
            home: store.root.appendingPathComponent("isolated-home"), environment: [:])
        desk = WorkstationHost(store: store, services: services, startsBackgroundWork: false)''')
adapter = once(adapter, 'desk.stop(agent: memberID)', 'desk.stopDesk(memberID)')
replay = once(replay, 'final class DeskReplayTests:', 'final class DeliveryReplayTests:')
replay = once(replay, '        XCTAssertEqual(observed.count, expected.count)', '''        XCTAssertEqual(observed.count, 16)
        XCTAssertEqual(observed.count, expected.count)''')
migration = r'''
extension DeliveryReplayTests {
    func testThreeLegacyFilesOnTwoColdStarts() async throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        for name in ["legacy-state-0.2.49", "state-0.4.0", "state-0.6.0"] {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("pr5-\(UUID())")
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: root) }
            let legacy = root.appendingPathComponent("state.json")
            let data = try Data(contentsOf: fixtures.appendingPathComponent(name + ".json"))
            try data.write(to: legacy)
            let old = try JSONDecoder().decode(SavedState.self, from: data)
            XCTAssertEqual(old.members.count, 2)
            XCTAssertEqual(old.conversations.count, 1)
            let topic = try XCTUnwrap(old.conversations.first)
            let expectedRooms = old.rooms.map(\.id)
            XCTAssertEqual(expectedRooms.count, name.hasPrefix("legacy") ? 1 : 2)
            for pass in 1...2 {
                let store = try LocalStateStore(root: root, protector: ReplayProtector())
                let runner = FakeCLIRunner([:])
                let host = WorkstationHost(store: store, services: WorkstationServices(
                    runner: runner, quotaReader: CountingQuotaReader(), stage: { SilentStage() },
                    broadcast: RecordingBroadcast(), home: root.appendingPathComponent("home"), environment: [:]),
                    startsBackgroundWork: false)
                try await waitFor { host.isLoaded }
                XCTAssertNil(host.initialLoadError)
                XCTAssertEqual(host.storage, .saved)
                XCTAssertFalse(fm.fileExists(atPath: legacy.path))
                XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("state.aesgcm").path))
                let disk = try store.load()
                for value in [host.archive, disk] {
                    XCTAssertEqual(value.rooms.map(\.id), expectedRooms)
                    XCTAssertEqual(value.members.map(\.name), old.members.map(\.name))
                    let preserved = try XCTUnwrap(value.conversations.first { $0.id == topic.id })
                    XCTAssertEqual(preserved.messages, topic.messages)
                    XCTAssertEqual(value.commandRooms.rooms.map(\.id), old.commandRooms.rooms.map(\.id))
                    XCTAssertEqual(value.commandRooms.unreadable.count, old.commandRooms.unreadable.count)
                }
                host.stopAll()
                XCTAssertFalse(host.anythingRunning)
                XCTAssertTrue(runner.requests.isEmpty)
                print("Delivery cold \(name) pass \(pass)")
            }
        }
    }
}
'''
for name, text in [('DeliveryReplayTests', replay + migration), ('DeliveryHost', adapter)]:
    with (root / (name + '.swift')).open('x') as f:
        f.write(text.replace('DeskReplayHost', 'DeliveryTestHost'))
```

```bash
# Mac 28 項，含 App 入口的 5 個案例
swift test -j 4 --filter 'DeliveryReplayTests|DeskReplayTests|WorkstationHostTests'
# Linux 28 項。Windows 同一組條件改用 -j 8，在 PowerShell 用雙引號
swift test -j 5 --filter 'DeliveryReplayTests|DeskReplayTests|WorkstationHostTests|SavedStateCompatibilityTests|MemberRosterTests.testStateFromBeforeTheSplitStillReads'
```

Mac 在上述測資建立後，另用下段 Python 從原有腳本產出補驗腳本。執行 `bash Scripts/delivery-headless.sh`。預期 353 項全部通過。三份 JSON 透過 #filePath 直接讀取，不當成編譯來源。既有測試及相依檢查仍在。

```python
from pathlib import Path
f = Path('Scripts/test-headless.sh')
s = f.read_text()
def change(old, new):
    global s
    assert s.count(old) == 1
    s = s.replace(old,new)
change('for suite in DeskReplayTests ', 'for suite in DeliveryHost DeliveryReplayTests WorkstationHostTests ModelCatalogLoaderTests DeskReplayTests ')
change('cp Tests/Fixtures/desk-replay.json "$stage/Tests/Fixtures/"', '''cp Tests/Fixtures/desk-replay.json "$stage/Tests/Fixtures/"
mkdir "$tests/Fixtures"
cp Tests/AIROOMCoreTests/Fixtures/*.json "$tests/Fixtures/"''')
change('.testTarget(name: "HeadlessReplayTests", dependencies: ["AIROOMCore", "AIROOMProcesses"])', '.testTarget(name: "HeadlessReplayTests", dependencies: ["AIROOMCore", "AIROOMProcesses"], exclude: ["Fixtures"])')
with f.with_name('delivery-headless.sh').open('x') as out:
    out.write(s)
```

**組裝時遇到的問題**　第一次把 CommandRoomList 當一般陣列取 count，暫存測試編譯失敗。後來改成分別比對 rooms 的 ID 與 unreadable 的數量。純 Core 副本第一次缺少 CatalogRunner，補入定義它的 ModelCatalogLoaderTests 後 353 項通過。第二次只取三份 JSON 並在測試目標標明不編譯 Fixtures，移除未宣告資源的警告。兩輪 353 項逐名相同。原始碼中未使用的 Git 回傳值等既有警告仍在。

## 反向驗證

[反向表](reverse.tsv) 有每次替換的原文或欄位、實際失敗的測試名稱、原因及還原後通過數。只在暫存目錄一次改一項。R1、R2 修改預期值以確認測資確實被讀取。R3–R5 修改實作以驗證行為差異。還原時以原始檔整份覆蓋暫存版本並比對位元組，沒有把變動寫回倉庫。

- Mac R1、R2 每次執行 `swift test -j 4 --filter testRecordedDeskAndRecovery`。R3、R5 改用 `DeliveryReplayTests/testRecordedDeskAndRecovery`，R4 用 `DeliveryReplayTests/testThreeLegacyFilesOnTwoColdStarts`。每次必須由指定斷言失敗，僅編譯失敗不算命中。還原後以同條件重跑，最後再跑 Mac 28 項。
- Linux L1、Windows W1 都只變更外部 JSON。使用第二組定向的同一個執行檔，跑 `swift test --skip-build --filter testRecordedDeskAndRecovery`，預期兩個 Core 入口都在第 16 點出現 1 和 0 的差異。還原後用第二組定向條件加 `--skip-build` 各驗 28 項。

## OBS

使用 [Mac 裝置驗證的隔離設定](../Media285/README.md#mac-裝置驗證) 和 [LiveOBSRecordingCheck](../Media285/LiveOBSRecordingCheck.swift)。另取一份乾淨副本，將後者放在 macos/Tests/AIROOMNativeTests，在 macos 執行 `swift build --build-tests -j 3`。確認沒有使用中的 OBS 作業後，另開 OBS 並用本機專用埠與臨時密碼。僅使用已建立的 QA 設定、場景集合與專用錄影目錄。

在測試程序設定 AIROOM_OBS_QA_PORT、AIROOM_OBS_QA_PASSWORD、AIROOM_OBS_QA_RECORDINGS 與 AIROOM_OBS_QA_ARTIFACT。最後一個值是尚不存在的輸出路徑前綴。測試前後核對原設定和場景集合，不要將臨時密碼寫進紀錄。

```bash
AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --skip-build --filter LiveOBSRecordingCheck
movie="$AIROOM_OBS_QA_ARTIFACT.mkv"
ffprobe -v error -show_entries stream=codec_name,width,height:format=duration -of json "$movie"
ffmpeg -v error -xerror -nostdin -i "$movie" -map 0 -f null -
```

## 如何讀表

[cases.tsv](cases.tsv) 的每列是完整測試名稱。Mac XCTest 取模組、類別、方法和終態，非 Apple 日誌則按目標補上模組名。每組拒絕重複名稱。依名稱精確對照，保留 skipped 與 failed，未選取用短橫線。不同組的通過數不相加。

- A 和 4C 欄來自 [A 基線](../ABaseline/cases.tsv) 和 [4C](../CLIPlatform286/cases.tsv)。windows_issue 保留歷史追蹤，含本次已通過的 #395。當次失敗清單以 verified-windows-tests 為準。
- mac、headless、release 和六個獨立套件是原始候選。expanded、clean 是兩次擴充純 Core 的結果。rev/start 與 rev/restored 是 Mac 第二組定向前後。obs/launch1 是另加的本機錄影。
- verified-平台-tests 是非 Apple 全量，focus 為第一組定向。extra-平台-tests 和 restored-平台-test 是第二組定向和反向還原後結果。extra-windows-antigravity 是額外重跑的單一案例。反向故意造成的失敗只在 reverse.tsv 記錄。
