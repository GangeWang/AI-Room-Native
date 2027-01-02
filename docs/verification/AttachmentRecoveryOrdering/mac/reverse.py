"""Run one mutation at a time in a disposable macOS copy of the final #543 sources."""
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
core='core/Sources/AIROOMCore/'
native='core/Packages/AIROOMFiles/Sources/AIROOMFiles/ArchiveStagingFiles.swift'
rec=core+'ArchiveWriteRecovery.swift'
shelf=core+'StateBackups.swift'
sealed=core+'SealedFiles.swift'
tests='AIROOMCoreTests.ArchiveWriteRecoveryTests/test'
proofs=tests+'MissingCopiedRenamedAndIncompleteProofsDoNotPreventOpeningOrGrowOnRead'
same=tests+'SameBytesUnderANewIdentityAndAnUnrecognizedSiblingAreUntouched'
draft=tests+'AStoppedDraftBeforeAndAfterPublicationCleansBothTemporaryNames'
metadata=tests+'MetadataErrorsBeforeAndAfterBothBackupUpdatesLeaveNoNewTemporaryNames'
rows=[
 (1,core+'LocalState.swift','ArchiveWriteRecovery(root: root, protector: files.protector).reopen()',
  '_ = root',tests+'OnlyRegisteredNamesAreCollectedAndReopeningAgainIsQuiet'),
 (2,rec,'guard receipt.identity == identity, receipt.record.writer == id,',
  'guard receipt.record.writer == id,',proofs),
 (3,rec,'guard receipt.identity == identity, receipt.record.writer == id,\n                          receipt.record.marker == name else',
  'guard receipt.identity == identity else',proofs),
 (4,rec,'guard try Disk.identity(root, directory: true) == record.root,\n              try Disk.identity(base, directory: true) == record.parent',
  'guard try Disk.identity(base, directory: true) == record.parent',tests+'AnotherRootCannotAdoptMovedStagesAndTheirReceipts'),
 (5,rec,'try Disk.identity(base, directory: true) == record.parent else',
  'true else',tests+'AnOriginalTemporaryCopyInAReplacedBackupFolderIsNotOwned'),
 (6,rec,'guard try Disk.identity(directory, directory: true) == stage.directory else { return false }',
  '_ = stage.directory',tests+'ReplacingJustTheDirectoryDoesNotAuthorizeDeletingItsOriginalChild'),
 (7,rec,'try fingerprint(read) == record.digest else',
  'true else',tests+'EditedPayloadAndExtraHardLinkSurviveEvenWithAValidReceipt'),
 (8,rec,'guard identity.matches(record.item, settingCreationTo: plannedCreation),',
  'guard true,',same),
 (9,rec,'guard entries.count == 1, entries[0].lastPathComponent == record.output.name else',
  'guard entries.contains(where: { $0.lastPathComponent == record.output.name }) else',same),
 (10,native,'guard directory || flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw invalid }',
  '_ = directory',tests+'AnOpenTemporaryFileCannotBeConsumedUntilItsHolderLeaves'),
 (11,sealed,'guard current == journalItem else { return false }','_ = journalItem',
  tests+'OnlyTheLiveJournalWriterMayCleanItsOwnUnpublishedFile'),
 (12,sealed,'        published()\n','        _ = published\n',metadata),
 (13,shelf,'try fm.copyItem(at: source, to: staged)\n            registered()',
  'try fm.copyItem(at: source, to: staged)',metadata),
 (14,native,'return Double(birth) + Double(fraction) / 1_000_000_000 == planned.timeIntervalSince1970',
  'return false',metadata),
 (15,native,'return Double(birth) + Double(fraction) / 1_000_000_000 == planned.timeIntervalSince1970',
  'return true',tests+'OnlyTheCreationDateChosenBeforeBackupIsAllowedToChange'),
 (16,rec,'if reopening, record.output.isTemporary, try disk.entry(at: target) != nil',
  'if false, record.output.isTemporary, try disk.entry(at: target) != nil',draft),
 (17,rec,'for prefix in [Self.writer, Self.copy]','for prefix in [Self.copy, Self.writer]',draft),
 (18,native,'if id.matches(owner, name) { _ = unlinkat(owner, name, 0) }',
  '_ = id',tests+'DeviceFailureCannotReplaceThePrimaryOrTurnProofFailureIntoRepeatedWrites'),
 (19,native,'O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | (directory ? O_DIRECTORY : 0)',
  'O_RDONLY | O_NONBLOCK | O_CLOEXEC | (directory ? O_DIRECTORY : 0)',tests+'SameNameLinksNeverRedirectReclamation'),
 (20,core+'LocalState.swift','if verifying { try verifyBeforeFlush() }\n            try writeState(state)',
  'if verifying { try verifyBeforeFlush() }\n            try writeState(state)\n            try writeState(state)',
  'AIROOMCoreTests.WorkstationHostTests/testQuitSavesTheLastCommandMessageWithoutAnEditorAndWithoutAnExtraWrite'),
 (21,rec,'guard identity.matches(record.item, settingCreationTo: plannedCreation),',
  'guard true,',tests+'MetadataFailureCannotDeleteAnotherFilePutInTheSameSlot'),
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
with tempfile.TemporaryDirectory(prefix='qa543-',dir=base/'.build') as unique:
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
