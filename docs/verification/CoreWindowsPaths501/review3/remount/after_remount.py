from prepare import *
from diskprobe import ProbeImage,new_run
import uuid,time
label=sys.argv[1]
assert label.isalnum()
out=base/'extra'/(label+'-remount')
out.mkdir()
bundle=root/'build/debug/AIROOMCoreTests.xctest'
for name in ['VolumeRepairProbe.swift', 'extra/PostPublicationProbe.swift']:
 assert (base/name).read_bytes()==(src/'core/Tests/AIROOMCoreTests'/P(name).name).read_bytes()
run=new_run(base)
a,b=ProbeImage(run,'a'),ProbeImage(run,'b')
ident=str(uuid.uuid4()).upper()
stable=str(uuid.uuid4()).upper()
records={'label':label,'started':time.strftime('%Y-%m-%d %T %z'),'steps':[]}
def execute(path,step,kind,rc):
 assert path.resolve()==path and path.is_relative_to(run) and path.name=='case-'+ident
 spec='PostPublicationProbe/testCopiedRetry' if step=='stop' else 'VolumeRepairProbe/testOneProcess'
 args=['xcrun','xctest','-XCTest','AIROOMCoreTests.'+spec,bundle]
 params=dict(env(),AR513_DIR=str(path),AR513_ID=ident,AR513_STABLE=stable,AR513_MODE='before',AR513_TASK=step)
 log=out/(kind+'-'+step+'.log')
 with log.open('xb') as stream:
  code=sp.run(args,env=params,cwd=src,stdout=stream,stderr=sp.STDOUT,timeout=60).returncode
 assert code==rc and (rc or 'Executed 1 test, with 0 failures' in log.read_text()),(code,rc,log.read_text()[-320:])
 if step=='write': result={'pid':json.loads((path/'writer.json').read_text())[1]}
 elif step=='stop': result={'pid':json.loads((path/'published.json').read_text())[1]}
 else: result=json.loads((path/('result-'+step+'.json')).read_text())
 assert all(row['pid']!=result['pid'] for row in records['steps'])
 row={**result,'group':kind,'step':step,'code':code,'log_sha256':sha(log.read_bytes())}
 records['steps'].append(row)
 print(step,code,result.get('state'),result.get('affected'),result.get('unaffected'),result.get('export'),result.get('priorRetained'),flush=True)
def inspect(path):
 folders=sorted((path/'data').glob('.material-*'))
 assert len(folders)==2
 one,=[p for p in folders if (p/'airoom-repair-ready').is_file()]
 other,=[p for p in folders if (p/'reimport.json').is_file()]
 assert one!=other and (one/'state.aesgcm').exists() and not (other/'state.aesgcm').exists()
 return {k:[f.stat().st_ino,f.stat().st_birthtime] for k,f in [('old',one),('new',other),('approval',other/'reimport.json'),('ready',one/'airoom-repair-ready')]}
with a.attached() as (vol,start):
 records['start']=start
 origin=vol/('case-'+ident)
 origin.mkdir(mode=0o700)
 (origin/'token').write_text(stable)
 execute(origin,'write','original',86)
 copy=vol/'copy'/origin.name
 shutil.copytree(origin,copy)
 assert not os.path.samefile(origin/'data/state.aesgcm',copy/'data/state.aesgcm')
 execute(copy,'stop','copy',88)
 records['filesBefore']=inspect(copy)
with b.attached() as (_,cross):
 assert cross['uuid']!=start['uuid']
 with a.attached() as (vol,finish):
  assert finish['uuid']==start['uuid'] and finish['dev']!=start['dev']
  records['finish']=finish
  records['filesAfter']=inspect(copy)
  assert records['filesAfter']==records['filesBefore']
  for step in ['open','retry','check']:execute(copy,step,'remounted',0)
records['unmounted']=True
records['ended']=time.strftime('%Y-%m-%d %T %z')
(out/'outcome.json').write_text(json.dumps(records,indent=2,sort_keys=True))
