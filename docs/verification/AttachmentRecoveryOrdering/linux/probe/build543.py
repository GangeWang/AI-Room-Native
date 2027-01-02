"""Compile and link a stand-alone #543 probe to unedited SwiftPM objects on Linux."""
import hashlib,json,os,pathlib,subprocess,sys
from pathlib import Path
here=Path(__file__).resolve().parent.parent
os.umask(0o077)
def check(flag,reason):
    if not flag:raise RuntimeError(reason)
def sha(path):return hashlib.sha256(Path(path).read_bytes()).hexdigest()
def snapshot(src):
    return {p.relative_to(src).as_posix():sha(p) for name in ['Package.swift','Package.resolved','core/Sources','core/Tests','core/Packages','cli/Sources','cli/Tests']
            for p in ([src/name] if (src/name).is_file() else sorted((src/name).rglob('*'))) if p.is_file() and not p.is_symlink()}
def localDeps(src):
    env=dict(os.environ,GIT_ALLOW_PROTOCOL='file',GIT_TERMINAL_PROMPT='0',GIT_CONFIG_NOSYSTEM='1')
    pins=json.loads((src/'Package.resolved').read_bytes())['pins']
    check(len(pins)==2,'dependency graph changed')
    for i,spec in enumerate(pins):
        name=spec['identity'];remote=spec['location'];tag=spec['state']['version'];rev=spec['state']['revision']
        check(name in ['swift-crypto','swift-asn1'] and remote=='https://github.com/apple/'+name+'.git','unexpected source')
        repo=here/(name+'.git')
        if not repo.exists():subprocess.run(['git','clone','--bare',str(here/(name+'.bundle')),str(repo)],check=True,env=env)
        check(subprocess.check_output(['git','-C',repo,'rev-parse','refs/tags/'+tag+'^{commit}'],env=env).decode().strip()==rev,'pin mismatch')
        env['GIT_CONFIG_KEY_'+str(i)]='url.'+repo.as_uri()+'.insteadOf'
        env['GIT_CONFIG_VALUE_'+str(i)]=remote
    env["GIT_CONFIG_COUNT"]=str(len(pins))
    return env
def build(tag,src):
    scratch=here/('obj-'+tag)
    check(src.resolve()==src and src.parent==here and (src/'Package.swift').is_file(),'use an independent local archive')
    before=snapshot(src)
    (here/('source-'+tag+'.json')).write_text(json.dumps(before,indent=2,sort_keys=True)+'\n')
    env=localDeps(src)
    args=['swift','build','--package-path',str(src),'--build-system','native','--target','AIROOMCore',
          '--disable-automatic-resolution','--scratch-path',str(scratch),'--cache-path',str(here/'swiftcache'),'-j','2']
    print('building',tag,flush=True)
    subprocess.run(args,env=env,check=True)
    check(snapshot(src)==before,'unexpected product drift')
    (here/('compile-'+tag+'.json')).write_text(json.dumps(dict(command=args,manifest=sha(here/('source-'+tag+'.json'))))+'\n')
if __name__=='__main__':
    check(sys.platform=='linux' and here==Path.cwd() and (here/'.owner').is_file(),'use a marked Linux private test root')
    for tag in sys.argv[1:]:
        check(tag in ['62ccc07c','dd16a5ac','fixed'],'unexpected version')
        build(tag,here/tag)
