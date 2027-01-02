"""Offline cross-platform two-process check for #541. Run on a fresh synthetic path."""
from pathlib import Path
from hashlib import sha256
import json
import os
import re
import shutil
import subprocess
import sys
import time
import uuid

def require(value, reason):
    if not value:
        raise RuntimeError(reason)

def digest(path):
    return sha256(path.read_bytes()).hexdigest()

def make_package(root, package):
    source = package / 'Sources'
    source.mkdir(parents=True)
    for dep in ('AIROOMCrypto', 'AIROOMFiles'):
        old = root / 'core' / 'Packages' / dep
        (package/dep).mkdir()
        shutil.copyfile(old/'Package.swift',package/dep/'Package.swift')
        for part in ['Sources','Tests']:
            shutil.copytree(old/part,package/dep/part)
    for module in ['AIROOMIdentity','AIROOMTransport','AIROOMStage','AIROOMCommandWire',
                   'AIROOMProcesses','AIROOMGit','AIROOMCore']:
        shutil.copytree(root/'core'/'Sources'/module,source/module)
    checks = root/'core'/'Tests'/'AIROOMCoreTests'
    app=source/'ArchiveProbe'
    app.mkdir()
    for fixture in ['FakeCLIRunner.swift','ExportFixture.swift']:
        shutil.copyfile(checks/fixture,app/fixture)
    raw=(checks/'BackupPreviewTests.swift').read_text(encoding='utf-8')
    chunk=raw[raw.index('struct BackupTestProtector:'):].split('\n}',1)[0]+'\n}\n'
    (app/'Device.swift').write_bytes(('import Foundation\nimport AIROOMCore\n'+chunk).encode('utf-8'))
    shutil.copyfile(here/'ArchiveProbe.swift',app/'ArchiveProbe.swift')
    lock=source/'MaterialLockCheck'
    lock.mkdir()
    shutil.copyfile(root/'core'/'Tests'/'MaterialReplay'/'main.swift',lock/'main.swift')
    shutil.copyfile(source/'AIROOMCore'/'MaterialTransaction.swift',lock/'MaterialTransaction.swift')
    shutil.copyfile(here/'Package.swift.in',package/'Package.swift')
    pins=json.loads((root/'Package.resolved').read_bytes())
    pins['originHash']=digest(package/'Package.swift')
    (package/'Package.resolved').write_bytes(json.dumps(pins,indent=2).encode('utf-8'))
    inputs={p.relative_to(package).as_posix():digest(p) for p in package.rglob('*') if p.is_file()}
    (qa/'inputs.json').write_bytes(json.dumps(inputs,sort_keys=True,indent=2).encode('utf-8'))
    return inputs

def windows_limits():
    import ctypes as c
    from ctypes import wintypes as w
    class Limits(c.Structure):
        _fields_ = [('processTime', c.c_int64), ('jobTime', c.c_int64), ('flags', w.DWORD),
                    ('minimum', c.c_size_t), ('maximum', c.c_size_t), ('active', w.DWORD),
                    ('mask', c.c_size_t), ('priority', w.DWORD), ('scheduler', w.DWORD)]
    k=c.WinDLL('kernel32',use_last_error=True)
    k.GetCurrentProcess.restype=w.HANDLE
    k.GetProcessAffinityMask.argtypes=[w.HANDLE,c.POINTER(c.c_size_t),c.POINTER(c.c_size_t)]
    k.IsProcessInJob.argtypes=[w.HANDLE,w.HANDLE,c.POINTER(w.BOOL)]
    k.QueryInformationJobObject.argtypes=[w.HANDLE,c.c_int,c.c_void_p,w.DWORD,c.POINTER(w.DWORD)]
    def inspect(handle,label):
        mask,complete,assigned=c.c_size_t(),c.c_size_t(),w.BOOL()
        if not k.GetProcessAffinityMask(handle,c.byref(mask),c.byref(complete)):raise c.WinError(c.get_last_error())
        if not k.IsProcessInJob(handle,None,c.byref(assigned)):raise c.WinError(c.get_last_error())
        require(assigned.value and mask.value==255,'Run the whole command under normal31, shared 4-core Job mask 255')
        return {'program':label,'job':True,'mask':mask.value}
    evidence.append(inspect(k.GetCurrentProcess(),'replay.py'))
    limits=Limits()
    if not k.QueryInformationJobObject(None,2,c.byref(limits),c.sizeof(limits),None):raise c.WinError(c.get_last_error())
    require(limits.flags & 0x10 and limits.mask==255,'Job mask 255 must be inherited')
    return inspect

def safe(text):
    for path,label in ((qa,'$QA'),(base,'$SOURCE'),(Path.home(),'$HOME')):
        for spelling in (str(path),path.as_posix()):
            text=re.sub(re.escape(spelling),lambda _:label,text,flags=re.I)
    return text

def start(args,work,env):
    proc=subprocess.Popen([str(v) for v in args],cwd=work,env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
    if inspect is not None:
        evidence.append(inspect(proc._handle,Path(str(args[0])).name))
        (qa/'cpu.json').write_bytes(json.dumps(evidence,indent=2).encode('ascii'))
    return proc

def finish(proc,log,seconds):
    data=proc.communicate(timeout=seconds)[0]
    text=safe(data.decode('utf-8','replace'))
    (qa/log).write_bytes(text.encode('utf-8'))
    require(proc.returncode==0,f'{log} returned {proc.returncode}: {text[-500:]}')
    return text

def run(ms):
    folder=qa/f'case-{ms}'
    folder.mkdir()
    token=str(uuid.uuid4())
    (folder/'owner.marker').write_bytes(token.encode('ascii'))
    config=dict(env,ARCHIVE_FIXTURE=token)
    app=start([client,ms],folder,config)
    deadline=time.monotonic()+16
    while not (folder/'ready').is_file():
        if app.poll() is not None:finish(app,f'app-{ms}.log',1)
        require(time.monotonic()<deadline,'Writer did not initialize its fixture')
        time.sleep(.01)
    owner=start([holder,'owner',folder/'data'],folder,config)
    finish(owner,f'owner-{ms}.log',22)
    (folder/'released').write_bytes(b'left')
    text=finish(app,f'app-{ms}.log',25)
    require(f'PASS child_hold_ms={ms}' in text and 'final=last draft=kept' in text,'Incomplete measurement')
    print(text.strip(),flush=True)

if __name__=='__main__':
    require(len(sys.argv)==3,'Usage: python3 -Bu replay.py REPO NEW_EMPTY_PATH')
    os.umask(0o077)
    here=Path(__file__).resolve().parent
    base=Path(sys.argv[1]).resolve(strict=True)
    qa=Path(sys.argv[2]).resolve()
    require((base/'core/Sources/AIROOMCore/ArchiveWriteQueue.swift').is_file(),'Use the #541 or later candidate')
    require(qa.parent.is_dir() and not qa.exists(),'Use a new folder under a private test directory')
    evidence=[]
    inspect=windows_limits() if os.name=='nt' else None
    if inspect:
        require(os.environ.get('GIT_ALLOW_PROTOCOL')=='file','Use the existing offline Swift dependencies')
        require(all(path.isascii() for path in [str(qa),os.environ['TEMP'],os.environ['TMP']]),
                'For this SwiftPM diagnostic use short ASCII TEMP/TMP and scratch')
        require(len(str(qa))<=75,'Use a short ASCII scratch path')
    qa.mkdir()
    package=qa/'src'
    hashes=make_package(base,package)
    binary=qa/'build'
    env=dict(os.environ,GIT_ALLOW_PROTOCOL='file',GIT_TERMINAL_PROMPT='0',AIROOM_LIVE_CLI='0',AIROOM_LIVE_VTS='0',
             SWIFTPM_MAX_CONCURRENT_OPERATIONS='2',OMP_NUM_THREADS='2',CMAKE_BUILD_PARALLEL_LEVEL='2',CL_MPCount='2')
    cmd=['swift','build','--disable-automatic-resolution','--package-path',package,'--scratch-path',binary,'-j','2']
    finish(start(cmd,qa,env),'build.log',1800)
    suffix='.exe' if inspect else ''
    options={path.resolve() for path in binary.rglob('ArchiveProbe'+suffix)
             if path.is_file() and path.with_name('MaterialLockCheck'+suffix).is_file()}
    require(len(options)==1,'Expected a single pair of freshly built executables')
    client=next(iter(options))
    holder=client.with_name('MaterialLockCheck'+suffix)
    for name,digest0 in hashes.items():
        if name!='Package.resolved':require(digest(package/name)==digest0,'Source drift: '+name)
    run(2000)
    run(6700)
    print('ARCHIVE_ORDER_OK',flush=True)
