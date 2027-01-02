"""Controlled missing-receipt experiment for a frozen Linux binary. No edits to product or replay executable."""
from pathlib import Path,PurePosixPath
import json,os,re,secrets,subprocess,sys,uuid
script=Path(__file__).resolve()
sys.path.insert(0,str(script.parent.parent/'probe'))
from build543 import check,here,sha,snapshot
from run543 import inventory,report,save,environment,killCode,points,pending,statuses,executable,probeFile

def scope(rel):
    return any(part.startswith(('.write-','.backup-')) for part in PurePosixPath(rel).parts)
def require_no_stage(point):
    case=Path.cwd().resolve()
    check(case.parent==here/'negativeCases' and case.name=='case-'+point and point in points and
          (case/'owner.marker').read_text()==os.environ['QA543_TOKEN'],'wrong control case')
    present=inventory(case/'data')
    watched=json.loads((case/'owned.json').read_bytes())
    left=[p for p in watched if p in present]
    if left:
        print('FAIL',point,'temporary entries still present',len(left),flush=True)
        return 3
    print('PASS',point,'all selected temporary entries absent',flush=True)
    return 0

def replay(point,verb,base,exe):
    case=base/('case-'+point)
    case.mkdir()
    for d in ['home','temp','data','held']:(case/d).mkdir()
    token=str(uuid.uuid4())
    (case/'owner.marker').write_text(token)
    (case/'synthetic.key').write_bytes(secrets.token_bytes(32))
    data=case/'data'
    codes={}
    def child(name,args,expected=0,stop=''):
        p=subprocess.run(args,env=environment(case,token,stop),cwd=case,capture_output=True,timeout=40)
        (case/(name+'.log')).write_bytes(p.stdout+p.stderr)
        codes[name]=p.returncode
        save(case/'statuses.json',codes)
        check(p.returncode==expected,point+' '+name+' '+str(p.returncode)+': '+p.stderr[-160:].decode(errors='replace'))
        return p.stdout
    child('seed',[exe,'seed'])
    before=inventory(data)
    child('writer',[exe,'write-'+verb],killCode,point)
    check(json.loads((case/'trigger.json').read_bytes())['hook']==point,'different interruption point')
    now=inventory(data)
    added=sorted(set(now)-set(before))
    tickets=[p for p in added if re.fullmatch(r'\.airoom-(writer|copy)-[A-F0-9-]{36}',p)]
    staged=[p for p in added if scope(p)]
    check(len(tickets)==sum(pending[point]) and staged,'missing receipts or empty fixture')
    for p in tickets:check(now[p]['kind']=='file' and now[p]['nlink']==1 and now[p]['bytes']>0,'invalid ticket')
    save(case/'owned.json',staged)
    save(case/'before.json',before)
    save(case/'atStop.json',now)
    def open_twice(prefix):
        current=inventory(data)
        result=json.loads(child(prefix+'-first',[exe,'reopen']))
        first=inventory(data)
        result2=json.loads(child(prefix+'-second',[exe,'reopen']))
        second=inventory(data)
        check(first==second and result==result2==statuses(point,False),'reopen changed published state '+point)
        save(case/(prefix+'-inventory.json'),second)
        save(case/(prefix+'-read.json'),result)
        return current,second
    # Only generated receipts for this freshly interrupted writer. A move within this one private folder
    # keeps inode, creation time, contents and access permissions. The test never opens a user store.
    moved=[]
    try:
        for p in tickets:
            old=data/p;dest=case/'held'/p
            check(not os.path.lexists(dest) and not old.is_symlink(),'unexpected control path')
            old.rename(dest)
            moved.append((old,dest))
        missing,untouched=open_twice('missing')
        check(missing==untouched=={k:v for k,v in now.items() if k not in tickets},'unproven data changed')
        failed=child('negative-observer',[sys.executable,'-B',script,'--observe',point],3)
        check(failed.decode().strip()==f'FAIL {point} temporary entries still present {len(staged)}','unrelated observer failure')
    finally:
        for old,dest in moved:
            check(not os.path.lexists(old) and not dest.is_symlink(),'original name is no longer free')
            dest.rename(old)
    restored,clean=open_twice('restored')
    check(restored==now,'proof file ID, bytes or metadata changed')
    check(clean=={k:v for k,v in now.items() if k not in tickets+staged},'post-restoration state drift')
    passed=child('restored-observer',[sys.executable,'-B',script,'--observe',point])
    check(passed.decode().startswith('PASS '+point),'restored observer absent')
    row=dict(point=point,writer=codes['writer'],moved=len(moved),temporaryObjects=len(staged),
        firstWithout=codes['missing-first'],secondWithout=codes['missing-second'],checkWithout=codes['negative-observer'],
        unexpectedForCleanup=len(staged),matchingIDAndHash='yes',firstRestored=codes['restored-first'],
        secondRestored=codes['restored-second'],checkRestored=codes['restored-observer'],temporaryAfter=0,
        primary=statuses(point,False)['state'],archiveAndAttachment='verified')
    print(row,flush=True)
    return row

def main():
    check(sys.platform=='linux' and (here/'.owner').is_file(),'expected isolated Linux workspace')
    if len(sys.argv)==3 and sys.argv[1]=='--observe':return require_no_stage(sys.argv[2])
    check(len(sys.argv)==1 and Path.cwd().resolve()==here,'expected replay root')
    exe=executable('fixed')
    expected=json.loads((here/'build-fixed.json').read_bytes())
    source=json.loads((here/'source-fixed.json').read_bytes())
    def verify():
        check(sha(exe)==expected['binary'] and sha(probeFile)==expected['probeSource'] and snapshot(here/'fixed')==source,'frozen replay or source drift')
    verify()
    out=here/'negativeCases'
    out.mkdir()
    rows=[]
    for point,verb in points.items():
        rows.append(replay(point,verb,out,exe))
        report(out/'cases.tsv',rows)
    verify()
    return 0
if __name__=='__main__':raise SystemExit(main())
