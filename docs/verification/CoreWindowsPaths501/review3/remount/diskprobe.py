import os,plistlib,uuid,subprocess as sp,json,time,sys,contextlib,signal
from pathlib import Path as P

def call(*args):
    return sp.check_output([str(x) for x in args],stderr=sp.PIPE)
def hd(*args):
    return call('/usr/bin/hdiutil',*args)
def plist(*args):
    response=hd(*args)
    if response.startswith(b"<?xml"): response=response[:response.index(b"</plist>")+8]
    return plistlib.loads(response)
def own_image(disk):
    # Query mappings, retain only the exact path of our own newly-created image.
    mappings=[i for i in plist('info','-plist')['images'] if P(i.get('image-path','')).resolve()==disk]
    assert len(mappings)<=1
    return mappings[0] if mappings else None
def new_run(parent):
    parent=P(parent).resolve()
    assert parent==P(__file__).parent.resolve()
    folder=parent/('probe-'+uuid.uuid4().hex)
    folder.mkdir(mode=0o700)
    return folder
class ProbeImage:
    def __init__(self,folder,suffix):
        assert folder.parent==P(__file__).parent.resolve() and folder.name.startswith('probe-')
        assert suffix in ['a','b']
        self.dir=folder
        self.name='AR513'+suffix+uuid.uuid4().hex[:8]
        self.disk=folder/(self.name+'.sparseimage')
        self.mount=folder/('mount-'+suffix)
        assert not self.disk.exists() and not self.mount.exists()
        hd('create','-size','128m','-type','SPARSE','-fs','APFS','-volname',self.name,self.disk)
        assert self.disk.is_file() and self.disk.resolve()==self.disk
        self.id=(self.disk.stat().st_ino,self.disk.stat().st_dev)
    def check(self):
        assert self.disk.resolve()==self.disk and self.id==(self.disk.stat().st_ino,self.disk.stat().st_dev)
        assert self.mount.resolve()==self.mount
    @contextlib.contextmanager
    def attached(self):
        self.check()
        assert own_image(self.disk) is None and not os.path.ismount(self.mount)
        if not self.mount.exists():self.mount.mkdir(mode=0o700)
        assert not list(self.mount.iterdir())
        try:
            record=plist('attach','-nobrowse','-noautoopen','-owners','on','-plist','-mountpoint',self.mount,self.disk)
            self.check()
            assert os.path.ismount(self.mount)
            node,=[e['dev-entry'] for e in record['system-entities'] if e.get('mount-point')==str(self.mount)]
            assert any(e.get('dev-entry')==node and e.get('mount-point')==str(self.mount) for e in own_image(self.disk)['system-entities'])
            details=plistlib.loads(call('/usr/sbin/diskutil','info','-plist',node))
            assert details['VolumeName']==self.name and details['MountPoint']==str(self.mount) and details['FilesystemType'].lower()=='apfs'
            metadata={'dev':self.mount.stat().st_dev,'uuid':details['VolumeUUID'],'fs':'APFS'}
            print('attached',self.mount.name,metadata,flush=True)
            yield self.mount,metadata
        finally:
            self.detach()
    def detach(self):
        self.check()
        record=own_image(self.disk)
        if record is None:return
        nodes=[e for e in record['system-entities'] if 'mount-point' in e]
        assert len(nodes)==1 and nodes[0]['mount-point']==str(self.mount)
        assert os.path.ismount(self.mount)
        for attempt in range(3):
            try:
                hd('detach',self.mount)
                break
            except sp.CalledProcessError:
                if attempt==2:raise
                time.sleep(0.3)
        assert own_image(self.disk) is None and not os.path.ismount(self.mount)
        print('detached',self.mount.name,flush=True)
if __name__=='__main__':
    try:
        folder=new_run(P(__file__).parent)
        a,b=ProbeImage(folder,'a'),ProbeImage(folder,'b')
        with a.attached() as (p,start):
            (p/'owned').write_text('AR513 test')
            ino=(p/'owned').stat().st_ino
        with b.attached():
            with a.attached() as (p,end):
                assert (p/'owned').read_text()=='AR513 test' and (p/'owned').stat().st_ino==ino
                assert start['uuid']==end['uuid'] and start['dev']!=end['dev']
        print('passed',folder.name)
    except sp.CalledProcessError as error:
        print(error.output[:500],error.stderr[:500],file=sys.stderr)
        raise
