#!/usr/bin/python3
import json,sys,os,time
from pathlib import Path
d=Path(__file__).resolve().parent
assert d.name.startswith('airoom-acceptance-ui.')
kind=Path(sys.argv[0]).name
def answer(prompt):
 with (d/'events.tsv').open('a') as log:
  tag=' '.join(k for k in ['你','茶','ｏｌｄ３１７','ａｌｐｈａ３１７','ｂｅｔａ３１８','ｔｅａ３１７','ｔｅａ７６４','ｆｌｏｗ９','ｑａ','９０１','新話題','７０７','５０６','ａａ１','ｂｂ２','５０５','ｄｒａｆｔ２３６','ａｓｃｉｉ３１６','７１７','QA','tea','sample.txt','Only synthetic data','ｔｅａ','７６４','ａｌｐｈａ','ｂｅｔａ','alpha','beta','hello world','ascii316','red1122','ｒｅｄ１１２２','old317','aa1','bb2','t1','tea317','beta318','alpha317','meeting896','desk896','tea764','out896','file896','fixture','QA lounge','chat','QA Flow','QA proposals','QA review','QA candidates','candidateA','candidateB','317','318','764','901'] if k in prompt)
  log.write(f'{time.time():.1f}\t{kind}\t{len(prompt)}\t{tag}\n')
 time.sleep(.9)
 if 'AIROOM_ACTION' in prompt or '"action"' in prompt:return '{"action":"pass"}'
 if '"rounds"' in prompt and '"tasks"' in prompt:return '{"rounds":[{"key":"a","title":"QA round","goal":"Check"}],"tasks":[{"key":"t","round":"a","title":"QA verify","member":"codex","goal":"read file","files":["sample.txt"]}]}'
 return 'QA '+kind+' completed'
def emit(v):print(json.dumps(v,ensure_ascii=False),flush=True)
if kind=='fixture-codex':
 for line in sys.stdin:
  try:m=json.loads(line)
  except:continue
  op=m.get('method')
  if 'id' not in m:continue
  v={}
  if op=='initialize':v={'userAgent':'local UI fixture'}
  elif op in ['thread/start','thread/resume']:v={'thread':{'id':'test-A-279'}}
  elif op=='turn/start':v={'turn':{'id':'a1'}}
  emit({'id':m['id'],'result':v})
  if op=='turn/start':
   emit({'method':'item/agentMessage/delta','params':{'delta':answer(json.dumps(m,ensure_ascii=False))}})
   emit({'method':'turn/completed','params':{'turn':{'status':'completed'}}})
   break
else:
 if '--version' in sys.argv:print('1.0.0');exit()
 if '-p' not in sys.argv and '--print' not in sys.argv:exit()
 data=sys.stdin.read()
 emit({'type':'result','subtype':'success','is_error':False,'session_id':'04381d85-344a-4ee8-9c9d-b47beff631f1','result':answer(data)})
