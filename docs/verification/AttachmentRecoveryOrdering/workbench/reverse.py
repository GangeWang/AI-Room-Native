"""Run three independent controls only in an isolated macOS archive with the #541 test installed."""
from pathlib import Path
import sys, csv, hashlib, subprocess, json, os
from replay import run,need

docs=Path(__file__).resolve().parent
sha=lambda b:hashlib.sha256(b).hexdigest()
need(sys.platform=='darwin' and len(sys.argv)==3,'python3 -B reverse.py <case-root> <new-output-directory>')
base=Path(sys.argv[1]).resolve()
src=base/'src'
build=base/'build'
out=Path(sys.argv[2]).resolve()
need(not out.exists() and base in out.parents and src not in out.parents,'choose fresh directory under case-root')
need(src.is_dir() and src.resolve()==src and not (src/'.git').exists() and build.resolve()==build and
     (build/'CACHEDIR.TAG').is_file(),'expected isolated archive and existing build')
bundle=build/'out/Products/Debug/AIROOMNativeTests.xctest'
probe=src/'macos/Tests/AIROOMNativeTests/WorkbenchLock541.swift'
manifest=docs/'SHA256SUMS'
need(sha(manifest.read_bytes())=='a6a29ee04fbc1f94e188aae21531f7a86471c2d5e3c93d1644177f11a4e8889f','wrong snapshot')
hashes={src/r[66:]:r[:64] for r in manifest.read_text().splitlines()}
def verify():
    need(len(hashes)==38 and probe.read_bytes()==(docs/probe.name).read_bytes(),'wrong candidate')
    for path,digest in hashes.items():
        need(path.resolve()==path and src in path.parents and sha(path.read_bytes())==digest,'input changed '+path.name)
def compile_case(key):
    with (out/(key+'-build.log')).open('xb') as log:
        cmd=['swift','build','--build-tests','--scratch-path','../build','--disable-automatic-resolution','-j','2']
        subprocess.run(cmd,cwd=src,env=dict(os.environ,AIROOM_LIVE_CLI='0',AIROOM_LIVE_VTS='0',GIT_ALLOW_PROTOCOL='file'),
                       stdout=log,stderr=subprocess.STDOUT,check=True,timeout=240)
cases=[
    ('blocking','core/Sources/AIROOMCore/ArchiveState.swift',
       'try persistence.save(snapshot, waiting: false, verifying: verifying)',
       'try persistence.save(snapshot, waiting: true, verifying: verifying)',
       'wait expired real draft autosave'),
    ('early-quit','macos/Sources/AIROOMNative/AIROOMNativeApp.swift',
       'guard lifecycle.host.writesPending else { return mayLeave() ? .terminateNow : .terminateCancel }',
       'guard !lifecycle.host.writesPending else { return mayLeave() ? .terminateNow : .terminateCancel }',
       'quit not deferred'),
    ('lost-edit','core/Sources/AIROOMCore/WorkstationHost.swift',
       'state.saveBeforeQuit(desk.editing.drafts, commandsPending: commands.takePendingSaveForQuit(),\n                                     retryFailure: false)',
       '_ = ready',
       'reopened drafts differ')]
verify()
out.mkdir()
with (out/'results.tsv').open('x',encoding='utf-8',newline='') as file:
    tsv=csv.writer(file,delimiter='\t',lineterminator='\n')
    tsv.writerow(['id','source','original-sha256','changed-sha256','expected','observed','restored-sha256','rerun'])
    for name,rel,before,after,reason in cases:
        verify()
        source=src/rel
        original=source.read_bytes()
        need(source in hashes and original.count(before.encode())==1,'control mismatch')
        changed=original.replace(before.encode(),after.encode())
        print('CONTROL',name,flush=True)
        source.write_bytes(changed)
        try:
            compile_case(name)
            try:run(bundle,out/name)
            except RuntimeError as error:
                need(str(error)=='XCTest did not complete exactly once','not a test failure')
            log=(out/name/'xctest.log').read_text(errors='replace')
            result=json.loads((out/name/'report.json').read_bytes())
            found=(result['xctestExit']==1 and result.get('archiveUnchangedWhileHeld') and result.get('heldMs',0)>=2000
                   and log.count("Test Case '-[AIROOMNativeTests.WorkbenchLock541 testEditNavigateStopAndQuit]' failed")==1
                   and ('UI541 failure '+reason) in log and ('failed - UI541 '+reason) in log)
        finally:
            need(source.read_bytes()==changed,'intervening change')
            source.write_bytes(original)
            verify()
            compile_case(name+'-restored')
            run(bundle,out/(name+'-restored'))
            verify()
        tsv.writerow([name,rel,sha(original),sha(changed),reason,reason if found else 'unexpected',sha(source.read_bytes()),'passed'])
        file.flush()
        need(found,'wrong failure in '+name)
print('3 expected failures, each restored, all 38 files matched',flush=True)
