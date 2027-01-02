"""Link the external replay probe to the actual products from a selected SwiftPM native debug build."""
from build543 import check,here,sha,snapshot
from pathlib import Path
import json,os,subprocess,sys
def link(tag):
    base=here/tag
    script=Path(__file__).resolve().parent
    check(base.resolve()==base and base.parent==here and (here/'.owner').is_file() and here==Path.cwd(),'outside private roots')
    manifest=here/('source-'+tag+'.json')
    check(snapshot(base)==json.loads(manifest.read_bytes()),'source manifest changed')
    compilation=json.loads((here/('compile-'+tag+'.json')).read_bytes())
    check(sha(manifest)==compilation['manifest'],'source freeze changed')
    output=(here/('obj-'+tag)/'debug').resolve()
    check(output.is_relative_to(here),'out of scope')
    description=json.loads((output/'description.json').read_bytes())
    modules={v['moduleName']:v for v in description['swiftCommands'].values()}
    args=modules['AIROOMCore']['otherArguments']
    check('-enable-testing' in args,'need testing access to the file publisher initializer')
    pkg=args[args.index('-package-name')+1]
    arch=args[args.index('-target')+1]
    selected=sorted(d for d in output.glob('*.build') if list(d.rglob('*.o')))
    names=[d.name for d in selected]
    for lib in ['AIROOMCore','AIROOMFiles','AIROOMCrypto','CFileBirth','Crypto','CCryptoBoringSSL']:
        check(lib+'.build' in names,'object set missing '+lib+': '+str(names))
    objs=[str(f) for d in selected for f in sorted(d.rglob('*.o'))]
    src=script/'StoreInterruption543.swift'
    binary=here/('probe-'+tag)
    cflags=[]
    for name in ['AIROOMCore','AIROOMFiles','AIROOMCrypto','Crypto']:
        flags=modules[name]['otherArguments']
        for i,f in enumerate(flags):
            if f=='-Xcc' and flags[i+1].startswith(('-fmodule-map-file=','-I')) and flags[i+1] not in cflags:
                cflags+=['-Xcc',flags[i+1]]
    cmd=['swiftc','-j','2','-I',str(output/'Modules'),'-target',arch,'-package-name',pkg,*cflags]
    if tag=='fixed':cmd+=['-D','FIXED543']
    cmd+=[str(src),*objs,'-lstdc++','-o',str(binary)]
    print('linking',tag,arch,len(objs),names,cflags,flush=True)
    rc=subprocess.run(cmd).returncode
    if rc:raise SystemExit(rc)
    check(snapshot(base)==json.loads(manifest.read_bytes()),'unexpected source drift')
    meta=dict(tag=tag,sourceManifest=sha(manifest),probeSource=sha(src),binary=sha(binary),
              package=pkg,target=arch,objects=len(objs),modules=names,build=compilation['command'])
    (here/('build-'+tag+'.json')).write_text(json.dumps(meta,indent=2,sort_keys=True)+'\n')
    print('linked',tag,arch,len(objs),'with original source bytes unchanged',flush=True)
if __name__=='__main__':
    check(sys.platform=='linux','Linux only')
    for tag in sys.argv[1:]:
        check(tag in ['fixed','62ccc07c','dd16a5ac'],'version scope')
        link(tag)
