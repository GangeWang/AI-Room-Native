"""Only private macOS fixtures. The writer waits for a concurrent reader, then kills itself at its own checkpoint."""
import json, os, secrets, signal, subprocess, sys, time, uuid
from pathlib import Path
from build543 import check, here, sha, snapshot
from run543 import inventory, statuses, report, save

def run(group, exe, point, action):
    case=group/('case-'+point)
    case.mkdir()
    for item in ['data','home','temp']:(case/item).mkdir()
    data=case/'data'
    token=str(uuid.uuid4())
    (case/'owner.marker').write_text(token)
    (case/'synthetic.key').write_bytes(secrets.token_bytes(32))
    env=dict(PATH='/usr/bin:/bin',HOME=str(case/'home'),CFFIXED_USER_HOME=str(case/'home'),TMPDIR=str(case/'temp'),
             QA543_TOKEN=token,AIROOM_LIVE_CLI='0',AIROOM_LIVE_VTS='0')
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
    complete(child('seed'))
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
        time.sleep(0.35)
        check(reader.poll() is None and writer.poll() is None and held==inventory(data),point+' reader passed a held write')
    finally:
        (case/'resume').write_bytes(b'proceed')
    complete(writer,-int(signal.SIGKILL))
    result=complete(reader)
    after=inventory(data)
    again=complete(child('reopen'))
    check(inventory(data)==after and result==again,point+' second reopen changed something')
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
    for name,values in [('before',before),('held',held),('after',after),('reopened',result)]:
        save(case/(name+'.json'),values)
    row=dict(point=point,writer=writer.returncode,otherBlockedMs=350,reopen=reader.returncode,second=0,
             added=len(added),retained=len(set(after)-set(before)),existing='unchanged')
    print(row,flush=True)
    return row
def main():
    os.umask(0o077)
    tag,group=sys.argv[1:]
    check(tag.isalnum() and group.replace('-','').isalnum(),'invalid names')
    meta=json.loads((here/('build-'+tag+'.json')).read_bytes())
    exe=here/('probe-'+tag)
    check(sha(exe)==meta['binary'] and sha(here/'StoreInterruption543.swift')==meta['probeSource'],'unexpected binary')
    check(snapshot(here/tag)==json.loads((here/('source-'+tag+'.json')).read_bytes()),'unexpected source')
    output=here/group
    output.mkdir()
    rows=[]
    for point,name in [('save','write-save'),('backup','write-backup'),('attachment','write-attachment'),
                       ('draft-write','write-draft'),('draft-published','write-draft'),
                       ('initial-before','write-metadata'),('initial-after','write-metadata'),
                       ('overlay-before','write-metadata'),('overlay-after','write-metadata'),
                       ('receipt','write-save')]:
        rows.append(run(output,exe,point,name))
    report(output/'cases.tsv',rows)
if __name__=='__main__':main()
