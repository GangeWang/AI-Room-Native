"""Run just the #541 AppKit case. Own the real data directory lock in this separate process."""
import json, time, subprocess, sys, os, uuid, fcntl
from pathlib import Path

def need(ok, message):
    if not ok:raise RuntimeError(message)

def run(bundle,out):
    need(sys.platform=='darwin' and bundle.name=="AIROOMNativeTests.xctest" and bundle.is_dir(),"macOS XCTest bundle required")
    out.mkdir()
    token=str(uuid.uuid4())
    base=out/token
    base.mkdir(mode=0o700)
    (base/'marker').write_text(token)
    for name in ('home','tmp'): (base/name).mkdir(mode=0o700)
    env=dict(os.environ,PROBE541_TOKEN=token,PROBE541_ROOT=str(base),HOME=str(base/'home'),
             CFFIXED_USER_HOME=str(base/'home'),TMPDIR=str(base/'tmp')+'/',AIROOM_LIVE_CLI='0',AIROOM_LIVE_VTS='0')
    selector='AIROOMNativeTests.WorkbenchLock541/testEditNavigateStopAndQuit'
    tool=subprocess.check_output(['xcrun','--find','xctest'],text=True).strip()
    log=out/'xctest.log'
    report={}
    with log.open("xb") as raw:
        p=subprocess.Popen([tool,'-XCTest',selector,str(bundle)],stdout=raw,stderr=subprocess.STDOUT,env=env,cwd=base)
        try:
            deadline=time.monotonic()+28
            while p.poll() is None and time.monotonic()<deadline and not (base/'ready').exists():time.sleep(.005)
            if (base/'ready').exists():
                d=base/'data'
                need(d.resolve()==d and d.is_dir() and not d.is_symlink(),"invalid disposable directory")
                archive=d/'state.aesgcm'
                fd=os.open(d,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW)
                try:
                    fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
                    start=time.monotonic()
                    before=archive.read_bytes()
                    (base/'held').touch(exist_ok=False)
                    time.sleep(2.0)
                    report['archiveUnchangedWhileHeld']=before==archive.read_bytes()
                    (base/'releasing').touch(exist_ok=False)
                    report['heldMs']=round((time.monotonic()-start)*1000,3)
                finally:
                    os.close(fd)
            rc=p.wait(timeout=20)
            report['xctestExit']=rc
        finally:
            if p.poll() is None:
                p.terminate()
                p.wait(timeout=10)
    if (base/'marks.json').exists():report['observedMs']=json.loads((base/'marks.json').read_bytes())
    text=log.read_text(errors='replace')
    for line in text.splitlines():
        if line.startswith('UI541') or ': error:' in line or line.startswith('Test Case '):print(line[:380])
    (out/'report.json').write_text(json.dumps(report,indent=1)+'\n')
    need(rc==0 and text.count("Test Case '-[AIROOMNativeTests.WorkbenchLock541 testEditNavigateStopAndQuit]' passed")==1,
         'XCTest did not complete exactly once')
    need(report.get('archiveUnchangedWhileHeld') and report['heldMs']>=2000,"lock or archive invariant")
    events=report['observedMs']
    values=[events[t] for t in ['input','autosave','stop','acknowledge','navigate','secondInput','quit','lastInput','reply']]
    need(values==sorted(values) and values[-2]<2000 and values[-2]>=1620 and values[-1]-values[-2]<800,
         "timing did not distinguish the last input from its autosave")
    print('PASS',json.dumps(report))
if __name__=="__main__":
    need(len(sys.argv)==3,"python3 replay.py <AIROOMNativeTests.xctest> <fresh-output-directory>")
    run(*(Path(x).resolve() for x in sys.argv[1:]))
