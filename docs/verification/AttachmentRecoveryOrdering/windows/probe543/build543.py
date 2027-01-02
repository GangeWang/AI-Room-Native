"""Read-only Windows QA guard and source verification for the private #543 process tree."""
import ctypes as c, ctypes.wintypes as w
import hashlib,os,sys
from pathlib import Path
def check(flag,reason):
    if not flag:raise RuntimeError(reason)
def sha(path):return hashlib.sha256(Path(path).read_bytes()).hexdigest()
def guard():
    check(sys.platform=='win32' and os.environ.get('COMPUTERNAME','').lower()==os.environ['QA543_WINDOWS_HOST'].lower(),'unexpected Windows host')
    check(not sys.flags.optimize,'use unoptimized Python')
    class Limits(c.Structure):
        _fields_=[('time',c.c_int64),('jtime',c.c_int64),('flags',w.DWORD),('low',c.c_size_t),('high',c.c_size_t),
                  ('count',w.DWORD),('mask',c.c_size_t),('priority',w.DWORD),('scheduling',w.DWORD)]
    api=c.WinDLL('kernel32',use_last_error=True)
    raw,system,job=c.c_size_t(),c.c_size_t(),w.BOOL()
    limits=Limits()
    check(api.GetProcessAffinityMask(w.HANDLE(-1),c.byref(raw),c.byref(system)) and raw.value==255,'expected inherited affinity 255')
    check(api.IsProcessInJob(w.HANDLE(-1),None,c.byref(job)) and job.value,'run under normal31.py')
    check(api.QueryInformationJobObject(None,2,c.byref(limits),c.sizeof(limits),None) and limits.flags&0x10 and limits.mask==255,'expected inherited Job limit 255')
    print('Job and process verified mask 255',flush=True)
def snapshot(src):
    return {p.relative_to(src).as_posix():sha(p) for name in ['Package.swift','Package.resolved','core','driver']
            for p in ([src/name] if (src/name).is_file() else sorted((src/name).rglob('*'))) if p.is_file() and not p.is_symlink()}
guard()
here=Path(os.environ['QA543_ROOT']).resolve()
check(here.parent==Path.cwd().resolve().parent and len(str(here))<=55,'use fresh short QA folder beside src')
check(str(here).isascii() and not any(c in str(here) for c in ' &<>()^!%|'),'use plain ASCII QA path')
