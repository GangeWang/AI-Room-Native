"""Controlled source removals for an isolated QA copy. No Git operations."""
from pathlib import Path
from contextlib import contextmanager
import hashlib, json, os, re, shutil, subprocess, sys, tempfile
PACKAGE = Path('core/Packages/AIROOMFiles')
FILES = PACKAGE / 'Sources/AIROOMFiles'
PORTABLE = 'OriginalRetentionTests'
WINDOWS = 'WindowsOriginalRecoveryTests'
BAD = PORTABLE + '/testUnknownSlotForeignSnapshotAndMismatchedTargetNeverCreateEvidence'
ALTERED = PORTABLE + '/testUntrustedReceiptCannotSelectAnotherTargetOrReplaceTheProofBeingRetired'
BATCH = PORTABLE + '/testSeveralDeletionsAndReverseExchangeSurviveReopenInTheirOwnLocations'
WIN = WINDOWS + '/'
portable = [
    ('path', 'path.utf8.elementsEqual(item.path.utf8),', 'true,', BAD, 'a valid slot is paired with a different target'),
    ('snapshot', 'snapshot.path.utf8.elementsEqual(item.snapshot.path.utf8) else', 'true else', BAD, 'a matching basename outside the transaction is accepted'),
    ('same-id', 'installed != receipt.original.id,', 'true,', BAD, 'one entry is incorrectly both sides of an exchange'),
    ('volume', 'installed.volume == receipt.original.id.volume,', 'true,', BAD, 'an installed entry from a different volume is accepted'),
    ('other-slot', 'destinations[other]?.utf8.elementsEqual(path.utf8) == true', 'true', ALTERED, 'before and after names no longer agree'),
    ('target-alias', 'path.split(separator: "/").last?.lowercased() != receipt.name.lowercased()', 'true', ALTERED, 'the target can be its own backup'),
    ('transaction', 'receipt.transaction == transaction, let path', 'let path', ALTERED, 'a foreign transaction is accepted'),
    ('token', 'receipt.record == record.lastPathComponent', 'true', ALTERED, 'the record now selects an unrelated token'),
    ('retirement', 'guard try read(record).receipt == item.receipt else', 'guard try read(record).receipt.token == item.receipt.token else', ALTERED, 'the evidence changed since verification'),
    ('archive', 'if let record = try records(in: directory, files: files).first {', 'if let record = try records(in: directory, files: files).first, false {', BATCH, 'manual archival can drop a live original receipt'),
]
native = [
    ('links', 'WindowsOriginals.swift', 'guard info.nNumberOfLinks == 1 else', 'guard true else',
     WIN + 'testSubstitutionAtTheRetainedNameAndExtraLinkAreNeverRetired', 'the extra link wrongly permits retirement'),
    ('published-id', 'WindowsOriginals.swift', 'guard actual.id == installed,', 'guard true,',
     WIN + 'testAChangedInstallationIDCannotAuthorizeRetirement', 'the installed ID differs in its upper half'),
    ('retained-proof', 'WindowsOriginals.swift', 'actual == expected || actual == archived else', 'true else',
     WIN + 'testAChangedInstallationIDCannotAuthorizeRetirement', 'the retained ID differs in its upper half before the installation is inspected'),
    ('installed-access', 'WindowsOriginals.swift', '                  sameAccess,', '                  true,',
     WIN + 'testChangingThePublishedAccessRulesPreservesBothEntries', 'changed rules on the destination authorize losing the original'),
    ('inheritance', 'WindowsOriginals.swift', 'WindowsUndoMetadata.Access.equivalentInSameFolder(held.value, current.value)', 'false',
     WIN + 'testExchangePreservesCustomRulesStreamsDatesAndLookalikes', 'Windows added inheritance bookkeeping to a protected DACL'),
    ('archive-transition', 'WindowsOriginals.swift', 'if exchange { archived.attributes =', 'if false { archived.attributes =',
     'WindowsFileTreeTests/testAcceptingAndUndoingKeepTheOwnersRulesAttributesAndDate', 'Windows marks the hidden backup for archive when replaced'),
    ('old-bytes', 'WindowsOriginals.swift', 'guard try WorkspaceRoot.same(held, WorkspaceRoot.required(snapshot)),', 'guard true,',
     WIN + 'testChangedMainStreamWithOriginalTimestampIsNotDiscarded', 'the old entry has the recorded timestamp but different bytes'),
    ('access', 'WindowsOriginals.swift', 'access: WindowsUndoMetadata.Access(file).descriptor,', 'access: nil,',
     WIN + 'testChangedRetainedAccessIsNotDiscardedByManualAcceptance', 'a new DACL on the original goes unnoticed'),
    ('delete-record', 'WindowsWorkspaceRoot.swift', 'ledger = preparation?.originals', 'ledger = nil',
     WIN + 'testDeletionReturnsExactOriginalAfterBusyReaderCloses', 'no record remains after the original moved'),
    ('reverse-date', 'WindowsOriginals.swift', 'if reverse { try WindowsUndoMetadata.restoreWriteTime', 'if false { try WindowsUndoMetadata.restoreWriteTime',
     WIN + 'testExchangePreservesCustomRulesStreamsDatesAndLookalikes', 'the reverse copy drops the timestamp'),
    ('extra-stream', 'WindowsOriginals.swift', 'streams: WindowsDownload.inventory(url, file: file, digest: digest)', 'streams: [:]',
     WIN + 'testExtraRetainedStreamIsNotPartOfTheSnapshot', 'an unknown stream escapes detection even with the original timestamp'),
    ('attributes', 'WindowsOriginals.swift', 'attributes: revision.attributes,', 'attributes: 0,',
     WIN + 'testTimestampOrFlagAloneBlocksRetirement', 'the original was hidden since the exchange'),
    ('preflight', 'WorkspaceDirectory.swift', 'return try workspaceIO { try root.settleOriginals(preparation, restoring: true, checking: true) }', 'return []',
     WIN + 'testBusySecondOriginalBlocksTheWholePlanUntilRetry', 'an earlier entry moved before checking the reader on the second entry'),
    ('manual', 'DeskRecovery.swift', 'try workspaceIO { try WorkspacePreparation.requireNoOriginals(in: transactionFolder(record.id, beside: journal)) }', '_ = record',
     WIN + 'testChangedRetainedAccessIsNotDiscardedByManualAcceptance', 'manual archive can lose the only evidence of a changed original'),
]
def require(ok, why):
    if not ok: raise RuntimeError(why)

def digest(data):
    return hashlib.sha256(data).hexdigest()

def change(text, old, new):
    require(text.count(old)==1, 'expected exactly one anchor: '+repr(old))
    return text.replace(old,new,1)

@contextmanager
def temporary_edits(changes):
    original={p:p.read_bytes() if p.exists() else None for p in changes}
    done=[]
    try:
        for p,data in changes.items():
            require(not p.is_symlink() and p.parent.is_dir(), 'unexpected input: '+str(p))
            p.write_bytes(data)
            done.append(p)
        yield
    finally:
        for p in reversed(done):
            require(p.read_bytes()==changes[p], 'source was edited concurrently: '+str(p))
            prior=original[p]
            if prior is None: p.unlink()
            else:
                p.write_bytes(prior)
                require(p.read_bytes()==prior,'source restoration failed')

def test_command(scratch, selector):
    return ['swift','test','--scratch-path',str(scratch),'--disable-automatic-resolution','-j','2','--filter',selector]

def test(root, scratch, logs, selector, name, fail=False, skip_build=False, switch=None, temp=None):
    args=test_command(scratch,selector)
    if skip_build and sys.platform=='win32' and '/' in selector:
        # The project's own multi-process tests use the same native selector.
        bins=[p.resolve() for p in (scratch/'out/Products').glob('Debug-*/AIROOMCoreTests-test-runner.exe')]
        require(len(bins)==1 and scratch in bins[0].parents,'missing or ambiguous package test executable')
        args=[str(bins[0]),'AIROOMCoreTests.'+selector]
    elif skip_build:args.insert(2,'--skip-build')
    env=dict(os.environ)
    if args[0]!='swift':
        library=Path(env['SDKROOT']).resolve().parents[1]/'Library'
        bins=[library/(name+'-6.4.4')/'usr/bin64' for name in ('XCTest','Testing')]
        require(all((p/dll).is_file() for p,dll in zip(bins,['XCTest.dll','Testing.dll'])),'Swift 6.4.4 x64 runtime missing')
        env['PATH']=os.pathsep.join(list(map(str,bins))+[env['PATH']])
    if temp:env.update(TMP=str(temp),TEMP=str(temp))
    env.pop('QA535_TEST_REMOVAL',None)
    if switch:env['QA535_TEST_REMOVAL']=switch
    print(name, subprocess.list2cmdline(args),flush=True)
    log=logs/(name+'.log')
    with log.open('xb') as output:
        rc=subprocess.run(args,cwd=root,env=env,stdout=output,stderr=subprocess.STDOUT).returncode
    if args[0]!='swift' and rc & 0xffffffff==0xc0000135:
        # Some toolchains add XCTest's DLL directory only for 'swift test'.
        log.rename(log.with_suffix('.missing-runtime.log'))
        args=test_command(scratch,selector)
        args.insert(2,'--skip-build')
        print('Retry with SwiftPM runtime paths',subprocess.list2cmdline(args),flush=True)
        with log.open('xb') as output:
            rc=subprocess.run(args,cwd=root,env=env,stdout=output,stderr=subprocess.STDOUT).returncode
    body=log.read_text(errors='replace')
    cases=[s for s in body.splitlines() if 'Test Case' in s and (' failed (' in s or ' passed (' in s or ' skipped (' in s)]
    selected=selector.split('/')[-1]
    failures=[s for s in cases if ' failed (' in s]
    if fail:
        require(rc!=0 and len(failures)==1 and len(cases)==1 and selected in failures[0],
                'expected exactly the targeted assertion failure. See '+str(log)+'\n'+body[-1600:])
    else:
        require(rc==0 and not failures and cases and not any(' skipped (' in s for s in cases),
                'expected passing tests. See '+str(log)+'\n'+body[-2100:])
        if '/' in selector: require(len(cases)==1 and selected in cases[0], 'wrong restoration selector')
        elif '|' in selector:
            for cls in selector.split('|'): require(any(cls in s for s in cases),'no tests in '+cls)
    return dict(cmd=args,rc=rc,tests=len(cases),failures=failures,log=log.name,sha256=digest(log.read_bytes()),switch=switch)

def native_file(root,leaf):
    return root / ('core/Sources/AIROOMCore' if leaf in ('WorkspaceDirectory.swift','DeskRecovery.swift') else FILES) / leaf

def instrument_checks(root):
    # Inject only into a temporary validation copy. Each worker receives exactly
    # one switch, then a fresh process runs the same test with all guards on.
    changes={}
    for tag,leaf,old,new,selector,reason in native:
        file=native_file(root,leaf)
        content=changes.get(file,file.read_bytes()).decode()
        disabled='(ProcessInfo.processInfo.environment["QA535_TEST_REMOVAL"] == "'+tag+'")'
        if tag in ('links','published-id'):
            changed=old.replace('guard ','guard '+disabled+' || ',1)
        elif tag=='old-bytes':
            changed=old.replace('guard try ','guard try '+disabled+' || ',1)
        elif tag=='retained-proof':
            changed=disabled+' || '+old
        elif tag=='installed-access':
            changed=old.replace('sameAccess',disabled+' || sameAccess',1)
        elif tag=='inheritance':
            changed='(!'+disabled+' && '+old+')'
        elif tag=='archive-transition':
            changed=old.replace('if exchange {','if exchange && !'+disabled+' {',1)
        elif tag=='preflight':
            changed='if '+disabled+' { return [] }\n        '+old
        elif tag=='manual':
            changed='if !'+disabled+' { '+old+' }'
        elif tag=='reverse-date':
            changed=old.replace('if reverse {','if reverse && !'+disabled+' {',1)
        else:
            prefix='ledger = ' if tag=='delete-record' else old.split(': ')[0]+': '
            comma=',' if old.endswith(',') else ''
            changed=prefix+disabled+' ? '+new[len(prefix):].rstrip(',')+' : '+old[len(prefix):].rstrip(',')+comma
        changes[file]=change(content,old,changed).encode()
    return changes

def native_batch(root,scratch,logs):
    changes=instrument_checks(root)
    before={file:digest(file.read_bytes()) for file in changes}
    cases=[]
    with temporary_edits(changes):
        test(root,scratch,logs,WINDOWS,'batch-intact')
        for tag,leaf,old,new,selector,reason in native:
            file=native_file(root,leaf)
            failed=test(root,scratch,logs,selector,tag+'-removed',True,skip_build=True,switch=tag)
            restored=test(root,scratch,logs,selector,tag+'-restored',skip_build=True)
            cases.append(dict(name=tag,file=leaf,original=old,mutation=new,expected=reason,selector=selector,
                              originalSHA=before[file],instrumentedSHA=digest(changes[file]),removed=failed,restored=restored))
            (logs/'mutations.json').write_text(json.dumps(cases,indent=2)+'\n')
    require(all(digest(path.read_bytes())==sha for path,sha in before.items()), 'candidate drift')
    test(root,scratch,logs,PORTABLE+'|'+WINDOWS,'batch-clean-rebuilt')
    print('Restored and verified',len(cases),'individually switched native guards',flush=True)

def reverse(root, scratch, logs, windows):
    variants=[(name,'OriginalRetention.swift',old,new,case,reason) for name,old,new,case,reason in portable]
    if windows: variants+=native
    cases=[]
    for tag,leaf,old,new,selector,reason in variants:
        file=native_file(root,leaf) if windows else root/'Sources/AIROOMFiles'/leaf
        before=file.read_bytes()
        changed=change(before.decode(),old,new).encode()
        with temporary_edits({file:changed}):
            negative=test(root,scratch,logs,selector,tag+'-removed',True)
        restored=test(root,scratch,logs,selector,tag+'-restored')
        require(file.read_bytes()==before,'candidate drift after restore')
        cases.append(dict(name=tag,file=leaf,original=old,mutation=new,expected=reason,selector=selector,
                          originalSHA=digest(before),alteredSHA=digest(changed),removed=negative,restored=restored))
        (logs/'mutations.json').write_text(json.dumps(cases,indent=2,ensure_ascii=False)+'\n',encoding='utf-8')
    print('Restored and verified',len(cases),'mutations',flush=True)

if __name__=='__main__':
    require(sys.platform=='darwin','Use windows535.py on Windows')
    root=Path.cwd()
    output=Path(__file__).resolve().parent
    logs=output/(sys.argv[1] if len(sys.argv)>1 else 'mac-reverse')
    logs.mkdir(exist_ok=False)
    # Isolate the Files leaf tests, without altering the product worktree.
    with tempfile.TemporaryDirectory(prefix='535-',dir=logs) as temp:
        isolated=Path(temp)/'AIROOMFiles'
        shutil.copytree(root/PACKAGE,isolated,ignore=shutil.ignore_patterns('.build','.swiftpm'))
        shutil.copyfile(root/'core/Tests/AIROOMCoreTests/OriginalRetentionTests.swift',isolated/'Tests/AIROOMFilesTests/OriginalRetentionTests.swift')
        scratch=Path(temp)/'build'
        test(isolated,scratch,logs,PORTABLE,'control')
        reverse(isolated,scratch,logs,False)
        test(isolated,scratch,logs,PORTABLE,'final')
