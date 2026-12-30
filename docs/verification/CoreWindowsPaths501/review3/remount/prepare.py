from pathlib import Path as P
import hashlib,os,shutil,subprocess as sp,json,sys,tarfile,io
base=P(__file__).parent.resolve()
root=base/'session'
src=root/'src'
orig=P(os.environ['AIROOM_PROBE_TREE']).resolve()
first='2f70a701702149ab9407f7f98552875218fee6d5'
def sha(d):return hashlib.sha256(d).hexdigest()
def compose():
 assert not root.exists() and orig!=src
 root.mkdir()
 for name in ['cache','build','config','security','modules','tmp','home','clang','repos','src']:
  (root/name).mkdir()
 with tarfile.open(mode='r:',fileobj=io.BytesIO(sp.check_output(['git','archive',first],cwd=orig))) as archive:
  for m in archive.getmembers():
   assert not P(m.name).is_absolute() and '..' not in P(m.name).parts and (m.isfile() or m.isdir()),m.name
  archive.extractall(src)
 for pin in json.loads((src/'Package.resolved').read_bytes())['pins']:
  name=pin['identity']
  repo,=list((P.home()/'Library/Caches/org.swift.swiftpm/repositories').glob(name+'-*'))
  assert repo.is_dir() and repo.resolve()==repo
  shutil.copytree(repo,root/'repos'/repo.name)
def capture(label,refresh=False):
 assert src.is_dir() and src.resolve()==src and not (src/'.git').exists()
 extra='core/Tests/AIROOMCoreTests/VolumeRepairProbe.swift'
 more='core/Tests/AIROOMCoreTests/PostPublicationProbe.swift'
 if refresh:
  names=sorted(set(sp.check_output(['git','ls-files','-co','--exclude-standard','-z'],cwd=orig).decode().rstrip('\0').split('\0')))
  for name in names:
   source=orig/name;target=src/name
   assert source.resolve()==source and target.resolve()==target and not P(name).is_absolute() and '..' not in P(name).parts
   if not target.is_file() or source.read_bytes()!=target.read_bytes():
    target.parent.mkdir(parents=True,exist_ok=True)
    shutil.copy2(source,target)
  assert set(names)==set(str(p.relative_to(src)) for p in src.rglob('*') if p.is_file() and str(p.relative_to(src)) not in (extra,more))
 names=sorted([str(p.relative_to(src)) for p in src.rglob('*') if p.is_file() and str(p.relative_to(src)) not in (extra,more)])
 checks=''.join(sha((src/n).read_bytes())+'  '+n+'\n' for n in names)
 (base/(label+'-inputs.sha256')).write_text(checks)
 print(label,len(names),sha(checks.encode()),flush=True)
 if (base/'VolumeRepairProbe.swift').is_file():
  shutil.copy2(base/'VolumeRepairProbe.swift',src/extra)
 if refresh and (base/'extra/PostPublicationProbe.swift').is_file():
  shutil.copy2(base/'extra/PostPublicationProbe.swift',src/more)
def env():
 result={**os.environ,'GIT_ALLOW_PROTOCOL':'file','GIT_CONFIG_COUNT':'2','GIT_CONFIG_NOSYSTEM':'1','GIT_TERMINAL_PROMPT':'0','HOME':str(root/'home'),'CFFIXED_USER_HOME':str(root/'home'),'TMPDIR':str(root/'tmp')+'/', 'CLANG_MODULE_CACHE_PATH':str(root/'clang'),'SWIFTPM_MODULECACHE_OVERRIDE':str(root/'modules')}
 for key in ('AIROOM_LIVE_CLI','AIROOM_LIVE_VTS'):result.pop(key,None)
 for index,pin in enumerate(json.loads((src/'Package.resolved').read_bytes())['pins']):
  local,=list((root/'repos').glob(pin['identity']+'-*'))
  result['GIT_CONFIG_KEY_'+str(index)]='url.'+local.as_uri()+'.insteadOf'
  result['GIT_CONFIG_VALUE_'+str(index)]=pin['location']
 return result
def build(label):
 command=['swift','build','--build-tests','-j','5','--disable-automatic-resolution','--scratch-path',str(root/'build'),'--cache-path',str(root/'cache'),'--config-path',str(root/'config'),'--security-path',str(root/'security'),'--manifest-cache','local']
 with (base/(label+'-build.log')).open('xb') as log:
  sp.run(command,cwd=src,env=env(),stdout=log,stderr=sp.STDOUT,timeout=900,check=True)
if __name__=='__main__':
 label=sys.argv[1]
 assert label.isalnum()
 if label=='setup':compose()
 capture(label,'--refresh' in sys.argv)
 if label!='setup':build(label)
