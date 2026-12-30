from pathlib import Path as P
import csv,sys,json,time,hashlib
base=P(__file__).resolve().parent
def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()
def blocked(s):
    return s.startswith('blocked:')
def audit(name):
    folder=base/(name+'-cases')
    info=json.loads((folder/'result.json').read_text())
    assert info['name']==name and info['unmounted'] is True
    assert info['probe']==digest(base/'VolumeRepairProbe.swift')
    assert info['finish']['uuid']==info['start']['uuid']!=info['cross']['uuid']
    assert info['finish']['dev']!=info['start']['dev']
    for disk in ('start','finish','cross'):assert info[disk]['fs']=='APFS'
    seen=set();pids=set()
    for case in info['cases']:
        group,mode=case['group'],case['mode']
        assert (group,mode) not in seen and mode in ['before','after','clean']
        seen.add((group,mode))
        vol=info[{'samecopy':'start','crosscopy':'cross','remount':'finish'}[group]]
        assert case['where']['dev']==vol['dev'] and case['start']['dev']==info['start']['dev']
        assert (case['where']['ino']==case['start']['ino'])==(group=='remount')
        if group=='remount':assert case['where']['birth']==case['start']['birth']
        assert case['writer']['exit']=={'before':86,'after':87,'clean':0}[mode]
        assert case['writer']['log']==digest(folder/(mode+'-write.log'))
        steps=['open','retry','check']
        if group!='remount' and mode=='before':steps.insert(1,'partial')
        for step in steps:
            row=case[step]
            assert row['exit']==0 and row['writer']==case['writer']['pid']!=row['pid']
            assert row['task']==step and row['mode']==mode and row['pid'] not in pids
            pids.add(row['pid'])
            log=folder/('-'.join((group,mode,step))+'.log')
            assert row['log']==digest(log) and 'Executed 1 test, with 0 failures' in log.read_text()
            assert row['unaffected']=='unchanged'
            assert row['state']!='prior' or row['affected']!='replacement',('mixed',group,mode,step)
            case['volume']=vol
            case['sourceVolume']=info['start']
            case['steps']=steps
    assert len(seen)==9 and len(pids)==29
    return info
def expected(case,original):
    op=case['open'];mode=case['mode'];group=case['group'];part=case.get('partial')
    def restored(row):
        return row['state']=='imported' and row['affected']=='replacement' and row['export']=='imported'
    if original and ((group!='remount' and mode!='clean') or (group=='remount' and mode=='before')):
        reason='blocked:'+('AttachmentRollbackError' if group=='remount' else 'CocoaError-259')
        assert op['state']==op['export']==case['retry']['import']==case['check']['state']==reason
        assert op['affected']=='replacement' and op['priorRetained']=='true'
        if part:assert part['import']==reason
        return 'prior defect'
    if not original and mode=='before':
        assert op['state']=='prior' and blocked(op['affected']) and blocked(op['export']),(group,mode,'unexpected open',op)
        if group=='remount':
            assert op['priorAtLivePath']=='true' and op['materialFolders']=='0',op
        else:
            assert op['priorRetained']=='true',op
            assert blocked(part['import']) and part['state']=='prior' and blocked(part['affected']) and part['priorRetained']=='true',part
    else:
        assert restored(op),op
        if mode=='after':assert op['priorRetained']=='true',op
    assert case['retry']['import']=='imported' and restored(case['retry']) and restored(case['check']),case['retry']
    if mode!='clean':assert case['check']['priorRetained']=='true',case['check']
    return 'pass'
def write(info,label):
    fields=['version','group','mode','step','write_pid','write_exit','pid','state','affected','unaffected','import','export','priorAtLivePath','priorRetained','materialFolders','changed','start_st_dev','st_dev','start_inode','inode','start_volume_UUID','volume_UUID','writer_log_sha256','reader_log_sha256']
    rows=[]
    for report in info:
        for c in report['cases']:
            for step in c['steps']:
                r=c[step]
                rows.append([report['name'],c['group'],c['mode'],step,c['writer']['pid'],c['writer']['exit'],r['pid']]+[r.get(key,'-') for key in fields[7:16]]+[c['start']['dev'],c['where']['dev'],c['start']['ino'],c['where']['ino'],c['sourceVolume']['uuid'],c['volume']['uuid'],c['writer']['log'],r['log']])
    assert all(len(r)==len(fields) for r in rows)
    with (base/(label+'.tsv')).open('w',encoding='utf-8',newline='') as stream:
        w=csv.writer(stream,delimiter='\t',lineterminator='\n')
        w.writerow(fields);w.writerows(rows)
if __name__=='__main__':
    reports=[audit(v) for v in sys.argv[1:]]
    assert reports and reports[0]['name']=='original'
    write(reports,'results')
    for report in reports:
        original=report['name']=='original'
        outcomes=[]
        for c in report['cases']:
            try:outcomes.append(expected(c,original))
            except AssertionError as err:
                print(c['group'],c['mode'],'check failed',str(err)[:320])
                outcomes.append('unexpected')
        print(report['name'],outcomes.count('pass'),'passed',outcomes.count('prior defect'),'prior defects',outcomes.count('unexpected'),'unexpected')
        assert outcomes.count('unexpected')==0
