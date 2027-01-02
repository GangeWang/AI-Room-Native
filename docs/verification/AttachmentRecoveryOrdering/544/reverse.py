"""Run from the root of the #544 candidate on macOS. Only a new isolated copy is changed."""
from pathlib import Path
import hashlib
import os
import re
import shutil
import subprocess
import tempfile

base = Path.cwd()
output = Path(__file__).resolve().parent
core = "core/Sources/AIROOMCore/"
words = "core/Sources/AIROOMWording/"
host = "cli/Sources/AIROOMHostKit/HostWords.swift"
interrupted = 'AIROOMCoreTests.InterruptedRepairTests/'
first = interrupted + 'testBlockedRollbackIdentifiesOnlyTheLiveFileUntilMovedThenRestoresAndReimports'
mixed = interrupted + 'testOnlyVerifiedRegularCollisionsAreListedEvenWhenOtherRepairsFail'
mac = 'AIROOMNativeTests.BackupPresentationTests/testLocalRollbackFailureReportsHowToRecoverAndClearsAfterRecovery'
phrases = 'AIROOMHostTests.HostWordsTests/testBlockedLocalAttachmentNamesAreVerbatimInOwnerRecoveryInstructionsOnly'
rows = [
    (1, core+'MaterialTransaction.swift',
     'guard staged == current else { throw Occupied() }',
     'guard staged == current else { throw CocoaError(.fileWriteFileExists) }', first),
    (2, core+'MaterialTransaction.swift',
     'if error is Occupied { blocked.insert(PathRules.current.native(target.path)) }',
     'blocked.insert(PathRules.current.native(target.path))', mixed),
    (3, core+'LocalState.swift',
     'remaining: error.remaining, blockedPaths: error.blockedPaths',
     'remaining: error.remaining, blockedPaths: []', mac),
    (4, words+'ErrorPresentation.swift',
     'case let error as AttachmentRollbackError: attachmentRollback(error)',
     'case let error as AttachmentRollbackError: failure(error.localizedDescription)', mac),
    (5, words+'BackupPresentation.swift',
     '.exportFailed(is AttachmentRollbackError): return original',
     '.exportFailed(is AttachmentRollbackError): return adapting(original)', phrases),
    (6, host,
     'case is AttachmentRollbackError:',
     'case is AttachmentRollbackError where false:', phrases),
    (7, host,
     'if error is WorkspaceTypeChange || error is AttachmentRollbackError',
     'if error is WorkspaceTypeChange', phrases),
    (8, core+'MaterialTransaction.swift',
     'try rollback(manifest, in: folder, active: active, pass: .preflight)',
     '_ = manifest', interrupted+'testLateCollisionKeepsTheWholeRepairAndAccountOnHoldUntilReopen'),
    (9, core+'MaterialTransaction.swift',
     'if pass == .apply, (try? identity(recovery)) == repair.recovery,',
     'if (try? identity(recovery)) == repair.recovery,', mixed),
    (10, core+'MaterialTransaction.swift',
     'if pass == .apply { try removeLink(target) }',
     'try removeLink(target)', interrupted+'testLateCollisionKeepsTheWholeRepairAndAccountOnHoldUntilReopen'),
    (11, core+'MaterialTransaction.swift',
     'guard pass == .apply else { return }',
     '_ = pass', interrupted+'testLateCollisionKeepsTheWholeRepairAndAccountOnHoldUntilReopen'),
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
with tempfile.TemporaryDirectory(prefix='qa544-',dir=base/'.build') as unique:
    work=Path(unique)
    repo=work/'copy'
    repo.mkdir()
    (work/'tmp').mkdir()
    for name in ('Package.swift','Package.resolved'):
        shutil.copy2(base/name,repo/name)
    for name in ('core','cli','macos'):
        shutil.copytree(base/name,repo/name,ignore=shutil.ignore_patterns('.build','.swiftpm','dist'))
    with (output/'reverse.tsv').open('w',encoding='utf-8') as stream:
        print('id','path','removed','substituted','case','negative','restored','originalSHA256',sep='\t',file=stream)
        for n,relative,old,new,case in rows:
            path=repo/relative
            original=path.read_bytes()
            if original.count(old.encode())!=1: raise ValueError((n,relative,old))
            label='R%02d'%n
            try:
                path.write_bytes(original.replace(old.encode(),new.encode()))
                negative=launch(work,label+'-mutated',case,True)
            finally:
                path.write_bytes(original)
                if path.read_bytes()!=original: raise ValueError(label+' did not restore')
            restored=launch(work,label+'-restored',case,False)
            print(label,relative,old,new,case,negative,restored,digest(original),sep='\t',file=stream,flush=True)
            print(label,case,negative,restored,flush=True)
