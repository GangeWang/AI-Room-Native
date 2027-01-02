"""Build an external test executable against an unedited source archive on macOS."""
import hashlib,json,os,pathlib,subprocess,sys
from pathlib import Path
here=Path(__file__).resolve().parent
os.umask(0o077)
def check(flag,reason):
    if not flag:raise RuntimeError(reason)
def sha(path):return hashlib.sha256(Path(path).read_bytes()).hexdigest()
def snapshot(src):
    return {p.relative_to(src).as_posix():sha(p) for name in ['Package.swift','Package.resolved','core/Sources','core/Packages','macos/Sources/AIROOMAppleStorage']
            for p in ([src/name] if (src/name).is_file() else sorted((src/name).rglob('*'))) if p.is_file() and not p.is_symlink()}
def build(tag,src):
    scratch=here/('obj-'+tag)
    binary=here/('probe-'+tag)
    check(src.resolve()==src and src.parent==here and (src/'Package.swift').is_file(),'use an independent local archive')
    before=snapshot(src)
    (here/('source-'+tag+'.json')).write_text(json.dumps(before,indent=2,sort_keys=True)+'\n')
    env=dict(os.environ,GIT_ALLOW_PROTOCOL='file',GIT_TERMINAL_PROMPT='0',AIROOM_LIVE_CLI='0',AIROOM_LIVE_VTS='0')
    args=['swift','build','--package-path',str(src),'--build-system','native','--target','AIROOMAppleStorage',
          '--disable-automatic-resolution','--scratch-path',str(scratch),'-j','2']
    print('building',tag,flush=True)
    with (here/('storage-'+tag+'.log')).open('wb') as log:subprocess.run(args,env=env,stdout=log,stderr=subprocess.STDOUT,check=True)
    builddir=(scratch/'debug').resolve()
    description=json.loads((builddir/'description.json').read_bytes())
    modules={v['moduleName']:v for v in description['swiftCommands'].values()}
    flags=modules['AIROOMCore']['otherArguments']
    check('-enable-testing' in flags,'need testing access to the existing file publisher initializer')
    pkg=flags[flags.index('-package-name')+1]
    arch=flags[flags.index('-target')+1]
    selected=sorted(p.name for p in builddir.glob('AIROOM*.build') if list(p.glob('*.swift.o')))
    check('AIROOMAppleStorage.build' in selected and 'AIROOMCore.build' in selected,'objects absent')
    objs=[str(f) for name in selected for f in sorted((builddir/name).glob('*.swift.o'))]
    source=here/'StoreInterruption543.swift'
    cmd=['xcrun','swiftc','-j','2','-I',str(builddir/'Modules'),'-target',arch,'-package-name',pkg,
         str(source),*objs,'-o',str(binary)]
    with (here/('link-'+tag+'.log')).open('wb') as log:subprocess.run(cmd,env=env,stdout=log,stderr=subprocess.STDOUT,check=True)
    check(snapshot(src)==before,'unexpected source drift')
    meta=dict(tag=tag,sourceManifest=sha(here/('source-'+tag+'.json')),probeSource=sha(source),binary=sha(binary),
              package=pkg,target=arch,objects=len(objs),modules=selected,build=args)
    (here/('build-'+tag+'.json')).write_text(json.dumps(meta,indent=2,sort_keys=True)+'\n')
    print('linked',tag,arch,len(objs),'with source bytes unchanged',flush=True)
if __name__=='__main__':
    check(sys.platform=='darwin','macOS only')
    for tag in sys.argv[1:]:
        check(tag.isalnum() or tag.replace('-','').isalnum(),'use a local name')
        build(tag,here/tag)
