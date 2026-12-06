import importlib.util
from pathlib import Path
import subprocess
import sys
import unittest
spec=importlib.util.spec_from_file_location('metadata_wait_test',Path(__file__).resolve().parents[1]/'metadata_wait.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
class MetadataWaitTests(unittest.TestCase):
 def setUp(self):self.time=0;self.calls=[];self.codes=[]
 def invoke(self,cmd,check=False,**kwargs):self.calls.append(cmd);return subprocess.CompletedProcess(cmd,self.codes.pop(0))
 def sleep(self,seconds):self.time+=seconds
 def runwait(self,enabled,timeout=60):return m.run(['python3','verify.py'],enabled,timeout,30,self.invoke,lambda:self.time,self.sleep)
 def test_disabled_preserves_first_failure_without_retry(self):self.codes=[1,0];self.assertEqual(self.runwait(False),1);self.assertEqual(len(self.calls),1)
 def test_enabled_retries_until_authoritative_success(self):self.codes=[75,75,0];self.assertEqual(self.runwait(True,90),0);self.assertEqual(len(self.calls),3)
 def test_timeout_never_converts_failure_to_success(self):self.codes=[75,75,75];self.assertEqual(self.runwait(True),75);self.assertEqual(self.time,60)
 def test_cancellation_signal_not_retried(self):self.codes=[-15,0];self.assertEqual(self.runwait(True),-15);self.assertEqual(len(self.calls),1)
 def test_verifier_command_is_never_mutated(self):self.codes=[75,0];self.runwait(True);self.assertEqual(self.calls,[['python3','verify.py']]*2)
 def test_each_invocation_is_bounded_by_remaining_deadline(self):
  budgets=[]
  def invoke(command,**kwargs):
   budgets.append(kwargs['timeout']);self.time+=5
   return subprocess.CompletedProcess(command,75)
  self.assertEqual(m.run(['verify'],True,40,30,invoke,lambda:self.time,self.sleep),75)
  self.assertEqual(budgets,[40,5])
 def test_hanging_verifier_timeout_cannot_succeed_or_retry(self):
  calls=[]
  def invoke(command,**kwargs):
   calls.append(kwargs);raise subprocess.TimeoutExpired(command,kwargs['timeout'])
  self.assertEqual(m.run(['verify'],True,10,30,invoke,lambda:0,self.sleep),124)
  self.assertEqual(calls,[{'check':False,'timeout':10}])
 def test_real_hung_child_is_terminated_at_deadline(self):
  self.assertEqual(m.run([sys.executable,'-c','import time; time.sleep(10)'],True,0.05),124)
 def test_expired_budget_never_starts_command(self):
  self.assertEqual(self.runwait(True,0),124);self.assertEqual(self.calls,[])
 def test_invalid_unbounded_controls_reject(self):
  for args in [([],False,10,1),(['x'],True,-1,1),(['x'],True,10,0),(['x'],True,float('inf'),1),(['x'],True,10,float('nan'))]:
   with self.assertRaises(ValueError):m.run(*args)
  for controls in [dict(ceiling=29),dict(ceiling=float('inf')),dict(growth=0.5),dict(growth=float('nan'))]:
   with self.subTest(controls=controls),self.assertRaises(ValueError):m.run(['x'],True,10,30,**controls)
 def pending(self,timeout,**controls):
  # A verifier that stays pending and takes no time: every start is one full set of API reads.
  starts=[]
  def invoke(command,**kwargs):starts.append(self.time);return subprocess.CompletedProcess(command,75)
  self.assertEqual(m.run(['verify'],True,timeout,30,invoke,lambda:self.time,self.sleep,**controls),75)
  return starts
 def test_pause_grows_to_its_ceiling_and_never_past_the_deadline(self):
  starts=self.pending(21000)
  self.assertEqual(starts[:8],[0,30,75,142.5,243.75,395.625,623.4375,923.4375])
  self.assertEqual({b-a for a,b in zip(starts[7:],starts[8:-1])},{300})
  self.assertEqual((starts[-2],starts[-1],self.time),(20723.4375,20970,21000))
 def test_last_attempt_still_starts_within_one_interval_of_the_bound(self):
  # Attempts that take no time: a pause of minutes must not sleep through the last 30s of the bound.
  for timeout in [21000,3600,1000,400,95,61,60,31,30,1]:
   self.time=0;starts=self.pending(timeout)
   with self.subTest(timeout=timeout):
    self.assertGreaterEqual(starts[-1],timeout-30);self.assertLess(starts[-1],timeout);self.assertEqual(self.time,timeout)
    self.assertEqual(len(starts),len(set(starts)))
  # GitHub's request still wins over that last attempt, and is never cut short.
  for requests,expected in [([None]*6+[370],[623.4375,993.4375]),([None]*7+[60],[923.4375,983.4375]),([None]*7+[40],[923.4375,970])]:
   self.time=0;advice=list(requests);starts=[]
   def invoke(command,**kwargs):starts.append(self.time);return subprocess.CompletedProcess(command,75)
   with self.subTest(requests=requests):
    self.assertEqual(m.run(['verify'],True,1000,30,invoke,lambda:self.time,self.sleep,advice=lambda:advice.pop(0) if advice else None),75)
    self.assertEqual(starts[-2:],expected)
 def timed(self,duration,timeout=21000,advice=lambda:None,**controls):
  # Pending attempts that take `duration` seconds; one that outlasts the bound is cut there, as subprocess does.
  self.time=0;starts=[]
  def invoke(command,**kwargs):
   starts.append(self.time)
   if duration>=kwargs['timeout']:self.time+=kwargs['timeout'];raise subprocess.TimeoutExpired(command,kwargs['timeout'])
   self.time+=duration;return subprocess.CompletedProcess(command,75)
  return m.run(['verify'],True,timeout,30,invoke,lambda:self.time,self.sleep,advice=advice,**controls),starts
 def test_attempt_that_ends_inside_the_last_interval_is_followed_by_one_that_begins_there(self):
  # PR 97 review: with 11.8s attempts one began 38.76s before the end of the bound and ended
  # 26.96s before it. Sleeping out the rest left the last 30s without an attempt of their own.
  code,starts=self.timed(11.8)
  self.assertEqual(code,75);self.assertAlmostEqual(self.time,21000,places=6)
  self.assertAlmostEqual(starts[-2],20961.2375,places=6);self.assertAlmostEqual(starts[-1],20973.0375,places=6)
  for tenths in range(1,300):
   for timeout,ceiling in [(21000,300),(3600,300),(400,300),(21000,30)]:
    code,starts=self.timed(tenths/10,timeout,ceiling=ceiling)
    with self.subTest(duration=tenths/10,timeout=timeout,ceiling=ceiling):
     # Whatever an attempt takes, exactly one begins in the last 30s and it is the last; the bound may cut it (124).
     self.assertEqual([t for t in starts if timeout-t<=30],starts[-1:])
     self.assertIn(code,(75,124));self.assertAlmostEqual(self.time,timeout,places=6)
     if ceiling==300 and timeout==21000:
      self.assertLessEqual(len([t for t in starts if t<3600]),16)
      for hour in range(3600,21000,3600):self.assertLessEqual(len([t for t in starts if hour<=t<hour+3600]),12)
 def test_one_more_attempt_keeps_a_rate_limit_request_and_follows_only_an_earlier_attempt(self):
  # 11.75s attempts and a bound of 728.9375s: the seventh begins 35s before the end and ends 23.25s before it.
  early=[0,41.75,98.5,177.75,290.75,454.375,693.9375]
  for requested,code,more,end in [(None,75,[705.6875],728.9375),(0,75,[705.6875],728.9375),(10,75,[715.6875],728.9375),
                                  (20,124,[725.6875],728.9375),(23.25,75,[],705.6875),(600,75,[],705.6875)]:
   advice=[None]*6+[requested]
   with self.subTest(requested=requested):
    self.assertEqual(self.timed(11.75,728.9375,lambda:advice.pop(0) if advice else None),(code,early+more))
    self.assertEqual(self.time,end)
  # An attempt that begins inside the last 30s is the last one, however early it ends.
  for duration in [0.25,11.75,29.5]:
   with self.subTest(duration=duration):
    code,starts=self.timed(duration,1000)
    self.assertEqual((code,starts[-1],self.time),(75,970,1000))
  # An attempt still running when the bound ends is cut there; nothing follows it.
  self.assertEqual(self.timed(400,1000),(124,[0,430,875]));self.assertEqual(self.time,1000)
 def test_long_wait_spends_a_bounded_number_of_attempts(self):
  # The 6.1.0 candidate's gate repeated every 30s: about 111 attempts an hour, 6 API
  # reads each, while two such gates and a review burst emptied the shared budget.
  starts=self.pending(21000)
  self.assertEqual(len([t for t in starts if t<3600]),16)
  for hour in range(3600,21000,3600):
   self.assertLessEqual(len([t for t in starts if hour<=t<hour+3600]),12)
  self.assertEqual(len(starts),75)
  self.time=0;self.assertEqual(len(self.pending(21000,ceiling=30)),700)
 def test_rate_limit_request_lengthens_the_pause_but_never_shortens_it(self):
  for requested,expected in [(None,[0,30,75]),(0,[0,30,75]),(10,[0,30,75]),(200,[0,200,245]),(1800,[0,1800,1845])]:
   self.time=0;advice=[requested,None,None]
   starts=[]
   def invoke(command,**kwargs):starts.append(self.time);return subprocess.CompletedProcess(command,75 if len(starts)<3 else 0)
   with self.subTest(requested=requested):
    self.assertEqual(m.run(['verify'],True,7200,30,invoke,lambda:self.time,self.sleep,advice=lambda:advice.pop(0)),0)
    self.assertEqual(starts,expected)
 def test_rate_limit_request_past_the_deadline_fails_at_once_and_is_never_success(self):
  for requested in [60,61,3600,999999999]:
   self.time=0;self.codes=[75,0];self.calls=[]
   with self.subTest(requested=requested):
    self.assertEqual(m.run(['verify'],True,60,30,self.invoke,lambda:self.time,self.sleep,advice=lambda:requested),75)
    self.assertEqual((len(self.calls),self.time),(1,0))
  self.time=0;self.codes=[75,0];self.calls=[]
  self.assertEqual(m.run(['verify'],True,60,30,self.invoke,lambda:self.time,self.sleep,advice=lambda:59),0)
  self.assertEqual((len(self.calls),self.time),(2,59))
 def test_feature_off_and_final_results_never_read_a_rate_limit_request(self):
  def advice():raise AssertionError('only a pending result inside an enabled wait asks')
  for enabled,code in [(False,75),(False,1),(True,0),(True,1),(True,-15)]:
   self.codes=[code,0];self.calls=[]
   with self.subTest(enabled=enabled,code=code):
    self.assertEqual(m.run(['verify'],enabled,60,30,self.invoke,lambda:self.time,self.sleep,advice=advice),code)
    self.assertEqual(len(self.calls),1)
 def test_request_note_is_read_once_and_only_as_whole_seconds(self):
  import tempfile
  with tempfile.TemporaryDirectory() as directory:
   note=Path(directory)/'seconds'
   self.assertIsNone(m.asked(note))
   for text,expected in [('0',0),('1800',1800),('999999999',999999999),('',None),('-5',None),('1e3',None),('12.5',None),
                         ('1800\n',None),(' 30',None),('1234567890',None),('success',None),('0x10',None)]:
    note.write_text(text)
    with self.subTest(text=text):
     self.assertEqual(m.asked(note),expected);self.assertFalse(note.exists())
 def test_entrypoint_names_a_private_note_for_the_verifier_and_reads_it_back(self):
  import os
  from unittest import mock
  seen={}
  def run(command,enabled,advice):
   note=Path(os.environ[m.HINT]);seen.update(command=command,enabled=enabled,note=note,before=advice())
   note.write_text('1800');seen.update(after=advice(),again=advice())
   return 75
  for environment,enabled in [(dict(GITHUB_EVENT_NAME='pull_request'),True),
                              (dict(GITHUB_EVENT_NAME='pull_request',INNO_METADATA_WAIT='disabled'),False),
                              (dict(GITHUB_EVENT_NAME='push'),False)]:
   with mock.patch.dict(os.environ,environment,clear=True),mock.patch.object(m,'run',run), \
     mock.patch('sys.argv',['metadata_wait.py','--','python3','verify.py','--check','CI Required']), \
     self.subTest(environment=environment),self.assertRaises(SystemExit) as stopped:
    m.main()
   self.assertEqual(stopped.exception.code,75)
   self.assertEqual((seen['command'],seen['enabled']),(['python3','verify.py','--check','CI Required'],enabled))
   self.assertEqual((seen['before'],seen['after'],seen['again']),(None,1800,None))
   self.assertFalse(seen['note'].parent.exists())
 def test_real_verifier_child_can_only_lengthen_the_wait(self):
  import os
  import tempfile
  from unittest import mock
  # A real child process: rate limited once (it leaves 1 second), then successful.
  child=('import os,pathlib,sys\n'
         'note=pathlib.Path(os.environ["INNO_METADATA_WAIT_HINT"]);seen=note.with_name("seen")\n'
         'if seen.exists():sys.exit(0)\n'
         'seen.write_text("");note.write_text("1");sys.exit(75)\n')
  with tempfile.TemporaryDirectory() as directory:
   note=Path(directory)/'seconds';slept=[]
   with mock.patch.dict(os.environ,{m.HINT:str(note)}):
    self.assertEqual(m.run([sys.executable,'-c',child],True,30,0.001,ceiling=0.001,sleep=slept.append,advice=lambda:m.asked(note)),0)
   self.assertEqual(slept,[1]);self.assertFalse(note.exists())
 def test_real_verifier_rate_limit_reaches_the_wait_and_only_delays_the_exact_proof(self):
  import io,json,os,tempfile
  from unittest import mock
  proof_spec=importlib.util.spec_from_file_location('limit_fixtures',Path(__file__).with_name('test_verify_ci_metadata.py'))
  fixture=importlib.util.module_from_spec(proof_spec);proof_spec.loader.exec_module(fixture)
  gate=fixture.gate;transcript=fixture.Transcript();real=gate.prove
  self.assertEqual(m.HINT,gate.WAIT_HINT)
  # The real entry point, rate limited twice (GitHub names 120s, then a reset 1800s away), then the real proof.
  outcomes=[fixture.reply(403,{'retry-after':'120'},fixture.LIMITED),
            fixture.reply(403,{'x-ratelimit-remaining':'0','x-ratelimit-reset':str(fixture.RESET),'date':fixture.at(fixture.RESET-1800)}),None]
  def prove(api,event,env,check):
   outcome=outcomes.pop(0)
   if outcome is not None:raise outcome
   return real(transcript,transcript.event,transcript.env,check)
  with tempfile.TemporaryDirectory() as directory:
   note=Path(directory)/'seconds';event=Path(directory)/'event.json';event.write_text(json.dumps(transcript.event));codes=[];slept=[]
   def invoke(command,**kwargs):
    with mock.patch.dict(os.environ,{m.HINT:str(note),'GITHUB_EVENT_PATH':str(event),'GH_TOKEN':'test'}),mock.patch.object(gate,'prove',prove), \
      mock.patch('sys.argv',['verify-ci-metadata.py']),mock.patch('sys.stdout',new_callable=io.StringIO),mock.patch('sys.stderr',new_callable=io.StringIO):
     codes.append(gate.main())
    return subprocess.CompletedProcess(command,codes[-1])
   self.assertEqual(m.run(['unchanged-verifier'],True,21000,30,invoke,lambda:sum(slept),slept.append,advice=lambda:m.asked(note)),0)
  self.assertEqual((codes,slept,outcomes),([75,75,0],[120,1801],[]))
 def test_real_verifier_pending_then_success_uses_exact_proof(self):
  proof_spec=importlib.util.spec_from_file_location('proof_fixtures',Path(__file__).with_name('test_verify_ci_metadata.py'))
  fixture=importlib.util.module_from_spec(proof_spec);proof_spec.loader.exec_module(fixture)
  transcript=fixture.Transcript();transcript.run.update(status='in_progress',conclusion=None)
  proofs=[]
  def invoke(command,**kwargs):
   try:proofs.append(transcript.prove());code=0
   except fixture.gate.PendingValidation:code=75
   except ValueError:code=1
   return subprocess.CompletedProcess(command,code)
  def sleep(seconds):
   self.time+=seconds;transcript.run.update(status='completed',conclusion='success')
  self.assertEqual(m.run(['unchanged-verifier'],True,60,30,invoke,lambda:self.time,sleep),0)
  self.assertEqual(proofs,[dict(run=10,attempt=1,head=fixture.HEAD,base=fixture.BASE,source=fixture.SOURCE,check='CI Required')])
 def test_real_verifier_completed_failure_never_becomes_success(self):
  proof_spec=importlib.util.spec_from_file_location('failure_fixtures',Path(__file__).with_name('test_verify_ci_metadata.py'))
  fixture=importlib.util.module_from_spec(proof_spec);proof_spec.loader.exec_module(fixture)
  transcript=fixture.Transcript();transcript.run['conclusion']='failure'
  def invoke(command,**kwargs):
   try:transcript.prove();code=0
   except fixture.gate.PendingValidation:code=75
   except ValueError:code=1
   return subprocess.CompletedProcess(command,code)
  self.assertEqual(m.run(['unchanged-verifier'],True,60,30,invoke,lambda:self.time,self.sleep),1)
  self.assertEqual(self.time,0)
if __name__=='__main__':unittest.main()
