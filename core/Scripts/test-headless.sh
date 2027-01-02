#!/bin/bash
# Run the same desk baseline and production workflow tests without the app, Apple storage or PDF targets.
set -euo pipefail
cd "$(dirname "$0")/.."
graph="$PWD/Scripts/check-core-graph.py"
replayCheck="$PWD/Scripts/check-replay-cases.sh"
stage="$(mktemp -d "${TMPDIR:-/tmp}/airoom-headless.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
# DeskReplayTests is shared with the app and finds its samples from the repository root,
# so the staged copy keeps the core/Tests layout.
tests="$stage/core/Tests/HeadlessReplayTests"
mkdir -p "$stage/Sources" "$tests" "$stage/core/Tests/Fixtures"
for module in AIROOMCrypto AIROOMFiles; do
    mkdir -p "$stage/Packages/$module"
    cp -R "Packages/$module/"{Package.swift,Sources,Tests} "$stage/Packages/$module/"
done
cp -R Sources/{AIROOMCore,AIROOMIdentity,AIROOMStage,AIROOMProcesses,AIROOMTransport,AIROOMCommandWire,AIROOMGit} "$stage/Sources/"
# The Core host's copies of the desk cases are regular Core tests as well. Here they run in a
# package without the Apple targets, which the full Mac suite links.
# The rest are the regular Core integration tests, including their local service doubles.
# They must still compile and operate when the macOS executable is absent.
for suite in DeskReplayTests CoreReplayHost DeliveryReplayTests WorkstationHostTests ModelCatalogLoaderTests \
             FakeCLIRunner TestProgram CLIPlatformTests AccountProbeTests \
             CorePortabilityTests GeneratedImageTests MediaTestHost PortableMediaTests AttachmentInspectionTests CLIExecutorRoutingTests CLIOutputIntegrationTests TrashReplayTests WorkspaceReplayTests MaterialTransactionTests InterruptedMaterialTests FilePublicationTests ExportFixture StorageBoundaryTests BackupPreviewTests AttachmentFixtures DeskEngineTests DeskFolderSwitchTests StreamOutputCompatibilityTests ChatDraftBookTests \
             InterruptedRepairTests ConcurrentMaterialAccessTests ArchiveWriteTests ArchiveWriteRecoveryTests StateOnlyRecoveryTests TransferredRepairTests \
             CommandRoomFakes CommandRoomEngineTests CommandRoomHubTests CommandLockPublicationTests CommandWorktreeTests \
             QuotaAndStateTests RoundtableEngineTests RoomHandoffTests LoungeRoomEngineTests ScheduleAndReferenceTests DeskUndoCleanupTests \
             StateRestorerTests ManualBackupDraftTests MemberRosterActionsTests UpdateRemindersTests \
             ProjectMergeLimitTests ProjectLimitRecoveryTests ProjectLimitOverlapTests ProjectLimitGuardTests ProjectReportCompatibilityTests ProjectModifiedRoundTests \
             ProjectFlowTests RoundReportTests PlanChangeRetryTests ProjectWritingHandoffTests ProjectFlowCoordinatorTests \
             ProjectFlowBench ProjectFlowContinuationTests ProjectFlowRecoveryTests ProjectWriteRecoveryTests \
             ProjectFlowDeliveryTests ProjectFlowProtectionTests ProjectStorageTests LiveShowEngineTests LiveStageSetupTests \
             LiveStageTests \
             OBSTestClock OBSOpeningSafetyTests OBSStopNoticeTests OBSAudioRefreshTests \
             OBSShowDirectorTests LiveStageDirectorTests; do
    cp "Tests/AIROOMCoreTests/$suite.swift" "$tests/"
done
cp Tests/Fixtures/desk-replay.json "$stage/core/Tests/Fixtures/"
# The migration replay opens the same files by #filePath as the normal Core test target.
mkdir "$tests/Fixtures"
for file in legacy-state-0.2.49.json state-0.4.0.json state-0.6.0.json state-0.7.0.json interrupted-projects-0.7.0.json; do
    cp "Tests/AIROOMCoreTests/Fixtures/$file" "$tests/Fixtures/"
done

cd "$stage"
cat > Package.swift <<'SWIFT'
// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "HeadlessReplay",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "Packages/AIROOMCrypto"), .package(path: "Packages/AIROOMFiles")],
    targets: [
        .target(name: "AIROOMIdentity"),
        .target(name: "AIROOMStage", dependencies: ["AIROOMIdentity", "AIROOMTransport"]),
        .target(name: "AIROOMTransport"),
        .target(name: "AIROOMCommandWire", dependencies: ["AIROOMTransport"]),
        .target(name: "AIROOMProcesses"),
        .target(name: "AIROOMGit"),
        .target(name: "AIROOMCore", dependencies: [
            "AIROOMIdentity", "AIROOMStage",
            "AIROOMProcesses", "AIROOMGit", "AIROOMTransport", "AIROOMCommandWire",
            .product(name: "AIROOMCrypto", package: "AIROOMCrypto"),
            .product(name: "AIROOMFiles", package: "AIROOMFiles")
        ]),
        .testTarget(name: "HeadlessReplayTests", dependencies: ["AIROOMCore", "AIROOMProcesses"],
                    path: "core/Tests/HeadlessReplayTests", exclude: ["Fixtures"])
    ]
)
SWIFT

python3 "$graph" --replay "$stage"
swift build --build-tests
swift test list --skip-build > cases.txt
bash "$replayCheck" cases.txt HeadlessReplayTests
for name in AccountProbeTests/testProbeAndExecutionResolveTheSameHome \
            AccountProbeTests/testCarriageReturnSeparatesAModelFromAnOversizedLine \
            AccountProbeTests/testExplicitHomeAndEnvironmentOnlyUseTheSameLocalSignInSource \
            AccountProbeTests/testModelParsingSpansChunksAndIgnoresOversizedLineTails \
            AccountProbeTests/testModelListsAcrossPipeBoundary \
            AccountProbeTests/testShortAndLargeModelListsFinishBeforeTheDeadline \
            CLIPlatformTests/testChildPathDoesNotInheritDiscoveryPathOrUnrelatedVariables \
            CorePortabilityTests/testQuotaDistinguishesNumbersFromBothBooleanValues \
            CorePortabilityTests/testReaderAcceptsNumericZeroAndOneButNotBooleansOrFractions \
            CorePortabilityTests/testOwnerAndRoomNeverRunGitAtTheSameTime \
            CorePortabilityTests/testWorkspaceValidationCanEnterTheOwnerWithoutSuspending \
            PortableMediaTests/testStageOrdersSpeechAndStopsBeforeTheNextLine \
            PortableMediaTests/testDisconnectClearsAuthenticationAndClosesExactlyTheInjectedLink \
            AttachmentInspectionTests/testEveryPDFStateIsHandledBeforeParametersAreCreated \
            CLIExecutorRoutingTests/testBusyDeepSeekCopyFallsBackThenReusesTheOriginalLease \
            CLIOutputIntegrationTests/testCodexAppServerRefusalRestartsBeforeTurnDelivery \
            TrashReplayTests/testOriginalFolderMustReturnBeforeRestoring \
            TrashReplayTests/testManualRecoveryStopsWhenJournalChangesBetweenMoves \
            WorkspaceReplayTests/testCommitFailureRestoresAddedModifiedDeletedAndBaseline \
            WorkspaceReplayTests/testFailedRollbackPreservesNewerEditsAndJournal \
            MaterialTransactionTests/testWideFileCollisionDoesNotRemoveReplacement \
            MaterialTransactionTests/testWideDirectoryMustMatchBothHalvesAndVolumeBeforeCleanup \
            MaterialTransactionTests/testLegacyRollbackKeepsSameBytesUnderNewIdentity \
            InterruptedMaterialTests/testInterruptedAfterPublicationAndFailedStageCleanup \
            FilePublicationTests/testFinalPublicationFailureRollsBackOnlyNewLinks \
            StorageBoundaryTests/testMissingDeviceProtectionFailsBeforeCreatingStore \
            StorageBoundaryTests/testMissingExportServiceCannotReplaceFileOrTriggerMigration \
            StorageBoundaryTests/testCoreOwnsFormatVersionAndBigEndianRounds \
            QuotaAndStateTests/testCallObserverUsesEventDayAndMemberWithoutForcingASave \
            QuotaAndStateTests/testCallObserverDropsQueuedEventsAfterHostRelease \
            RoomHandoffTests/testBusyScheduleRetriesOnceInOriginalRoomAfterSelectionChanges \
            WorkstationHostTests/testQuitSavesTheLastCommandMessageWithoutAnEditorAndWithoutAnExtraWrite \
            ArchiveWriteTests/testTwoSecondLockKeepsEditsResponsiveAndCopiesInTheirOriginalOrder \
            ArchiveWriteTests/testQueuedEditCannotAuthorizeACommitOrOverwriteARestore \
            ArchiveWriteRecoveryTests/testOnlyRegisteredNamesAreCollectedAndReopeningAgainIsQuiet \
            ArchiveWriteRecoveryTests/testAStoppedDraftBeforeAndAfterPublicationCleansBothTemporaryNames \
            WorkstationHostTests/testQuitRecoversAnUnflushedCommandAfterDamageToTheLoadedFile \
            WorkstationHostTests/testQuitRecoversAPendingDraftAfterDamageToTheLoadedFile \
            WorkstationHostTests/testQuitRetriesAFailedSaveAfterDamageToTheLoadedFileWithoutAnotherEdit \
            WorkstationHostTests/testBackupAndExportLeaveADamagedFileAloneUntilActualQuit \
            WorkstationHostTests/testRescueCopiesAfterAFailedSaveKeepTheCommandTimerAlive \
            ManualBackupDraftTests/testAnOldAttachmentOnTheSameTopicDoesNotExcuseAMissingNewOne \
            WorkstationHostTests/testCommandExportIncludesImmediateChangesAndRescuesAFailedWrite \
            WorkstationHostTests/testCorruptStateSurvivesCommandFlushQuitAndThePendingRestoreQuestion \
            ManualBackupDraftTests/testEditingTextAroundAnAlreadyMissingAttachmentKeepsAllThreeSnapshotsReadable \
            ManualBackupDraftTests/testArchivedMissingAttachmentCannotBlockARescueCopyAfterSaveFailure \
            ManualBackupDraftTests/testCopiesMergeOnlyEditedTopicsKeepAttachmentBytesAndLeaveAutosaveAlone \
            ManualBackupDraftTests/testRejectedLocalSaveStillExportsTheLiveStateAndLaterClearWithAttachments \
            ManualBackupDraftTests/testRestoreSafetyCopyKeepsFailedAutosaveAndNewerPendingClear \
            StateRestorerTests/testBackupAndImportInterruptOnlyTheLostRepliesBeforeWritingToDisk \
            DeskEngineTests/testUnconfirmedRepliesAreNotUsedByTheNextRequestOrMemoryProposal \
            ChatDraftBookTests/testSuspendedComposerCannotStartOrFinishASaveOrOverwriteAFrozenDraft \
            DeskEngineTests/testAttachmentRefusalsPreserveExecutorAndOrderedNamesWithoutSending \
            StateRestorerTests/testAnUnreadableCurrentStateWaitsForTheOwnerThenUsesTheConfirmedCopy \
            MemberRosterActionsTests/testAWorkingMemberIsNeitherRemovedNorSwitched \
            UpdateRemindersTests/testAnAnnouncedCheckReportsBeingUpToDateOrOffline \
            DeskEngineTests/testSuspendedDeskRejectsTopicChangesAndDoesNotCreatePersonalDirectories \
            RoomHandoffTests/testDiscussionDraftIsAcceptedOnlyIfTheProjectOrRoundtableActuallyPostsIt \
            ScheduleAndReferenceTests/testValidScheduleWithSuspendedStorageReportsTheActualReason \
            ScheduleAndReferenceTests/testScheduleRefusalsPreserveNamesAndDoNotReportEveryTick \
            LoungeRoomEngineTests/testSummaryProgressAndFailureStayOutOfRoomHistory \
            RoundtableEngineTests/testRoundtableRefusalsPreserveLimitAndTypedPathInBothLanguages \
            ScheduleAndReferenceTests/testRejectedImagePublicationRollsBackOnlyTheNewFilesAndAllowsRetry \
            LiveStageSetupTests/testPendingRestoreDoesNotTouchTheStageAndMemoryOnlyDoesNotRunIt \
            LoungeRoomEngineTests/testARoomWithNobodyToAnswerTurnsTheMessageAwayAndPostsNothing \
            RoundtableEngineTests/testPreparationThenRevealOpensDeliberationWithTheLeadsIssueList \
            ProjectFlowCoordinatorTests/testPausedJobRetainsTheSavedStageAndTaskCallsKeepTheirOwnLabels \
            ProjectFlowCoordinatorTests/testAQuotaFailureRecordsAWaitAndPausesTheProject \
            QuotaAndStateTests/testAProjectWaitHoldsTheSharedAccountUntilItsResetPasses \
            CommandLockPublicationTests/testManagedClaimDoesNotTouchTheArchiveOrQueueASave \
            CommandRoomHubTests/testARoomIsNotCreatedWhileNothingCanBeSavedAndTheReasonIsShown \
            CommandRoomEngineTests/testOwnerMessagesWaitWhilePausedAndAQuestionReachesTheOwner \
            CommandRoomEngineTests/testADeletionWaitsForTheOwnerAndIsCommittedOnceApproved \
            DeskEngineTests/testDeskFailureIsSavedInTheChosenLanguageWithoutTranslatingModelDetails \
            LoungeRoomEngineTests/testChangingLanguageKeepsPreviousOwnerLabelsAndLiteralMessages \
            StreamOutputCompatibilityTests/testDeskLanguageChangeDoesNotHideTheFirstFrameOrTurnRealTextIntoAPlaceholder \
            StreamOutputCompatibilityTests/testTaskKeepsShortSuccessAndIgnoresProgressDuringTheNextReview \
            StreamOutputCompatibilityTests/testMinutesAllowOneCharacterAndNeverReinterpretALiteralRunningFrame \
            LiveShowEngineTests/testLiveProgressStartsFreshForEverySpeakerAndClosesEachEntry \
            ProjectFlowCoordinatorTests/testAPlanRunsItsRoundInACopyAndWritesOnlyAfterAcceptance \
            ProjectFlowTests/testOnlyAnExplicitReviewVerdictCanPass \
            ProjectFlowTests/testReviewRepairsUnescapedQuotesInSummaryAndFinding \
            ProjectFlowTests/testReviewRepairsLiteralLineBreaksButKeepsValidEscapes \
            ProjectFlowTests/testReviewAllowsWhitespaceOnFenceWithoutAcceptingSurroundingText \
            ProjectFlowCoordinatorTests/testRepairedReviewsRequestOneCorrectionThenWaitForAcceptance \
            ProjectFlowCoordinatorTests/testUnreadableReviewerTextStaysWithTheFailedTaskAcrossReload \
            ProjectFlowCoordinatorTests/testUnreadableReviewPausesAndRetriesOnlyTheReview \
            ProjectFlowCoordinatorTests/testUnreadableReviewCannotMergeAtReturnLimit \
            VTubeStudioClientTests/testRigDiagnosticReachesOnlyTheConnectedMembersSample \
            ProjectStorageTests/testApproveWorkflowRequiresStorage \
            ProjectStorageTests/testResumeRequiresStorage \
            ProjectModifiedRoundTests/testRepeatingAfterTransferRunsTheOriginalBeforeAnUnrelatedRevision \
            ProjectModifiedRoundTests/testOnlyAFullMatchOfEveryReportedFileCanContinueWithoutAsking \
            ProjectModifiedRoundTests/testAnUnremovableCopyAfterAFailedSaveCannotStandInForTheMissingWork \
            ProjectMergeLimitTests/testContinueDeliversASupplementAfterInterruptedMergeExceedsBudget \
            ProjectMergeLimitTests/testFailedRecoverySaveKeepsTheInterruptionAndDoesNotSend \
            ProjectMergeLimitTests/testInterruptedPartialMergeResumesOnItsCopyOnTheFirstContinue \
            ProjectMergeLimitTests/testNoSecondDispatchBeforeNewInputAfterPartialMerge \
            ProjectMergeLimitTests/testUnwindingAnOversizedTaskOnlyRestoresMatchingJournaledPaths \
            ProjectMergeLimitTests/testRecoveryWaitsForTheSameJournalAndNoNewWriteBack \
            ProjectMergeLimitTests/testUnwindChecksEveryPathBeforeItReversesAnAdditionAndADeletion \
            ProjectMergeLimitTests/testDisputeAndFailedTaskCannotBeDispatchedByRecoveringAnotherTask \
            ProjectModifiedRoundTests/testReopenedRoundChecksCombinedBytesAndKeepsTheSecondTaskForRetry \
            ProjectReportCompatibilityTests/testPortableReportNeedsTheExactContentsToSkipConfirmation \
            CommandRoomEngineTests/testAWorkerClaimsCommitsAndTheCommanderHearsTheResult \
            OBSShowDirectorTests/testMissingSourcesKeepHostAndStreamInParticipantOrder \
            OBSShowDirectorTests/testSceneFailureRetainsProtocolCodeAndInput \
            OBSOpeningSafetyTests/testRecheckStopsBeforeAnotherLookupIfStoppedOrReconnected \
            OBSOpeningSafetyTests/testRepeatedStaleAnswersShareOneDeadline \
            OBSOpeningSafetyTests/testFirstStaleReplyStartsTheGracePeriodAfterASlowLookup \
            OBSOpeningSafetyTests/testNoLookupIfTheRetryWakesAtOrAfterTheDeadline \
            OBSOpeningSafetyTests/testAStaleReplySpendsTheBudgetBeforeSchedulingAnotherRetry \
            OBSOpeningSafetyTests/testCorrectAnswerAfterDeadlineIsNotTrusted \
            OBSStopNoticeTests/testAStopOBSNeverConfirmsAsksTheOwner \
            OBSStopNoticeTests/testStopLimitBeginsOnlyAfterOBSAcceptsTheRequest \
            OBSStopNoticeTests/testARetryOBSAcceptsNoLongerAsksTheOwner \
            OBSAudioRefreshTests/testOpeningFinishesBeforeBodySessionSpeaks \
            OBSAudioRefreshTests/testOnlyAWaiterOfARunningShowReportsTheDelay \
            OBSAudioRefreshTests/testTheDelayNeverReplacesAMoreSpecificWarning \
            LiveStageDirectorTests/testLinesPlayInOrderAndTheStageClearsTheSpeakerAfterwards \
            LiveShowEngineTests/testRejectedInputStaysOutOfNotesTranscriptAndNextPrompt \
            LiveShowEngineTests/testBodyTurnTimeoutMatchesTheSessionDeadlineAndSpeaker \
            LiveShowEngineTests/testCoHostsTakeTurnsUntilTheLimitAndTheShowCloses; do
    grep -Fq "$name" cases.txt || { echo "Missing workflow: $name" >&2; exit 1; }
done
# SwiftPM can link a package-wide test bundle or one bundle per test target.
# This build directory is fresh and contains only the isolated package.
bin="$(swift build --show-bin-path)"
for bundle in "$bin"/*.xctest; do
    # Native SwiftPM also puts a .dSYM directory alongside the executable.
    exe="$bundle/Contents/MacOS/$(basename "$bundle" .xctest)"
    [[ -f "$exe" && -x "$exe" ]] || { echo "Missing XCTest binary: $exe" >&2; exit 1; }
    otool -L "$exe" > links.txt
    grep -Fq 'libSystem' links.txt || { echo "No link information for $exe" >&2; exit 1; }
    if grep -E '/(SwiftUI|AppKit|Combine|PDFKit|AVFAudio|AVFoundation|ImageIO|CoreGraphics)\.framework/' links.txt; then
        echo 'Unexpected framework in the Core-only replay' >&2
        exit 1
    fi
done
swift test --skip-build
