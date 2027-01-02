"""Launch only inside the parent's private Windows Job. Driver, fixtures and results stay outside the input source."""
import argparse,csv,hashlib,json,os,re,shutil,subprocess,sys,tarfile,uuid
from pathlib import Path,PurePosixPath

parser=argparse.ArgumentParser()
parser.add_argument('source',help='isolated src directory, or the supplied <tag>.tar.gz')
parser.add_argument('output',help='new short sibling folder of src')
parser.add_argument('tag',choices=['62ccc07c','dd16a5ac','fixed'])
parser.add_argument('--deps',help='private offline SwiftPM checkouts parent')
opts=parser.parse_args()
os.environ['QA543_ROOT']=str(Path(opts.output).resolve())
from build543 import check,sha,snapshot,here
root=Path(__file__).resolve().parent
src=Path(opts.source).resolve(strict=True)
tag=opts.tag
check(Path.cwd().name.lower()=='src' and (Path.cwd()/'Package.swift').is_file(),'launch in private src')
check(not here.exists() and not Path(opts.output).is_symlink(),'output must be new')
check((root/(tag+'.sha256')).is_file(),'missing frozen inputs')
check(all(os.environ.get(k,'').isascii() and len(os.environ[k])<100 for k in ['TEMP','TMP']),'use short private TEMP and TMP')
check(Path(os.environ['TEMP']).is_dir() and Path(os.environ['TMP']).is_dir(),'private temp missing')
here.mkdir();(here/'.owner').write_text(uuid.uuid4().hex)
env=dict(os.environ,GIT_ALLOW_PROTOCOL='file',GIT_TERMINAL_PROMPT='0',NUMBER_OF_PROCESSORS='4',
         SWIFTPM_MAX_CONCURRENT_OPERATIONS='2',AIROOM_LIVE_CLI='0',AIROOM_LIVE_VTS='0',PYTHONDONTWRITEBYTECODE='1')
check('Swift version 6.4.4' in subprocess.check_output(['swift','--version'],text=True,env=env),'expected Swift 6.4.4')
def digest(data):return hashlib.sha256(data).hexdigest()
def emit(path,obj):path.write_text(json.dumps(obj,sort_keys=True,indent=2)+'\n',encoding='utf-8')
def copy_sources():
    expected={name:code for code,name in (r.split('  ',1) for r in (root/(tag+'.sha256')).read_text().splitlines())}
    package=here/tag
    package.mkdir()
    seen=set()
    def put(name,data):
        rel=PurePosixPath(name)
        check(not rel.is_absolute() and '..' not in rel.parts and not any(c in name for c in ':\\') and
              name in expected and name not in seen and digest(data)==expected[name],'unexpected product input '+name)
        seen.add(name)
        path=package.joinpath(*rel.parts)
        if name=='Package.resolved':path=here/'original-lock.json'
        path.parent.mkdir(parents=True,exist_ok=True)
        with path.open('xb') as out:out.write(data)
    if src.is_dir():
        for name in expected:
            file=src/name
            check(file.resolve()==file and file.is_file(),'input is not a regular file')
            put(name,file.read_bytes())
    else:
        check(src.name==tag+'.tar.gz','unexpected bundle')
        with tarfile.open(src,'r:gz') as archive:
            for f in archive:
                check(f.isfile() and f.name in expected and f.size<2*1024*1024,'unexpected tar entry')
                put(f.name,archive.extractfile(f).read())
    check(seen==set(expected) and len(seen)=={'62ccc07c':306,'fixed':309,'dd16a5ac':289}[tag],'inputs missing')
    emit(here/'original-sha256.json',expected)
    print('Verified immutable input',tag,len(seen),'files',flush=True)
    shutil.copyfile(root/'Package.swift.in',package/'Package.swift')
    (package/'driver').mkdir()
    shutil.copyfile(root/'StoreInterruption543.swift',package/'driver/main.swift')
    pins=json.loads((here/'original-lock.json').read_bytes())
    check({p['identity']:p['state']['revision'] for p in pins['pins']}=={
        'swift-crypto':'df01f95c89b1e93435419ed15ffd51c9d98293db','swift-asn1':'298eca20ac3bff311aea140d21ee221f1cc04460'},'dependency revision mismatch')
    pins['originHash']=sha(package/'Package.swift')
    emit(package/'Package.resolved',pins)
    if opts.deps:
        deps=Path(opts.deps).resolve(strict=True)
        for index,pin in enumerate(pins['pins']):
            dep=deps/pin['identity']
            check(dep.is_dir() and dep.resolve()==dep,'invalid offline dependency path')
            got=subprocess.check_output(['git','-C',str(dep),'rev-parse','HEAD'],env=env,text=True).strip()
            check(got==pin['state']['revision'],'unexpected checkout')
            env['GIT_CONFIG_KEY_'+str(index)]='url.'+dep.as_uri()+'.insteadOf'
            env['GIT_CONFIG_VALUE_'+str(index)]=pin['location']
        env['GIT_CONFIG_COUNT']='2'
    print('Pinned local-only dependencies enabled',flush=True)
    return package
package=copy_sources()
before=snapshot(package)
emit(here/('source-'+tag+'.json'),before)
scratch=here/'b'
def execute(label,cmd):
    print('Starting',label,flush=True)
    log=here/(label+'.log')
    with log.open('xb') as stream:
        code=subprocess.run(cmd,env=env,stdout=stream,stderr=subprocess.STDOUT).returncode
    (here/(label+'.rc')).write_text(str(code)+'\n')
    print('exit',label,code,log.read_bytes()[-1750:].decode('utf-8','replace'),flush=True)
    check(code==0,label+' failed')
args=['swift','build','-j','2','--package-path',str(package),'--scratch-path',str(scratch),'--disable-automatic-resolution','--product','Probe543']
if tag=='fixed':args+=['-Xswiftc','-DFIXED543']
execute('compile',args)
candidates=list({p.resolve() for p in scratch.rglob('Probe543.exe') if p.is_file() and p.parent.name in ('debug','Debug-windows-x86_64')})
check(len(candidates)==1,'unexpected Probe543 outputs '+str(candidates))
exe=here/('probe-'+tag+'.exe')
shutil.copyfile(candidates[0],exe)
env['PATH']=str(candidates[0].parent)+os.pathsep+env['PATH']
emit(here/('build-'+tag+'.json'),dict(sourceManifest=sha(here/('source-'+tag+'.json')),binary=sha(exe),probeSource=sha(root/'StoreInterruption543.swift'),build=args))
check(snapshot(package)==before,'product input changed during build')
mode='clean' if tag=='fixed' else 'baseline'
execute('replay',[sys.executable,'-Bu',str(root/'run543.py'),tag,'--run','trials','--mode',mode])
if tag=='fixed':execute('extra',[sys.executable,'-Bu',str(root/'extra543.py'),tag,'extra'])
check(snapshot(package)==before and sha(exe)==sha(candidates[0]),'input drift after running')
def rows(name):
    with (here/name/'cases.tsv').open(encoding='utf-8',newline='') as stream:return list(csv.DictReader(stream,delimiter='\t'))
records=rows('trials')
check(len(records)==29 and sum(r['writer']=='83' for r in records)==24 and
      sum(r['writer']=='0' for r in records)==5 and all(r['first']==r['second']==r['verify']=='0' for r in records),'incomplete replay')
if tag=='fixed':
    extras=rows('extra')
    check(len(extras)==10 and all(r['writer']=='83' and r['reopen']==r['second']=='0' and
        int(r['otherBlockedMs'])>=350 and int(r['retained'])==(3 if r['point']=='receipt' else 0) for r in extras),'incomplete concurrency replay')
print('Verified',tag,len(records),'standard cases',10 if tag=='fixed' else 0,'concurrency cases. All Swift children checked mask 255.',flush=True)
