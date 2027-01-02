"""Run from an isolated Windows candidate, inside normal31.py's four-core job.
Only instrument the isolated copy, undo every edit and compare source bytes.
Requires reverse535.py and DeskCrashProbe535.swift beside this file.
"""
from pathlib import Path
import argparse, ctypes, json, os, subprocess, sys, tempfile, uuid
from reverse535 import FILES, change, digest, native_batch, require, reverse, temporary_edits, test
here=Path(__file__).resolve().parent
root=Path.cwd().resolve()
suite='OriginalRetentionTests|WindowsOriginalRecoveryTests|InterruptedPreparationTests|WindowsDeleteRecoveryTests|WindowsDownloadUndoTests|WindowsRemovalTests|ProjectWriteRecoveryTests'
pins={'swift-crypto':'df01f95c89b1e93435419ed15ffd51c9d98293db','swift-asn1':'298eca20ac3bff311aea140d21ee221f1cc04460'}
def guard(scratch,logs):
    require(sys.platform=='win32' and (here/'535-review.txt').read_text().strip()==str(here)
            and not (root/'.git').exists(), 'expected fresh isolated Windows archive')
    from ctypes import wintypes as w
    k=ctypes.WinDLL('kernel32',use_last_error=True)
    in_job=w.BOOL()
    proc,system=ctypes.c_size_t(),ctypes.c_size_t()
    require(k.GetProcessAffinityMask(w.HANDLE(-1),ctypes.byref(proc),ctypes.byref(system)) and proc.value==255,'four-core mask absent')
    require(k.IsProcessInJob(w.HANDLE(-1),None,ctypes.byref(in_job)) and in_job.value,'start via normal31.py')
    require(here==root.parent and root.name.lower()=='src' and (root/'Package.swift').is_file(),'expected isolated sibling src')
    for path in [scratch,logs]:
        require(path!=root and root not in path.parents,'use external scratch and evidence directories')
    require(not (root/FILES/'WindowsOriginals.swift').is_symlink() and (root/FILES/'WindowsOriginals.swift').is_file(),'wrong candidate')
    require({p['identity']:p['state']['revision'] for p in json.loads((root/'Package.resolved').read_bytes())['pins']}==pins,'unexpected dependencies')
    os.environ.update(AIROOM_LIVE_CLI='0',AIROOM_LIVE_VTS='0',GIT_ALLOW_PROTOCOL='file',GIT_TERMINAL_PROMPT='0',
                      NUMBER_OF_PROCESSORS='4',SWIFTPM_MAX_CONCURRENT_OPERATIONS='2')
    if all((scratch/'checkouts'/dep/'.git').exists() for dep in pins):
        os.environ['GIT_CONFIG_COUNT']='2'
        for i,(dep,commit) in enumerate(pins.items()):
            repo=scratch/'checkouts'/dep
            got=subprocess.check_output(['git','-C',str(repo),'rev-parse','HEAD'],text=True).strip()
            require(got==commit,'unexpected local dependency '+dep)
            os.environ['GIT_CONFIG_KEY_'+str(i)]='url.'+repo.as_uri()+'.insteadOf'
            os.environ['GIT_CONFIG_VALUE_'+str(i)]='https://github.com/apple/'+dep+'.git'
    print('Verified Windows job mask 255, swift -j 2, offline pinned dependencies.',flush=True)

def instruments(root):
    workspace=root/FILES/'WindowsWorkspaceRoot.swift'
    exchange=root/FILES/'WindowsOriginals.swift'
    s=workspace.read_bytes().decode()
    def after(anchor,extra):
        nonlocal s
        s=change(s,anchor,anchor+extra)
    after('            try created(file)','''
            let point535 = destination.deletingLastPathComponent().lastPathComponent == "nested"
                && destination.lastPathComponent.hasPrefix(".airoom-")
                ? ProcessInfo.processInfo.environment["QA535_POINT"] : nil
            if point535 == "empty" { ExitProcess(83) }
            var length535 = 0''')
    after('                try write(bytes, to: file)','''
                length535 += bytes.count
                if point535 == "half", length535 == 65_536 { ExitProcess(83) }''')
    after('                    prepared = true','''
                    let fault535 = path == "nested/payload.bin" ? ProcessInfo.processInfo.environment["QA535_POINT"] : nil
                    if fault535 == "before-rename" { ExitProcess(83) }''')
    after('                    } else { try Self.install(temporary, as: file, path) }','''
                    if fault535 == "after-rename" { ExitProcess(83) }''')
    after('                let revision: WindowsRemoval.Revision\n                do { revision = try WindowsRemoval.Revision(file.value) }','''
                if path == "nested/payload.bin", ProcessInfo.processInfo.environment["QA535_POINT"] == "held" { ExitProcess(83) }''')
    # Insert before the do/catch, keeping the two clauses together.
    s=change(s,'''                do { revision = try WindowsRemoval.Revision(file.value) }
                if path == "nested/payload.bin", ProcessInfo.processInfo.environment["QA535_POINT"] == "held" { ExitProcess(83) }''',
             '''                if path == "nested/payload.bin", ProcessInfo.processInfo.environment["QA535_POINT"] == "held" { ExitProcess(83) }
                do { revision = try WindowsRemoval.Revision(file.value) }''')
    e=exchange.read_bytes().decode()
    anchor='                        guard ReplaceFileW(old, new, kept, 0, nil, nil) else { throw WindowsFileCalls.failure() }'
    e=change(e,anchor,anchor+'''
                        if path == "nested/payload.bin", let point = ProcessInfo.processInfo.environment["QA535_POINT"],
                           point == "exchange" || (point == "rollback" && expected.lastPathComponent == "after-1") {
                            ExitProcess(83)
                        }''')
    package=root/'Package.swift'
    manifest=change(package.read_bytes().decode(),'let package = Package(','''products.append(.executable(name: "Probe535", targets: ["Probe535"]))
targets.append(.executableTarget(name: "Probe535", dependencies: ["AIROOMCore"], path: "probe535"))

let package = Package(''').encode()
    lock=root/'Package.resolved'
    locked=json.loads(lock.read_bytes())
    locked['originHash']=digest(manifest)
    entry=root/'core/Sources/AIROOMCore/DeskCrashProbe535.swift'
    require(not entry.exists(),'unexpected existing helper')
    driver=root/'probe535/main.swift'
    main=b'''import AIROOMCore
import WinSDK
var processMask: DWORD_PTR = 0
var systemMask: DWORD_PTR = 0
if !GetProcessAffinityMask(GetCurrentProcess(), &processMask, &systemMask) || processMask != 255 { ExitProcess(87) }
do { try DeskCrashProbe535.run() }
catch { print(error); ExitProcess(84) }
'''
    return {workspace:s.encode(),exchange:e.encode(),entry:(here/'DeskCrashProbe535.swift').read_bytes(),
            driver:main,package:manifest,lock:(json.dumps(locked,indent=2)+'\n').encode()}

def identity(p):
    import msvcrt
    from ctypes import wintypes as w
    k=ctypes.WinDLL('kernel32',use_last_error=True)
    info=(ctypes.c_uint64*3)()
    with p.open('rb') as f:
        if not k.GetFileInformationByHandleEx(w.HANDLE(msvcrt.get_osfhandle(f.fileno())),18,ctypes.byref(info),ctypes.sizeof(info)):
            raise ctypes.WinError(ctypes.get_last_error())
    return tuple(info)

def run_case(binary,artifacts,other,point,cross):
    folder=artifacts/(('cross-' if cross else 'same-')+point)
    folder.mkdir()
    private=folder/'private'
    area=private/'live'
    area.mkdir(parents=True)
    (private/'local-trash').mkdir()
    dest=Path(tempfile.mkdtemp(prefix='p535-',dir=other if cross else folder))
    if cross:(folder/'location.private').write_text(str(dest),encoding='utf-8')
    token=str(uuid.uuid4())
    for target in [dest,private]: (target/'535.guard').write_bytes(token.encode())
    old=b'prior original\n'
    new=bytes(range(256))*512
    payload=dest/'nested'/'payload.bin'
    payload.parent.mkdir()
    previous=dest/'previous.txt'
    for i,(file,prior,nxt) in enumerate([(previous,b'first old\n',b'first new\n'),(payload,old,new)]):
        file.write_bytes(prior)
        (private/('before-'+str(i))).write_bytes(prior)
        (private/('after-'+str(i))).write_bytes(nxt)
    old_id=identity(payload)
    placement=identity(private/'before-1')[0]!=old_id[0]
    require(placement==cross,'requested volume placement is not real')
    users={}
    for content in (b'',old,new,b'user bytes\n'):
        item=payload.parent/('.airoom-'+str(uuid.uuid4()).upper())
        item.write_bytes(content)
        users[item]=(identity(item),item.stat().st_mtime_ns,content)
    def check_users():
        for item,metadata in users.items():
            require((identity(item),item.stat().st_mtime_ns,item.read_bytes())==metadata,'user lookalike changed')
    def invoke(verb,log,expect=0):
        env={k:v for k,v in os.environ.items() if not k.startswith('QA535_')}
        env.update(QA535_CASE=point,QA535_MARKER=token,QA535_PRIVATE=str(private),QA535_TARGET=str(dest))
        if verb=='publish':env['QA535_POINT']=point
        p=subprocess.run([str(binary),verb],env=env,cwd=folder,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=60)
        (folder/(log+'.log')).write_bytes(p.stdout)
        require(p.returncode==expect,folder.name+' '+log+' status '+str(p.returncode)+' '+str(p.stdout[-600:]))
        check_users()
        return p.stdout.decode(errors='replace')
    invoke('publish','writer',83)
    journal=area/'write-back.json'
    receipt=journal.read_bytes()
    record=json.loads(receipt)
    require(not record['rolledBack'] and record['tracksPreparation'] and previous.read_bytes()==b'first new\n','did not reach requested second edit')
    tx=area/('transaction-'+record['id'])
    require((tx/'before-1').read_bytes()==old,'missing old snapshot')
    retained=list(tx.glob('retaining-*.json'))
    sibling=[p for p in payload.parent.glob('.airoom-*') if p not in users]
    if point in ['exchange','rollback','held']:
        require(len(retained)==1,'need one registered original')
        prior=json.loads(retained[0].read_bytes())
        require(prior['slot']==('after-1' if point=='rollback' else 'before-1'),'wrong retained slot')
        is_sibling=point!='held' or cross
        require(prior['besideTarget']==is_sibling,'wrong original placement')
        held=(payload.parent if is_sibling else tx)/(('.airoom-' if is_sibling else '.airoom-retained-')+prior['token'])
        ident=prior['original']['id']
        require(identity(held)==(ident['volume'],ident['low'],ident['high']),'old identity')
        require(held.read_bytes()==(new if point=='rollback' else old),'retained bytes')
        if point!='rollback':require(identity(held)==old_id,'original changed')
        require(sibling==([held] if is_sibling else []),'unexpected sibling')
        if point=='held':require(not payload.exists(),'deletion not applied')
        else:require(payload.read_bytes()==(old if point=='rollback' else new),'unexpected current bytes')
        # A reader opened through Python does not share DELETE. Check that the
        # receipt, old entry and new version survive until this reader closes.
        with held.open('rb') as reader:
            blocked=invoke('recover','reader-busy')
            require('preserved-535 ' in blocked and held.name in blocked and journal.read_bytes()==receipt,'busy original not reported')
            require(reader.read()==(new if point=='rollback' else old),'busy reader lost data')
        if point=='exchange':
            other_name=dest/'rescued-original'
            held.rename(other_name)
            held.write_bytes(old)
            unknown_id=identity(held)
            blocked=invoke('recover','reader-substitution')
            require('preserved-535 ' in blocked and held.name in blocked and journal.read_bytes()==receipt,'substitution not reported')
            require(identity(held)==unknown_id and held.read_bytes()==old and identity(other_name)==old_id,'substitution modified')
            held.unlink()
            other_name.rename(held)
    else:
        require(not retained,'unexpected original receipt')
        entry=json.loads((tx/'preparing.json').read_bytes())
        require(entry['slot']=='after-1','wrong preparation slot')
        prepared=payload.parent/('.airoom-'+entry['token'])
        if point=='after-rename':
            require(payload.read_bytes()==new and not sibling,'post-rename shape')
            installed=payload
        else:
            size={'empty':0,'half':65536,'before-rename':len(new)}[point]
            require(payload.read_bytes()==old and sibling==[prepared] and prepared.read_bytes()==new[:size],'preparation data')
            installed=prepared
        require(identity(installed)==(entry['volume'],entry['number'],entry['upper']),'new identity')
    require('recovered-535' in invoke('recover','reader-retry'),'recovery did not finish')
    require(previous.read_bytes()==b'first old\n' and payload.read_bytes()==old,'round did not reverse both edits')
    require(not list(area.iterdir()),'active records remain')
    require(set(payload.parent.iterdir())==set(users)|{payload},'orphaned sibling')
    if point=='held':require(identity(payload)==old_id,'deletion did not return the original entry')
    print(folder.name,'writer=83 recovery=0 two edits restored; four user files unchanged',flush=True)
    return dict(case=folder.name,writer=83,recovery=0,restored=2,unchanged=4,remaining=0,
                busy=point in ('held','exchange','rollback'),substitution=point=='exchange',
                identityRestored=identity(payload)==old_id)

def replay(scratch,logs,other):
    require(other and other.is_dir() and not other.is_symlink(),'--other must be an existing, separate, private NTFS directory')
    artifacts=logs/'replay'
    artifacts.mkdir()
    edits=instruments(root)
    driver=root/'probe535'
    driver.mkdir()
    try:
        with temporary_edits(edits):
            build=['swift','build','--product','Probe535','--scratch-path',str(scratch),'--disable-automatic-resolution','-j','2']
            print(subprocess.list2cmdline(build),flush=True)
            with (logs/'compile535.log').open('xb') as output:
                status=subprocess.run(build,stdout=output,stderr=subprocess.STDOUT).returncode
            if status:raise RuntimeError((logs/'compile535.log').read_text(errors='replace')[-2600:])
            candidates=[p.resolve() for p in (scratch/'out/Products').glob('Debug-*/Probe535.exe')]
            require(len(candidates)==1 and scratch in candidates[0].parents,'missing native helper')
            binary=candidates[0]
            report=dict(binary=digest(binary.read_bytes()),instrumented={p.relative_to(root).as_posix():digest(data) for p,data in edits.items()},cases=[])
            for cross in (False,True):
                for point in ('empty','half','before-rename','after-rename','exchange','rollback','held'):
                    report['cases'].append(run_case(binary,artifacts,other,point,cross))
                    (logs/'replay.json').write_text(json.dumps(report,indent=2)+'\n')
    finally:
        driver.rmdir()
    test(root,scratch,logs,'OriginalRetentionTests','replay-restored')

def main():
    p=argparse.ArgumentParser()
    p.add_argument('--scratch',type=Path,required=True)
    p.add_argument('--logs',type=Path,required=True)
    p.add_argument('--other',type=Path)
    p.add_argument('--mode',choices=['all','focus','replay','reverse','native'],default='all')
    opts=p.parse_args()
    scratch=opts.scratch.resolve()
    logs=opts.logs.resolve()
    guard(scratch,logs)
    logs.mkdir(parents=True,exist_ok=False)
    tracked=[root/'Package.swift',root/'Package.resolved']+list((root/FILES).glob('*.swift'))+list((root/'core/Tests/AIROOMCoreTests').glob('*Original*Tests.swift'))
    before={p.relative_to(root).as_posix():digest(p.read_bytes()) for p in tracked}
    (logs/'inputs.json').write_text(json.dumps(before,indent=2)+'\n')
    if opts.mode in ('all','focus'):
        test(root,scratch,logs,suite,'focus')
        # Match limit486.py. C: handles cross-volume tests, E: supports the
        # synthetic cloud reparse tags independently of the local provider.
        tree=logs/'tree-temp'
        tree.mkdir()
        test(root,scratch,logs,'WindowsFileTreeTests','tree',skip_build=True,temp=tree)
    if opts.mode in ('all','replay'):replay(scratch,logs,opts.other.resolve() if opts.other else None)
    if opts.mode=='native':native_batch(root,scratch,logs)
    if opts.mode in ('all','reverse'):
        test(root,scratch,logs,'OriginalRetentionTests|WindowsOriginalRecoveryTests','reverse-control')
        reverse(root,scratch,logs,True)
        test(root,scratch,logs,'OriginalRetentionTests|WindowsOriginalRecoveryTests','reverse-final')
    require(all(digest((root/p).read_bytes())==value for p,value in before.items()),'candidate source drift')
    print('Verified byte-for-byte restoration of candidate inputs.',flush=True)

if __name__=='__main__':main()
