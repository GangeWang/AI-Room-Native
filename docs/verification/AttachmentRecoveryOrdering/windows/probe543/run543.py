"""Only synthetic cases, explicit roots, and abrupt termination of the writer itself."""
from pathlib import Path,PurePosixPath
import argparse,csv,hashlib,json,os,re,secrets,signal,stat,subprocess,sys,uuid
from build543 import check,sha,here,snapshot
os.umask(0o077)
windows=sys.platform=='win32'
killCode=83 if windows else -int(signal.SIGKILL)
probeFile=Path(__file__).resolve().parent/'StoreInterruption543.swift'
def executable(tag):return here/('probe-'+tag+('.exe' if windows else ''))
def environment(case,token,point=''):
    temp=str(case/'temp');home=str(case/'home')
    env=dict(HOME=home,CFFIXED_USER_HOME=home,TMPDIR=temp,QA543_TOKEN=token,QA543_POINT=point,AIROOM_LIVE_CLI='0',AIROOM_LIVE_VTS='0')
    if windows:
        for name in ['PATH','SystemRoot','WINDIR','COMSPEC','PATHEXT','PROCESSOR_ARCHITECTURE','SystemDrive']:
            if name in os.environ:env[name]=os.environ[name]
        env.update(TEMP=temp,TMP=temp,USERPROFILE=home,LOCALAPPDATA=home,APPDATA=home)
    else:env['PATH']='/usr/bin:/bin'
    return env
points={'save':'save','save-published':'save','backup':'backup','restore-backup':'restore',
        'restore-write':'restore','draft-write':'draft','draft-published':'draft','attachment':'attachment'}
ordinary=['save','backup','restore','draft','attachment']
pending={'save':(1,0),'save-published':(1,0),'backup':(0,1),'restore-backup':(0,1),
         'restore-write':(1,0),'draft-write':(1,1),'draft-published':(1,1),'attachment':(1,0)}
def save(path,value):
    path.write_text(json.dumps(value,indent=2,sort_keys=True,ensure_ascii=False)+'\n')
def report(path,items):
    with path.open('w',newline='',encoding='utf-8') as out:
        writer=csv.DictWriter(out,fieldnames=items[0].keys(),delimiter='\t',lineterminator='\n')
        writer.writeheader();writer.writerows(items)
def inventory(root):
    result={}
    def add(p):
        s=p.lstat()
        data=dict(id=[s.st_dev,s.st_ino],mode=oct(stat.S_IMODE(s.st_mode)),nlink=s.st_nlink)
        if stat.S_ISLNK(s.st_mode) or (windows and s.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT):
            data.update(kind='link',target=os.readlink(p))
        elif stat.S_ISREG(s.st_mode):
            # The held Windows transaction locks the first byte of its empty lock file.
            # A zero-byte receipt is still being sealed. Never reopen either for writing.
            digest=sha(p) if s.st_size else hashlib.sha256(b'').hexdigest()
            data.update(kind='file',bytes=s.st_size,sha256=digest,mtime=s.st_mtime_ns)
        elif stat.S_ISDIR(s.st_mode):
            data.update(kind='folder');data.pop('nlink')
            for child in p.iterdir():add(child)
        else:raise RuntimeError('unknown fixture item')
        result[p.relative_to(root).as_posix()]=data
    for child in root.iterdir():add(child)
    return result
def statuses(name,normal):
    state=2 if name=='save-published' or (normal and name=='save') else (0 if normal and name=='restore' else 1)
    backup=['manual:QA543-v0']
    if normal and name=='backup':backup.append('manual:QA543-v1')
    if normal and name=='draft':backup.append('manual:QA543-v2')
    if (normal and name=='restore') or name=='restore-write':backup.append('safety:QA543-v1')
    attachment=2 if normal and name=='attachment' else 1
    return dict(state=f'QA543-v{state}',titles=[f'local-{state}'],backups=sorted(backup),attachments=1,
                attachment=f'synthetic attachment v{attachment}\n',skipped=0)
def trial(exe,tag,group,name,repeat,normal,mode):
    title=('normal-' if normal else 'interrupt-')+name
    case=group/('case-'+title+'-'+str(repeat))
    case.mkdir()
    token=str(uuid.uuid4())
    for item in ['data','home','temp','outside']:(case/item).mkdir()
    data=case/'data'
    (case/'owner.marker').write_text(token)
    (case/'synthetic.key').write_bytes(secrets.token_bytes(32))
    log=[]
    def run(phase,action,point=''):
        env=environment(case,token,point)
        code=subprocess.run([exe,action],cwd=case,env=env,capture_output=True,timeout=45)
        (case/(phase+'.log')).write_bytes(code.stdout+code.stderr)
        log.append(dict(phase=phase,action=action,point=point,code=code.returncode))
        save(case/'statuses.json',log)
        check(code.returncode==(killCode if point else 0),f'{tag} {case.name} {phase} unexpected status {code.returncode}: '+str(code.stderr[-400:]))
        if not point:return json.loads(code.stdout)
    def shot(phase):
        result=inventory(data)
        save(case/(phase+'.json'),result)
        return result
    check(run('seed','seed')==dict(done='seed'),'bad seed')
    original=next((data/'backups').glob('AIROOM-backup-*.airoombackup'))
    attachment=next((data/'attachments').glob('*.aesgcm'))
    oldName=original.relative_to(data).as_posix();attName=attachment.relative_to(data).as_posix()
    protected='state.aesgcm'
    # User lookalikes include correctly sealed old state bytes, ordinary file,
    # directory, and links to unrelated, still synthetic objects.
    def random(prefix):return prefix+str(uuid.uuid4()).upper()
    own=data/random('.write-');own.mkdir()
    (own/'state.aesgcm').write_bytes(original.read_bytes())
    (data/'backups'/random('.backup-')).write_bytes(original.read_bytes())
    (case/'outside'/'note').write_bytes(b'private qa sentinel')
    if windows:
        # Junctions cover directory reparse points without requiring developer mode or elevation.
        for link in [data/random('.write-'),data/'backups'/random('.backup-')]:
            subprocess.run([os.environ['COMSPEC'],'/d','/c','mklink','/J',str(link),str(case/'outside')],cwd=case,check=True,capture_output=True)
            check(link.lstat().st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT,'missing reparse fixture')
    else:
        (data/random('.write-')).symlink_to('../outside',target_is_directory=True)
        (data/'backups'/random('.backup-')).symlink_to('../../outside/note')
    sentinels=inventory(case/'outside')
    clean=shot('planted')
    expected_initial=statuses('existing',False)
    check(run('first-read','reopen')==expected_initial,'seed load failed')
    prior=shot('before')
    check(clean==prior,'planted items altered on a clean reopen')
    main=prior[protected];old=prior[oldName];att=prior[attName]
    check(main['sha256']!=old['sha256'],'need different state and backup')
    if not windows:check(prior[protected]['mode']=='0o600' and old['mode']=='0o600','unexpected file permissions')
    action=name if normal else points[name]
    run('writer','write-'+action,'' if normal else name)
    trigger=case/'trigger.json'
    if normal:check(not trigger.exists(),'unexpected control checkpoint')
    else:
        where=json.loads(trigger.read_bytes())
        check(where['hook']==name,'different checkpoint')
    now=shot('interrupted')
    added=set(now)-set(prior)
    def sibling(p,prefix):
        part=PurePosixPath(p)
        return str(part.parent) in ('.','attachments','backups') and bool(re.fullmatch(re.escape(prefix)+r'[A-Fa-f0-9-]{36}',part.name))
    writes=sorted(p for p in added if sibling(p,'.write-') and now[p]['kind']=='folder')
    backups=sorted(p for p in added if sibling(p,'.backup-') and now[p]['kind']=='file')
    tickets=sorted(p for p in added if re.fullmatch(r'\.airoom-(writer|copy)-[A-Fa-f0-9-]{36}',p))
    if mode=='clean' and not normal:
        check(tickets and all(now[p]['kind']=='file' and now[p]['bytes']>0 for p in tickets),'no authenticated receipt at stop')
    elif normal or mode=='baseline':
        check(not tickets,'unexpected control receipt')
    check((len(writes),len(backups))==((0,0) if normal else pending[name]),'unexpected staging shape '+case.name+' '+str(added))
    if not normal:check(where['item'] in added,'hook is not a new entry')
    check(prior[oldName]==now[oldName],'existing backup changed')
    projected=statuses(name,normal)
    if projected['state']=='QA543-v1':check(now[protected]==main,'primary state changed prematurely')
    else:check(now[protected]['sha256']!=main['sha256'],'expected publication did not happen')
    if projected['attachment']==expected_initial['attachment']:check(now[attName]==att,'attachment drift')
    else:check(now[attName]['sha256']!=att['sha256'],'attachment control missing')
    def prove_owners(after):
        for path,meta in prior.items():
            if path not in (protected,attName):check(after.get(path)==meta,'unrelated fixture changed '+path)
        check(inventory(case/'outside')==sentinels,'link target changed')
    prove_owners(now)
    records=sorted(p for p in added if p.startswith('backups/AIROOM-backup-') and p.endswith('.airoombackup'))
    check(len(records)==len(projected['backups'])-1,'unexpected formal backup count')
    if records and name!='draft':check(now[records[0]]['sha256']==main['sha256'],'new backup not exact')
    staged=sorted(p for p in added if p in backups or (now[p]['kind']=='file' and any(p.startswith(w+'/') for w in writes)))
    check(len(staged)==len(backups)+int(bool(writes) and not name.endswith('-published')),'wrong staged payload count')
    # Verify encrypted payloads through the unmodified SealedFiles codec before a new store can clean anything.
    selected=[protected,oldName,attName]+staged+records
    save(case/'verify.json',selected)
    decoded=run('verify-staged','verify')
    check(decoded[oldName]=='QA543-v0' and decoded[protected]==projected['state'] and decoded[attName]==projected['attachment'],'decoded payloads changed')
    for p in staged:
        if p in backups:
            value='QA543-v2' if name=='draft-published' else 'QA543-v1'
            if name!='draft-published':check(now[p]['sha256']==main['sha256'],'temporary backup does not match the current state')
        elif name=='attachment':value='synthetic attachment v2\n'
        elif name=='restore-write':value='QA543-v0'
        else:value='QA543-v2'
        check(decoded[p]==value,'unexpected temporary content')
        if not windows:check(now[p]['mode']=='0o600','unexpected temporary mode')
    check(shot('after-verify')==now,'inspection modified the store')
    reopened=run('first-reopen','reopen')
    after=shot('after')
    twice=run('second-reopen','reopen')
    final=shot('twice')
    check(reopened==projected and twice==projected,'reopened content, list, or attachment mismatch')
    check(final==after,'second reopen changed files')
    prove_owners(after)
    for p in [protected,oldName,attName]+records:check(after[p]==now[p],'published file changed on reopen')
    residual=[p for p in writes+backups if p in after]
    if mode=='baseline' or normal:check(after==now,'baseline reopened with a different inventory')
    if mode=='clean':
        check(not residual and not any(p in after for p in staged+tickets),'staging or receipts survived in candidate')
        check(set(after)==set(prior)|set(records),'new unrelated object or missing preexisting object')
    if mode=='observe':
        for p in residual:
            check(after[p]==now[p],'surviving temporary changed')
    save(case/'summary.json',dict(case=title,repeat=repeat,writer=log[2]['code'],hook=None if normal else where,
                                  oldBackup=oldName,attachment=attName,added=sorted(added),writes=writes,backups=backups,remaining=residual,
                                  decoded=decoded,first=reopened,second=twice))
    row=dict(version=tag,case=title,iteration=repeat,writer=log[2]['code'],verify=log[3]['code'],first=log[4]['code'],second=log[5]['code'],
             writeAtStop=len(writes),backupAtStop=len(backups),writeAfter=sum(p in after for p in writes),
             backupAfter=sum(p in after for p in backups),ticketsAtStop=len(tickets),ticketsAfter=sum(p in after for p in tickets),
             previousBackup='QA543-v0',openedState=projected['state'],
             listed=','.join(reopened['backups']),attachment=reopened['attachment'].strip(),ownerLookalikes='4 intact',linkTarget='intact')
    details=[]
    for label,path in [('state',protected),('old-backup',oldName),('attachment',attName)]+[('new-backup',p) for p in records]+[('temporary',p) for p in staged]:
        digests=[shot.get(path,{}).get('sha256','-') for shot in [prior,now,after,final]]
        details.append(dict(version=tag,case=title,iteration=repeat,role=label,decoded=decoded[path].strip(),
                            before=digests[0],atStop=digests[1],first=digests[2],second=digests[3]))
    print(tag,title,repeat,'writer',row['writer'],'at-stop',len(writes),len(backups),'after',row['writeAfter'],row['backupAfter'],flush=True)
    return row,details
def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('tags',nargs='+')
    parser.add_argument('--run',required=True)
    parser.add_argument('--repeats',type=int,default=3)
    parser.add_argument('--mode',choices=['baseline','clean','observe'],default='baseline')
    opts=parser.parse_args()
    check(sys.platform in ('linux','win32') and re.fullmatch('[a-zA-Z0-9-]+',opts.run) and 1<=opts.repeats<=20,'Linux or Windows and fresh private test name required')
    check((here/'.owner').is_file() and not (here/'.owner').is_symlink(),'unmarked test root')
    output=here/opts.run
    output.mkdir()
    cases=[];details=[]
    for tag in opts.tags:
        check(re.fullmatch('[a-zA-Z0-9-]+',tag),'invalid archive label')
        meta=json.loads((here/('build-'+tag+'.json')).read_bytes())
        exe=executable(tag)
        check(sha(exe)==meta['binary'] and sha(probeFile)==meta['probeSource'],'helper changed')
        source=json.loads((here/('source-'+tag+'.json')).read_bytes())
        check(snapshot(here/tag)==source,'product sources changed')
        group=output/tag
        group.mkdir()
        for step,normal in [(point,False) for point in points]+[(point,True) for point in ordinary]:
            for index in range(1,(1 if normal else opts.repeats)+1):
                result,files=trial(exe,tag,group,step,index,normal,opts.mode)
                cases.append(result);details.extend(files)
                report(output/'cases.tsv',cases)
                report(output/'sha256.tsv',details)
        check(sha(exe)==meta['binary'] and snapshot(here/tag)==source,'source drift during tests')
    print('Complete',len(cases),'trials',len(details),'digest rows',flush=True)
if __name__=='__main__':main()
