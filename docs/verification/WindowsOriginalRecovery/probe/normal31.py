"""Run the project's tests without the two backup/restore privileges granted by OpenSSH.
No account settings, other processes, service configuration or local policies are changed."""
import ctypes as c,ctypes.wintypes as w,subprocess as sp,sys,os,pathlib
assert sys.platform=='win32' and sys.flags.optimize==0
assert pathlib.Path.cwd().name=='src' and not (pathlib.Path.cwd()/'.git').exists()
assert (pathlib.Path.cwd().parent/'535-review.txt').read_text().strip()==str(pathlib.Path.cwd().parent)
assert pathlib.Path.cwd().parent == pathlib.Path(__file__).resolve().parent
assert sys.argv[1] in ('swift','python','dotnet','pwsh', 'pwsh.exe', 'powershell.exe')
import json,hashlib
mapfile=pathlib.Path(__file__).parent/'cpu-31-map.py'
assert hashlib.sha256(mapfile.read_bytes()).hexdigest()=="bf7aa7986af2aa7bbc4d45647940b0d80dbdadeab960534583efc65ce1e0f261"
layout=json.loads(sp.check_output([sys.executable,'-B',str(mapfile)]))
assert layout["selected"]==[[0,1],[2,3],[4,5],[6,7]] and layout["mask"]==255
print("PHYSICAL 4 SMT 8 CPUs 0-7 topology confirmed",flush=True)
adv=c.WinDLL('advapi32',use_last_error=True)
k=c.WinDLL('kernel32',use_last_error=True)
class LUID(c.Structure): _fields_=[('lo',w.DWORD),('hi',w.LONG)]
class Privilege(c.Structure): _fields_=[('count',w.DWORD),('id',LUID),('attributes',w.DWORD)]
token=w.HANDLE()
k.GetCurrentProcess.restype=w.HANDLE
adv.OpenProcessToken.argtypes=[w.HANDLE,w.DWORD,c.POINTER(w.HANDLE)]
if not adv.OpenProcessToken(k.GetCurrentProcess(),0x20|0x08,c.byref(token)):raise c.WinError(c.get_last_error())
try:
 for name in ('SeBackupPrivilege','SeRestorePrivilege'):
  entry=Privilege(1,LUID(),4) # SE_PRIVILEGE_REMOVED
  if not adv.LookupPrivilegeValueW(None,w.LPCWSTR(name),c.byref(entry.id)):raise c.WinError(c.get_last_error())
  if not adv.AdjustTokenPrivileges(token,False,c.byref(entry),0,None,None):raise c.WinError(c.get_last_error())
finally:k.CloseHandle(token)
listed=sp.check_output(['whoami','/priv'])
assert b'SeBackupPrivilege' not in listed and b'SeRestorePrivilege' not in listed
print('Test process has no backup or restore privilege',flush=True)
# Every build and all its descendants share the existing four physical cores.
import time
size=c.c_size_t
class Limits(c.Structure):
 _fields_=[('processTime',c.c_int64),('jobTime',c.c_int64),('flags',w.DWORD),('min',size),('max',size),('active',w.DWORD),('mask',size),('prio',w.DWORD),('schedule',w.DWORD)]
def check(ok):
 if not ok:raise c.WinError(c.get_last_error())
 return ok
def mask(handle):
 a,b=size(),size()
 check(k.GetProcessAffinityMask(w.HANDLE(handle),c.byref(a),c.byref(b)))
 if a.value & ~255 or not a.value:raise RuntimeError('unexpected CPU mask '+str(a.value))
 return a.value
me=k.GetCurrentProcess()
assert mask(me)==255
k.CreateJobObjectW.restype=w.HANDLE
job=w.HANDLE(check(k.CreateJobObjectW(None,None)))
limits=Limits(flags=0x10,mask=255)
check(k.SetInformationJobObject(job,2,c.byref(limits),c.sizeof(limits)))
check(k.AssignProcessToJobObject(job,w.HANDLE(me)))
check(k.QueryInformationJobObject(job,2,c.byref(limits),c.sizeof(limits),None))
assert limits.flags & 0x10 and limits.mask==255
print('JOB affinity=255 (logical CPUs 0-7 on four physical cores) owner='+str(os.getpid()),flush=True)
k.OpenProcess.restype=w.HANDLE
seen=set()
def sample():
 pids=(size*1024)()
 check(k.QueryInformationJobObject(job,3,c.byref(pids),c.sizeof(pids),None))
 n=c.cast(pids,c.POINTER(w.DWORD))[1]
 for pid in pids[1:n+1]:
  if pid in seen or pid==os.getpid():continue
  child=k.OpenProcess(0x1000,False,pid)
  if not child:continue
  try:
   path=c.create_unicode_buffer(2048)
   nameLength=w.DWORD(len(path))
   if not k.QueryFullProcessImageNameW(w.HANDLE(child),0,path,c.byref(nameLength)):continue
   try:actual=mask(child)
   except OSError:continue
   print('CPU',pid,pathlib.Path(path.value).name,actual,flush=True)
   seen.add(pid)
  finally:k.CloseHandle(w.HANDLE(child))
proc=sp.Popen(sys.argv[1:])
while True:
 sample()
 try:code=proc.wait(timeout=.18);break
 except sp.TimeoutExpired:pass
print('Sampled children:',len(seen),'exit',code,flush=True)
sys.exit(code)
