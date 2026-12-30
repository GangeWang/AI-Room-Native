from prepare import *
import uuid
label=sys.argv[1]
assert label.isalnum()
out=base/'extra'/label
out.mkdir()
bundle=root/'build/debug/AIROOMCoreTests.xctest'
folder=root/'tmp'/('extra-'+uuid.uuid4().hex)
folder.mkdir()
ident=str(uuid.uuid4()).upper()
stable=str(uuid.uuid4()).upper()
source=folder/('case-'+ident)
source.mkdir()
(source/'token').write_text(stable)
def execute(path,step,kind,rc):
    assert path.resolve()==path and path.is_relative_to(folder) and path.name==source.name
    spec='PostPublicationProbe/testCopiedRetry' if step in ['stop','locked'] else 'VolumeRepairProbe/testOneProcess'
    args=['xcrun','xctest','-XCTest','AIROOMCoreTests.'+spec,bundle]
    params=dict(env(),AR513_DIR=str(path),AR513_ID=ident,AR513_STABLE=stable,AR513_MODE='before',AR513_TASK=step)
    log=out/(kind+'-'+step+'.log')
    with log.open('xb') as stream:
        code=sp.run(args,env=params,cwd=src,stdout=stream,stderr=sp.STDOUT,timeout=60).returncode
    assert code==rc and (rc or 'Executed 1 test, with 0 failures' in log.read_text()),(code,rc,log.read_text()[-320:])
execute(source,'write','before',86)
records={}
for action in ['stop','locked']:
    path=folder/action/source.name
    shutil.copytree(source,path)
    assert not os.path.samefile(path/'data/state.aesgcm',source/'data/state.aesgcm')
    execute(path,action,action,88 if action=='stop' else 0)
    ev=records[action]={'published':json.loads((path/'published.json').read_text()),'reported':'exit 88' if action=='stop' else (path/'reported').read_text()}
    assert (path/'data').stat().st_mode & 0o700==0o700
    for step in ('open','retry','check'):
        execute(path,step,action,0)
        ev[step]=d=json.loads((path/('result-'+step+'.json')).read_text())
        print(action,ev['reported'],step,d['state'],d.get('import'),d['affected'],d['unaffected'],d['export'],d['priorRetained'],flush=True)
(out/'outcome.json').write_text(json.dumps(records,indent=2,sort_keys=True))
