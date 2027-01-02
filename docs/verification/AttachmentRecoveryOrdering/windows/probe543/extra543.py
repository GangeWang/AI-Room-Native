"""Private Linux / Windows fixtures. The writer waits for a concurrent reader and then terminates itself."""
import json, os, secrets, signal, subprocess, sys, time, uuid
from pathlib import Path
from build543 import check, here, sha, snapshot
from run543 import inventory, statuses, report, save, environment, killCode, executable, probeFile

def run(group, exe, point, action):
    case=group/('case-'+point)
    case.mkdir()
    for item in ['data','home','temp']:(case/item).mkdir()
    data=case/'data'
    token=str(uuid.uuid4())
    (case/'owner.marker').write_text(token)
    (case/'synthetic.key').write_bytes(secrets.token_bytes(32))
    env=environment(case,token)
    def child(name,step='',wait=''):
        return subprocess.Popen([exe,name],cwd=case,env=dict(env,QA543_POINT=step,QA543_WAIT=wait),
                                stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    def complete(p,expected=0):
        out,err=p.communicate(timeout=35)
        check(p.returncode==expected,f'{point}: expected {expected}, got {p.returncode}: {err[-240:]}')
        return json.loads(out) if expected==0 else {}
    def waitFor(p,marker):
        deadline=time.monotonic()+8.0
        while not (case/marker).is_file():
            check(time.monotonic()<deadline and p.poll() is None,f'{point}: never reached {marker}')
            time.sleep(0.01)
    seed=child('seed')
    complete(seed)
    before=inventory(data)
    writer=child(action,point,'hold')
    try:
        waitFor(writer,'trigger.json')
        trigger=json.loads((case/'trigger.json').read_bytes())
        check(trigger['hook']==point,point+' wrong hook')
        held=inventory(data)
        check(trigger['item'] in held,point+' missing subject')
        reader=child('reopen',wait='reader')
        waitFor(reader,'reader-started')
        heldStart=time.perf_counter_ns()
        until=heldStart+350000000
        while True:
            remaining=until-time.perf_counter_ns()
            if remaining<=0: break
            time.sleep(remaining/1e9)
        check(reader.poll() is None and writer.poll() is None and held==inventory(data),point+' reader passed a held write')
        duration=(time.perf_counter_ns()-heldStart)//1000000
    finally:
        (case/'resume').write_bytes(b'proceed')
    complete(writer,killCode)
    result=complete(reader)
    after=inventory(data)
    second=child('reopen')
    again=complete(second)
    twice=inventory(data)
    check(twice==after and result==again,point+' second reopen changed something')
    check(result==statuses(point,False),point+' wrong archive')
    for p,stamp in before.items():
        check(stamp==held[p]==after[p],point+' preexisting object changed: '+p)
    added=sorted(set(held)-set(before))
    check(any(p.startswith('.airoom-') for p in added),point+' no receipt')
    if point=='receipt':
        check(after==held,point+' unverified data must remain exactly as found')
        receipts=[held[p] for p in added if p.startswith('.airoom-')]
        check(len(receipts)==1 and receipts[0]['bytes']==0,point+' expected one unfinished proof')
    else:
        check(after==before,point+' residual: '+str(set(after)-set(before)))
    for name,values in [('before',before),('held',held),('after',after),('twice',twice),('reopened',result),('again',again)]:
        save(case/(name+'.json'),values)
    row=dict(point=point,seed=seed.returncode,writer=writer.returncode,otherBlockedMs=duration,reopen=reader.returncode,second=second.returncode,
             added=len(added),retained=len(set(after)-set(before)),existing='unchanged',opened=result['state'],listed=','.join(result['backups']),
             attachment=result['attachment'].strip())
    hashes=[]
    for path in sorted(held):
        if held[path]['kind']!='file':continue
        scope='existing' if path in before else 'receipt' if path.startswith('.airoom-') else 'staged'
        if scope=='existing' and not path.endswith(('.aesgcm','.airoombackup')):continue
        if scope=='existing':
            scope='attachment' if path.startswith('attachments/') else 'backup' if path.startswith('backups/') else 'state'
        values=[s.get(path,{}).get('sha256','-') for s in (before,held,after,twice)]
        hashes.append(dict(point=point,role=scope,before=values[0],held=values[1],after=values[2],twice=values[3]))
    print(row,flush=True)
    return row,hashes
def main():
    os.umask(0o077)
    tag,group=sys.argv[1:]
    check(tag.isalnum() and group.replace('-','').isalnum(),'invalid names')
    meta=json.loads((here/('build-'+tag+'.json')).read_bytes())
    check((here/'.owner').is_file() and not (here/'.owner').is_symlink(),'unmarked test root')
    exe=executable(tag)
    check(sha(exe)==meta['binary'] and sha(probeFile)==meta['probeSource'],'unexpected binary')
    check(snapshot(here/tag)==json.loads((here/('source-'+tag+'.json')).read_bytes()),'unexpected source')
    output=here/group
    output.mkdir()
    rows=[];hashes=[]
    for point,name in [('save','write-save'),('backup','write-backup'),('attachment','write-attachment'),
                       ('draft-write','write-draft'),('draft-published','write-draft'),
                       ('initial-before','write-metadata'),('initial-after','write-metadata'),
                       ('overlay-before','write-metadata'),('overlay-after','write-metadata'),
                       ('receipt','write-save')]:
        row,details=run(output,exe,point,name)
        rows.append(row);hashes.extend(details)
        report(output/'cases.tsv',rows)
        report(output/'sha256.tsv',hashes)
    check(snapshot(here/tag)==json.loads((here/('source-'+tag+'.json')).read_bytes()),'source drift')
if __name__=='__main__':main()
