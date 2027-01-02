"""From the Mac repo root with a fresh copy of this script. No live services, no modifications to the candidate."""
from pathlib import Path
import hashlib
import os
import re
import shutil
import subprocess
import tempfile
import sys
base = Path.cwd()
output = Path(__file__).resolve().parent
core = 'core/Sources/AIROOMCore/'
native = 'macos/Sources/AIROOMNative/'
cli = 'cli/Sources/AIROOMHostKit/'
words = 'core/Sources/AIROOMWording/'
archive = 'AIROOMCoreTests.ArchiveWriteTests/'
serial = archive + 'testTwoSecondLockKeepsEditsResponsiveAndCopiesInTheirOriginalOrder'
confirm = archive + 'testQueuedEditCannotAuthorizeACommitOrOverwriteARestore'
refusal = archive + 'testSynchronousMainThreadStorageRefusesContentionWithoutReportingFalseSuccess'
host = 'AIROOMHostTests.HostSessionTests/'
quit = host + 'testAWaitingBackupLeavesDraftPageAndStopCallsAvailableAndDefersQuit'
mac = 'AIROOMNativeTests.WorkbenchEnvironmentTests/testDelegateDefersQuitUntilTheBackupAndLastDraftReachDisk'
language = 'AIROOMNativeTests.BackupPresentationTests/testBusyAndTimedOutWritesExplainTheNextStepInBothLanguages'
drain = archive + "testDisconnectExtendsOnlyUnstartedEditsAndDoesNotSpinOrRepeatSideEffects"
eof = host + "testEOFWaitsForTheLastAcceptedDraftWhenTheArchiveIsBusy"
rows = [
 (1,core+'ArchiveWriteQueue.swift','pending.append(Request(kind: kind, deadline: .now + timeout, attempt: attempt, failure: onFailure))',
  'pending.insert(Request(kind: kind, deadline: .now + timeout, attempt: attempt, failure: onFailure), at: 0)',serial),
 (2,core+'ArchiveState.swift','try persistence.save(snapshot, waiting: false, verifying: verifying)',
  'try persistence.save(archive, waiting: false, verifying: verifying)',serial),
 (3,core+'ArchiveState.swift','try persistence.save(snapshot, waiting: false, verifying: verifying)',
  'try persistence.save(snapshot, waiting: true, verifying: verifying)',serial),
 (4,core+'LocalState.swift','try writes.requireIdle()', '_ = writes.isBusy',confirm),
 (5,core+'ArchiveState.swift','if latestWrite == revision { lastSaveFailed = false }','lastSaveFailed = false',confirm),
 (6,core+'BackupCenter.swift','guard !store.writes.isBusy else {', 'guard state.persistence != nil else {',confirm),
 (7,core+'ArchiveState.swift','lastSaveFailed = true\n            if reportFailure',
  'if latestWrite == revision { lastSaveFailed = true }\n            if reportFailure',
  archive+'testAnIntermediateWriteFailureCannotTurnAnOlderDiskRevisionIntoASuccessfulCopy'),
 (8,core+'LocalState.swift','catch TransactionFiles.AccessError.busy where !entered',
  'catch TransactionFiles.AccessError.busy',archive+'testRetryDoesNotRepeatAnOperationThatAlreadyEnteredTheLock'),
 (9,core+'ArchiveWriteQueue.swift','guard ContinuousClock.now >= request.deadline else',
  'guard ContinuousClock.now < request.deadline else',archive+'testTimeoutReportsTheFailureThenTheNextRequestStillRuns'),
 (10,core+'ProjectRemoval.swift','try store.writes.requireIdle()','_ = store.writes.isBusy',
  archive+'testPendingSaveStopsProjectDeletionBeforeItsJournalAndLeavesTheProjectOnDisk'),
 (11,core+'HeadlessDeskHost.swift','if ready { state.saveBeforeQuit(session.editing.drafts, retryFailure: false) }',
  'if false, ready { state.saveBeforeQuit(session.editing.drafts, retryFailure: false) }',
  archive+'testQuitCoalescesEditsMadeDuringTheWaitAndASecondRequestRetriesAFailure'),
 (12,cli+'HostSession.swift','await host?.finishPendingWrites(afterDisconnect: true)','_ = host?.writesPending',
  host+'testEOFWaitsForTheLastAcceptedDraftWhenTheArchiveIsBusy'),
 (13,cli+'HostSession.swift','await host.finishPendingWrites()','_ = host.writesPending',quit),
 (14,cli+'Pages/BackupSettings.swift','actions.copy(.backup) { [self] result in\n                reload()\n                changed()\n                reply(result)\n            }',
  'Task { actions.copy(.backup) { [self] result in reload(); changed(); reply(result) } }',quit),
 (15,native+'AIROOMNativeApp.swift','await lifecycle.host.finishPendingWrites()','_ = lifecycle.host.writesPending',mac),
 (16,core+'WorkstationHost.swift','if ready {\n                state.saveBeforeQuit','if false, ready {\n                state.saveBeforeQuit',mac),
 (17,core+'LocalState.swift','if verifying { try verifyBeforeFlush() }','_ = verifying',
  'AIROOMCoreTests.WorkstationHostTests/testBackupAndExportLeaveADamagedFileAloneUntilActualQuit'),
 (18,words+'ErrorPresentation.swift','case ArchiveWriteError.timedOut:', 'case ArchiveWriteError.timedOut where false:',language),
 (19,words+'ErrorPresentation.swift','case ArchiveWriteError.busy:', 'case ArchiveWriteError.busy where false:',language),
 (20,core+'LocalState.swift','try save(state, waiting: !Thread.isMainThread)','try save(state, waiting: true)',refusal),
 (21,core+'LocalState.swift','try backup(drafts: nil, beforeRestore: beforeRestore, waiting: !Thread.isMainThread)',
  'try backup(drafts: nil, beforeRestore: beforeRestore, waiting: true)',refusal),
 (22,core+'LocalState.swift','try exportPortable(to: file, password: password, rounds: rounds, drafts: nil)',
  'try exportPortable(to: file, password: password, rounds: rounds, drafts: nil, waiting: true)',refusal),
 (23,core+'BackupCenter.swift','BackupDrafts(unsaved: snapshot, pending: pending) : pending',
  'BackupDrafts(unsaved: snapshot, pending: pending) : nil',serial),
 (24,core+'BackupCenter.swift','try store.exportPortable(to: file, password: password, drafts: drafts, waiting: false)',
  'try store.exportPortable(to: file, password: password, drafts: drafts, waiting: true)',
  host+'testTwoSecondExportWaitStillLetsTheOwnerChangePagesAndStopAnActiveReply'),
 (25,core+'ArchiveWriteQueue.swift','if disconnected, request.kind == .edit { return false }',
  'if false, request.kind == .edit { return false }',drain),
 (26,core+'ArchiveWriteQueue.swift','request.kind == .copy, retrying || ContinuousClock.now >= request.deadline',
  'request.kind == .copy, ContinuousClock.now >= request.deadline',drain),
 (27,core+'ArchiveWriteQueue.swift','request.kind == .copy, retrying || ContinuousClock.now >= request.deadline',
  'request.kind == .copy, retrying',drain),
 (28,core+'ArchiveWriteQueue.swift','try? await Task.sleep(for: .milliseconds(40))',
  'try? await Task.sleep(for: .milliseconds(0))',drain),
 (29,core+'LocalState.swift','catch ArchiveWriteError.busy where entered',
  'catch ArchiveWriteError.busy where !entered',archive+'testRetryDoesNotRepeatAnOperationThatAlreadyEnteredTheLock'),
 (30,words+'ErrorPresentation.swift','case ArchiveWriteError.interrupted:', 'case ArchiveWriteError.interrupted where false:',language),
 (31,core+'BackupCenter.swift','store.writes.submit(kind: .copy, attempt, onFailure: failed)',
  'store.writes.submit(kind: .edit, attempt, onFailure: failed)',eof),
 (32,cli+'HostSession.swift','await host?.finishPendingWrites(afterDisconnect: true)',
  'await host?.finishPendingWrites(afterDisconnect: false)',eof),
]
def digest(data):
    return hashlib.sha256(data).hexdigest()

def launch(folder, name, case, fail):
    args=['swift','test','-j','2','--package-path',str(folder/'copy'),'--scratch-path',str(folder/'build'),
          '--filter', '^'+case.replace('.',r'\.')+'$']
    env=dict(os.environ, AIROOM_LIVE_CLI="0", AIROOM_LIVE_VTS="0", TMPDIR=str(folder/'tmp'))
    result=subprocess.run(args,env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
    text=result.stdout.decode("utf-8","replace").replace(str(base),'$ROOT').replace(str(Path.home()),'$HOME')
    (output/(name+'.log')).write_text(text)
    completed=re.findall(r"Test Case '-\[([^\]]+)\]' (failed|skipped|passed) \(",text)
    expected=[(case.replace('/',' '),'failed' if fail else 'passed')]
    if completed!=expected or (result.returncode!=0)!=fail:
        raise RuntimeError((name,case,completed,expected,result.returncode))
    return result.returncode

(base/'.build').mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(prefix='qa541-',dir=base/'.build') as unique:
    work=Path(unique)
    repo=work/'copy'
    repo.mkdir()
    (work/'tmp').mkdir()
    for name in ('Package.swift','Package.resolved'):
        shutil.copy2(base/name,repo/name)
    for name in ('core','cli','macos'):
        shutil.copytree(base/name,repo/name,ignore=shutil.ignore_patterns('.build','.swiftpm','dist'))
    focus={int(arg) for arg in sys.argv[1:]}
    failures=[]
    results='reverse.tsv' if not focus else 'reverse-'+'-'.join(map(str,sorted(focus)))+'.tsv'
    with (output/results).open('w',encoding='utf-8') as stream:
        print('id','path','removed','substituted','case','negative','restored','originalSHA256',sep='\t',file=stream)
        for n,relative,old,new,case in rows:
            if focus and n not in focus: continue
            path=repo/relative
            original=path.read_bytes()
            if original.count(old.encode())!=1: raise ValueError((n,relative,old))
            label='R%02d'%n
            try:
                path.write_bytes(original.replace(old.encode(),new.encode()))
                negative=launch(work,label+'-mutated',case,True)
            except RuntimeError as error:
                print(label,error,flush=True)
                failures.append(label)
                continue
            finally:
                path.write_bytes(original)
                if path.read_bytes()!=original: raise ValueError(label+' did not restore')
            try:
                restored=launch(work,label+'-restored',case,False)
            except RuntimeError as error:
                print(label,error,flush=True)
                failures.append(label)
                continue
            print(label,relative,repr(old),repr(new),case,negative,restored,digest(original),sep='\t',file=stream,flush=True)
            print(label,case,negative,restored,flush=True)

if failures: raise RuntimeError(failures)
