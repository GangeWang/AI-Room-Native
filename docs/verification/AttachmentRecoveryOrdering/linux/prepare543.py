"""Check a local source export and create a new private Linux replay folder. No network or repository writes."""
from pathlib import Path,PurePosixPath
import argparse,csv,hashlib,json,os,shutil,sys,tarfile,uuid
docs=Path(__file__).resolve().parent
def check(value,message):
    if not value:raise RuntimeError(message)
def digest(data):return hashlib.sha256(data).hexdigest()
def table(name):
    with (docs/name).open(encoding='utf8',newline='') as src:return list(csv.DictReader(src,delimiter='\t'))
def archive_inputs(src):
    check(src.is_dir(),'supply an unmodified checkout export')
    files={}
    for name in ['Package.swift','Package.resolved','core/Sources','core/Tests','core/Packages','cli/Sources','cli/Tests']:
        tree=src/name
        for path in ([tree] if tree.is_file() else sorted(tree.rglob('*'))):
            if not path.is_file():continue
            rel=path.relative_to(src)
            if set(rel.parts)&{'.git','.build','.swiftpm'}:continue
            check(path.resolve()==path,'unexpected link in source')
            files[rel.as_posix()]=path.read_bytes()
    return files
def overlay(files,source):
    required={r['path']:r['sha256'] for r in table('overlay.tsv')}
    check(len(required)==32,'unexpected frozen file list')
    if source.is_dir():
        patch={}
        for name in required:
            path=source/name
            check(path.is_file() and source in path.parents and path.resolve()==path and '..' not in PurePosixPath(name).parts,'invalid candidate name')
            patch[name]=path.read_bytes()
    else:
        check(digest(source.read_bytes())=='782ee42429af827325a192cac6d5d5f9744b7ca60152760ddbe08a00ea181aef','different private snapshot')
        with tarfile.open(source,mode='r:gz') as archive:patch={name:archive.extractfile(name).read() for name in required}
    for name,content in patch.items():
        check(digest(content)==required[name],'wrong frozen input '+name)
        files[name]=content
def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('version',choices=['62ccc07c','dd16a5ac','fixed'])
    parser.add_argument('base',type=Path,help='clean export of the matching main commit')
    parser.add_argument('--fixed',type=Path,help='frozen source directory or original private sources.tar.gz archive')
    parser.add_argument('--output',type=Path,help='new folder; omit to verify the sources only')
    parser.add_argument('--bundles',type=Path,help='directory with swift-crypto.bundle and swift-asn1.bundle')
    opts=parser.parse_args()
    check((opts.fixed is not None)==(opts.version=='fixed'),'only the candidate requires --fixed')
    tag=opts.version
    meta=next(x for x in table('versions.tsv') if x['version']==tag)
    files=archive_inputs(opts.base.resolve(strict=True))
    if opts.fixed:overlay(files,opts.fixed.resolve(strict=True))
    source={name:digest(data) for name,data in files.items()}
    proof=digest((json.dumps(source,indent=2,sort_keys=True)+'\n').encode())
    check(len(files)==int(meta['files']) and proof==meta['sourceManifest'],'source does not match the exact recorded version')
    check(digest((docs/'probe/StoreInterruption543.swift').read_bytes())==meta['probeSource'],'unexpected checkpoint code')
    print('Verified',tag,len(files),'inputs',proof)
    if opts.output is None:return
    check(sys.platform=='linux' and opts.bundles,'Linux and a private bundle location required for a run')
    work=opts.output.absolute()
    check(work.resolve()==work and not work.exists() and not work.is_symlink() and work.parent.is_dir(),'use a new directory')
    os.umask(0o077)
    work.mkdir(mode=0o700)
    (work/'.owner').write_text(uuid.uuid4().hex)
    for name in ['tmp','home','cache','config']:(work/name).mkdir()
    for name in ['probe','negative']:
        shutil.copytree(docs/name,work/name,ignore=shutil.ignore_patterns('__pycache__'))
    for dep in ['swift-crypto.bundle','swift-asn1.bundle']:shutil.copyfile(opts.bundles/dep,work/dep)
    for name,body in files.items():
        path=work/tag/name
        path.parent.mkdir(exist_ok=True,parents=True)
        with path.open('xb') as out:out.write(body)
    print('Ready',work)
if __name__=='__main__':main()
