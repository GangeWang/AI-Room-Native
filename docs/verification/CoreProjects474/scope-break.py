import subprocess as sp,sys,os,pathlib,hashlib,json,tempfile,shutil
root=pathlib.Path.cwd()
assert (root/'.github/scripts/test-tested.sh').is_file()
d=pathlib.Path(tempfile.mkdtemp(prefix='key495-'))
try:
 for name in ['test-tested.sh','tested.sh']:shutil.copyfile(root/'.github/scripts'/name,d/name)
 p=d/'tested.sh'
 original=p.read_text()
 clause="documents=('docs/**' '*.md' '*/*.md')"
 assert original.count(clause)==1
 env=dict(os.environ,TMPDIR=str(d))
 for k in ['GITHUB_TOKEN','GH_TOKEN','GITHUB_ACTIONS','GIT_DIR','GIT_WORK_TREE','GIT_INDEX_FILE']:env.pop(k,None)
 def check():
  done=sp.run(['bash','test-tested.sh'],cwd=d,capture_output=True,env=env,text=True,timeout=79)
  faults=[l.split(': expected')[0] for l in done.stdout.splitlines() if l.startswith('FAIL ')]
  return (done.returncode,done.stdout.count('ok  '),faults,hashlib.sha256(done.stdout.encode()).hexdigest())
 for item,change,cases in [
  ('CLI source',clause[:-1]+" 'cli/Sources/AIROOMHostKit/**')",['FAIL changing cli/Sources/AIROOMHostKit/Pages/DeskAttachments.swift','FAIL drop leaves']),
  ('CLI tests',clause[:-1]+" 'cli/Tests/AIROOMHostTests/**')",['FAIL changing cli/Tests/AIROOMHostTests/DeskFileDeliveryTests.swift','FAIL drop leaves']),
  ('CLI docs',clause.replace("'*/*.md'","'core/*.md'"),['FAIL changing cli/README.md','FAIL drop leaves'])]:
  before=check()
  assert before[:3]==(0,41,[])
  try:
   p.write_text(original.replace(clause,change))
   broken=check()
   assert broken[:3]==(1,39,cases),broken
  finally:p.write_text(original)
  after=check()
  assert after==before
  print(json.dumps(dict(case=item,original=clause,change=change,green=before,broken=broken,restored=after)),flush=True)
finally:
 assert d.name.startswith('key495-')
 shutil.rmtree(d)
