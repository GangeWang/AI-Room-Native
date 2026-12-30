from prepare import base,root,src,env,sha
from diskprobe import ProbeImage,new_run
import os,sys,json,uuid,shutil,time,subprocess as sp
from pathlib import Path as P
label=sys.argv[1]
assert label.isalnum()
bundle=root/'build/debug/AIROOMCoreTests.xctest'
assert bundle.is_dir()
out=base/(label+'-cases')
out.mkdir()
source=base/'VolumeRepairProbe.swift'
assert source.read_bytes()==(src/'core/Tests/AIROOMCoreTests/VolumeRepairProbe.swift').read_bytes()
run=new_run(base)
assert run.parent==base
report={'name':label,'images':run.name,'started':time.strftime('%Y-%m-%d %T %z'),'probe':sha(source.read_bytes()),
        'suite':sha((bundle/'Contents/MacOS/AIROOMCoreTests').read_bytes()),'cases':[]}
def save():
    (out/'result.json').write_text(json.dumps(report,indent=2,sort_keys=True,ensure_ascii=False))
def digest(directory):
    return {str(p.relative_to(directory)):sha(p.read_bytes()) for p in directory.rglob('*') if p.is_file()}
def test(c,path,step,title):
    assert path.resolve()==path and path.is_relative_to(run) and path.name=='case-'+c['id']
    p=out/(title+'-'+step+'.log')
    environment=dict(env(),AR513_DIR=str(path),AR513_ID=c['id'],AR513_STABLE=c['stable'],AR513_MODE=c['mode'],AR513_TASK=step)
    cmd=['xcrun','xctest','-XCTest','AIROOMCoreTests.VolumeRepairProbe/testOneProcess',bundle]
    with p.open('xb') as f:
        code=sp.run(cmd,env=environment,cwd=src,stdout=f,stderr=sp.STDOUT,timeout=60).returncode
    data=p.read_text()
    assert data.count('VolumeRepairProbe testOneProcess]\' started.')==1,(p.name,data[-560:])
    if step=='write':
        wanted={'before':86,'after':87,'clean':0}[c['mode']]
        assert code==wanted,(p.name,code,wanted,data[-650:])
        mark,pid=json.loads((path/'writer.json').read_text())
        assert mark==c['mode']
        return dict(exit=code,pid=pid,log=sha(p.read_bytes()))
    assert code==0 and 'Executed 1 test, with 0 failures' in data,(p.name,data[-590:])
    row=json.loads((path/('result-'+step+'.json')).read_text())
    assert row['writer']==c['writer']['pid'] and row['pid']!=row['writer']
    row.update(exit=code,log=sha(p.read_bytes()))
    return row
def inspect(c,path):
    data=path/'data'
    if c['mode']=='clean':
        assert not list(data.glob('.material-*'))
        obj=data
    else:
        obj,=list(data.glob('.material-*'))
        assert (obj/'airoom-repair-ready').is_file()
        assert (obj/'state.aesgcm').exists()==(c['mode']=='before')
        live=data/('attachments/'+c['id']+'.aesgcm')
        assert live.read_bytes()==(obj/'attachments'/live.name).read_bytes()
        backup,=list(data.glob('attachment-recovery-*'))
        assert (backup/live.name).read_bytes()==b'unreadable attachment'
    st=obj.stat()
    return {'dev':st.st_dev,'ino':st.st_ino,'birth':st.st_birthtime,'files':len(digest(data))}
def generate(p,mode):
    c={'id':str(uuid.uuid4()).upper(),'stable':str(uuid.uuid4()).upper(),'mode':mode}
    c['relative']='case-'+c['id']
    dest=p/c['relative']
    dest.mkdir(mode=0o700)
    (dest/'token').write_text(c['stable'])
    c['writer']=test(c,dest,'write',mode)
    c['start']=inspect(c,dest)
    print('writer',mode,c['writer']['exit'],c['start'],flush=True)
    return c
def read(c,p,group):
    title=group+'-'+c['mode']
    origin=c['start']
    current=inspect(c,p)
    same=group=='samecopy'
    again=group=='remount'
    assert (current['ino']==origin['ino'])==again,(group,current,origin)
    if again:assert current['dev']!=origin['dev'] and current['birth']==origin['birth']
    if same:assert current['dev']==origin['dev']
    row=dict(group=group,mode=c['mode'],start=origin,where=current,writer=c['writer'])
    report['cases'].append(row)
    initial=digest(p/'data')
    for step in ['open']+(['partial'] if not again and c['mode']=='before' else [])+['retry','check']:
        info=test(c,p,step,title)
        row[step]=info
        reportNow=digest(p/'data')
        info['changed']=len([k for k in set(initial)|set(reportNow) if initial.get(k)!=reportNow.get(k)])
        initial=reportNow
        print(title,step,info.get('import','-'),info['state'],info['affected'],info['unaffected'],info.get('export','-'),info['priorAtLivePath'],info['priorRetained'],info['changed'],flush=True)
        save()
def copies(cases,volume,parent,group):
    parent.mkdir(mode=0o700)
    for c in cases:
        live=volume/c['relative']
        snap=digest(live)
        dst=parent/c['relative']
        shutil.copytree(live,dst,copy_function=shutil.copy2)
        assert digest(dst)==snap
        assert not os.path.samefile(live/'data/state.aesgcm',dst/'data/state.aesgcm')
        read(c,dst,group)
        assert digest(live)==snap
def main():
    a,b=ProbeImage(run,'a'),ProbeImage(run,'b')
    with a.attached() as (p,start):
        report['start']=start
        cases=[generate(p,m) for m in ('before','after','clean')]
        copies(cases,p,p/'a-copy','samecopy')
    with b.attached() as (q,alternate):
        report['cross']=alternate
        assert alternate['uuid']!=start['uuid']
        for i in range(60):(q/('pad'+str(i))).mkdir(mode=0o700)
        with a.attached() as (p,finish):
            assert start['uuid']==finish['uuid'] and start['dev']!=finish['dev']
            report['finish']=finish
            copies(cases,p,q/'b-copy','crosscopy')
            for c in cases:read(c,p/c['relative'],'remount')
    report['unmounted']=True
    report['ended']=time.strftime('%Y-%m-%d %T %z')
    save()
if __name__=='__main__':main()
