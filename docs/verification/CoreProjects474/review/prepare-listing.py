from pathlib import Path
import hashlib,subprocess as sp,shutil,sys
repo=Path.cwd()
source=repo/'cli/Sources/AIROOMHostKit/Pages/ProjectAcceptance.swift'
def sha(data):return hashlib.sha256(data).hexdigest()
folder=Path(sys.argv[1]).resolve()
assert not folder.is_relative_to(repo) and folder.is_dir() and not any(folder.iterdir())
old=sp.check_output(['git','show','097f969592d1cbc61e05312ce66a9d48bf55b31b:'+str(source.relative_to(repo))])
new=source.read_bytes()
assert old.count(b'final class ProjectAcceptance {')==1
for f in sp.check_output(['git','ls-files','-z']).decode().strip('\0').split('\0'):
 if f.startswith('docs/'):continue
 assert (repo/f).is_file() and not (repo/f).is_symlink()
 dest=folder/f
 assert dest.resolve().is_relative_to(folder) and (repo/f).is_file() and not (repo/f).is_symlink()
 dest.parent.mkdir(exist_ok=True,parents=True)
 shutil.copyfile(repo/f,dest)
for data,filename,point,instrument in [
 (old,'PriorProjectAcceptance.swift','        ProjectRoundFiles(words:','        scanCount += 1\n        return ProjectRoundFiles(words:'),
 (new,'ProjectAcceptance.swift','        let result = ProjectRoundFiles(words:','        scanCount += 1\n        let result = ProjectRoundFiles(words:')]:
 text=data.decode()
 assert text.count(point)==1
 text=text.replace('final class ProjectAcceptance {','final class '+filename[:-6]+' {\n    private(set) var scanCount = 0')
 (folder/source.relative_to(repo).parent/filename).write_text(text.replace(point,instrument))
 print(filename,sha(data))
shutil.copyfile(Path(__file__).with_name('ListingScanCheck.swift'),folder/'cli/Tests/AIROOMHostTests/ListingScanCheck.swift')
