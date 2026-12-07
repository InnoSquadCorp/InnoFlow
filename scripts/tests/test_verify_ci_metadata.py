"""Native proof positive controls, stale/failing evidence and race regressions."""
import copy
from datetime import datetime, timedelta, timezone
from email.utils import formatdate
import http.client
import importlib.util
import io
import json
import os
from pathlib import Path
import ssl
import tempfile
import unittest
from unittest import mock
import urllib.error

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('gate', ROOT / 'scripts/verify-ci-metadata.py')
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)
HEAD, BASE, SOURCE = 'a' * 40, 'b' * 40, 'c' * 40
REPO = gate.CONFIG['repository']


class Transcript:
    def __init__(self):
        self.pr = dict(number=45, state='open', labels=[], head=dict(sha=HEAD),
                       base=dict(ref='main', sha=BASE, repo=dict(full_name=REPO)), merge_commit_sha=SOURCE)
        self.event = dict(action='edited', pull_request=copy.deepcopy(self.pr), changes={})
        self.env = dict(GITHUB_REPOSITORY=REPO, GITHUB_EVENT_NAME='pull_request', GITHUB_REF='refs/pull/45/merge',
                        GITHUB_RUN_ID='20', GITHUB_RUN_ATTEMPT='1', GITHUB_SHA=SOURCE)
        self.run = dict(id=10, run_number=10, workflow_id=100, path=gate.CONFIG['workflow'], event='pull_request',
                        head_sha=HEAD, repository=dict(full_name=REPO), status='completed', conclusion='success',
                        run_attempt=1, check_suite_id=200,
                        display_title=f'CI validation v2 pr:45 head:{HEAD} base:{BASE} source:{SOURCE} release:false asan:false concurrency:false')
        self.own = {**self.run, 'id':20, 'run_number':20, 'status':'in_progress', 'conclusion':None,
                    'display_title':gate.METADATA_PREFIX+'current'}
        self.merge = dict(sha=SOURCE, parents=[dict(sha=BASE),dict(sha=HEAD)])
        self.base_ref = dict(ref='refs/heads/main', object=dict(type='commit', sha=BASE))
        self.base_reads, self.base_race = 0, None
        self.runs = [self.run,self.own]
        self.jobs,self.checks = [],{}
        for i,name in enumerate(gate.CONFIG['checks']):
            job = dict(id=300+i, name=name, run_id=10, run_attempt=1, head_sha=HEAD, status='completed', conclusion='success',
                       completed_at=(datetime.now(timezone.utc)-timedelta(hours=1)).isoformat(),
                       steps=[dict(name='Require all planned results',conclusion='success'),dict(name=gate.VERIFY_STEP,conclusion='skipped')],
                       check_run_url=f'https://api.github.com/repos/{REPO}/check-runs/{400+i}')
            self.jobs.append(job)
            self.checks[400+i] = dict(name=name,app=dict(id=15368),check_suite=dict(id=200),head_sha=HEAD,
                                      status='completed',conclusion='success',details_url=f'https://github.com/{REPO}/actions/runs/10/job/{300+i}')
        self.reads,self.pages_read=0,0
        self.run_race,self.pr_race,self.list_race=None,None,None

    def get(self,path):
        if path == f'repos/{REPO}/git/ref/heads/main':
            self.base_reads+=1
            result=copy.deepcopy(self.base_ref)
            if self.base_reads==2 and self.base_race:self.base_race(result)
            return result
        if path.endswith('pulls/45'):
            self.reads+=1
            result=copy.deepcopy(self.pr)
            if self.reads==2 and self.pr_race:self.pr_race(result)
            return result
        if path.endswith('actions/runs/20'):return copy.deepcopy(self.own)
        if path.endswith('actions/runs/10'):
            result=copy.deepcopy(self.run)
            if self.reads==1 and getattr(self,'run_read',False) and self.run_race:self.run_race(result)
            self.run_read=True
            return result
        if '/git/commits/' in path:return copy.deepcopy(self.merge)
        if '/check-runs/' in path:return copy.deepcopy(self.checks[int(path.rsplit('/',1)[1])])
        if '/actions/runs/' in path:
            return copy.deepcopy(next(r for r in self.runs if r['id']==int(path.rsplit('/',1)[1])))
        raise AssertionError(path)

    def pages(self,path,key):
        if key=='workflow_runs':
            assert 'event=' not in path, 'newer manual validation must not be hidden by an event filter'
            self.pages_read+=1
            result=copy.deepcopy(self.runs)
            if self.pages_read==2 and self.list_race:self.list_race(result)
            return result
        if key=='jobs':return copy.deepcopy(self.jobs)
        raise AssertionError(path)

    def prove(self):
        return gate.prove(self,self.event,self.env)


class MetadataGateTests(unittest.TestCase):
    def test_current_success_is_read_only_and_bound(self):
        t=Transcript();proof=t.prove()
        self.assertEqual(proof,dict(run=10,attempt=1,head=HEAD,base=BASE,source=SOURCE,check='CI Required'))
        for name in gate.CONFIG['checks']:
            t=Transcript();self.assertEqual(gate.prove(t,t.event,t.env,name)['check'],name)

    def test_recorded_base_can_lag_live_tip_with_exact_native_validation(self):
        # PR #63 kept its original base SHA after main advanced, while both
        # native validation and the metadata event used the new merge commit.
        for name in gate.CONFIG['checks']:
            t=Transcript()
            live_base='d'*40
            t.base_ref['object']['sha']=live_base
            t.merge['parents'][0]['sha']=live_base
            proof=gate.prove(t,t.event,t.env,name)
            self.assertEqual(proof['base'],BASE)
            self.assertEqual(proof['source'],SOURCE)
            self.assertEqual(proof['check'],name)
            self.assertEqual(t.base_reads,2)

    def test_live_base_does_not_admit_wrong_or_incomplete_merge_parents(self):
        for parents in [[],[BASE],[HEAD,BASE],['d'*40,HEAD],[BASE,'d'*40],[BASE,HEAD,'d'*40]]:
            t=Transcript();t.merge['parents']=[dict(sha=sha) for sha in parents]
            with self.subTest(parents=parents),self.assertRaises(ValueError):t.prove()
        # Matching the recorded base is insufficient after the live tip moved.
        t=Transcript();t.base_ref['object']['sha']='d'*40
        with self.assertRaises(ValueError):t.prove()

    def test_live_base_does_not_reuse_validation_of_an_older_merge_source(self):
        t=Transcript()
        t.base_ref['object']['sha']='d'*40
        t.merge['parents'][0]['sha']='d'*40
        t.run['display_title']=t.run['display_title'].replace(SOURCE,'e'*40)
        with self.assertRaisesRegex(ValueError,'different head, base, workflow or label set'):t.prove()

    def test_base_ref_and_native_merge_identity_are_required(self):
        mutations=[lambda t:t.pr['base'].update(ref='develop'),
                   lambda t:t.pr.update(merge_commit_sha='d'*40),
                   lambda t:t.pr.update(merge_commit_sha=None),
                   lambda t:t.base_ref.update(ref='refs/heads/develop'),
                   lambda t:t.base_ref['object'].update(type='tag'),
                   lambda t:t.base_ref['object'].update(sha='invalid')]
        for mutate in mutations:
            t=Transcript();mutate(t)
            with self.subTest(mutate=mutate),self.assertRaises(ValueError):t.prove()

    def test_live_base_retarget_and_native_merge_races_reject(self):
        mutations=[lambda t:setattr(t,'base_race',lambda r:r['object'].update(sha='d'*40)),
                   lambda t:setattr(t,'pr_race',lambda p:p['base'].update(ref='develop')),
                   lambda t:setattr(t,'pr_race',lambda p:p['base']['repo'].update(full_name='foreign/repo')),
                   lambda t:setattr(t,'pr_race',lambda p:p.update(merge_commit_sha='d'*40))]
        for mutate in mutations:
            t=Transcript();mutate(t)
            with self.subTest(mutate=mutate),self.assertRaises(ValueError):t.prove()

    def test_failed_pending_cancelled_or_missing_validation_cannot_turn_green(self):
        for state,result in [('completed','failure'),('completed','cancelled'),('in_progress',None),('queued',None),('completed','skipped')]:
            t=Transcript();t.run.update(status=state,conclusion=result)
            with self.subTest(state=state,result=result),self.assertRaises(ValueError):t.prove()
        t=Transcript();t.runs=[t.own]
        with self.assertRaises(ValueError):t.prove()

    def test_newest_real_failure_is_not_hidden_by_older_success_or_metadata(self):
        t=Transcript();t.runs.append({**t.run,'id':9,'run_number':9,'conclusion':'success'});t.run['conclusion']='failure'
        t.runs.append({**t.own,'id':19,'run_number':19,'status':'completed','conclusion':'success'})
        with self.assertRaises(ValueError):t.prove()

    def test_head_base_label_workflow_and_native_check_mismatches_reject(self):
        mutations=[lambda t:t.env.update(GITHUB_EVENT_NAME='workflow_dispatch'),
                   lambda t:t.env.update(GITHUB_REPOSITORY='foreign/repo'),
                   lambda t:t.env.update(GITHUB_REF='refs/heads/main'),
                   lambda t:t.pr['head'].update(sha='d'*40),lambda t:t.pr['base'].update(sha='d'*40),
                   lambda t:t.pr.update(labels=[dict(name='release-validation')]),lambda t:t.pr.update(state='closed'),
                   lambda t:t.run.update(display_title=t.run['display_title'].replace(BASE,'d'*40)),
                   lambda t:t.run.update(display_title=t.run['display_title'].replace('release:false','release:true')),
                   lambda t:t.run.update(display_title=t.run['display_title'].replace(SOURCE,'d'*40)),
                   lambda t:t.run.update(workflow_id=999),lambda t:t.run.update(event='push'),
                   lambda t:t.run.update(event='workflow_dispatch'),
                   lambda t:t.merge['parents'].reverse(),lambda t:t.jobs.clear(),
                   lambda t:t.jobs.append(copy.deepcopy(t.jobs[0])),lambda t:t.jobs[0].update(conclusion='skipped'),
                   lambda t:t.jobs[0]['steps'][0].update(conclusion='skipped'),
                   lambda t:t.jobs[0]['steps'][1].update(conclusion='success'),
                   lambda t:t.jobs[0].update(check_run_url='https://example.invalid/400'),
                   lambda t:t.checks[400]['app'].update(id=999),lambda t:t.checks[400].update(head_sha='d'*40),
                   lambda t:t.checks[400]['check_suite'].update(id=999),lambda t:t.checks[400].update(conclusion='failure')]
        for index,mutate in enumerate(mutations):
            t=Transcript();mutate(t)
            with self.subTest(index=index),self.assertRaises(ValueError):t.prove()

    def test_rerun_new_validation_and_pr_races_reject(self):
        mutations=[lambda t:setattr(t,'run_race',lambda r:r.update(run_attempt=2)),
                   lambda t:setattr(t,'pr_race',lambda p:p['base'].update(sha='d'*40)),
                   lambda t:setattr(t,'list_race',lambda runs:runs.append({**t.run,'id':21,'run_number':21}))]
        for mutate in mutations:
            t=Transcript();mutate(t)
            with self.assertRaises(ValueError):t.prove()

    def test_only_unrelated_labels_and_description_edits_can_revalidate(self):
        for action in ['opened','synchronize','reopened','closed']:
            t=Transcript();t.event['action']=action
            with self.assertRaises(ValueError):t.prove()
        t=Transcript();t.event['changes']={'base':{'ref':{'from':'develop'}}}
        with self.assertRaises(ValueError):t.prove()
        for label in gate.CONFIG['labels']:
            for action in ['labeled','unlabeled']:
                t=Transcript();t.event.update(action=action,label=dict(name=label.upper()))
                with self.assertRaises(ValueError):t.prove()
        for action in ['labeled','unlabeled']:
            t=Transcript();t.event.update(action=action,label=dict(name='documentation'))
            self.assertEqual(t.prove()['run'],10)

    def test_stale_future_and_unzoned_completion_cannot_refresh_required_ci(self):
        for delta in [timedelta(hours=-25), timedelta(hours=1)]:
            t=Transcript();t.jobs[0]['completed_at']=(datetime.now(timezone.utc)+delta).isoformat()
            with self.subTest(delta=delta),self.assertRaises(ValueError):t.prove()
        t=Transcript();t.jobs[0]['completed_at']='2026-10-03T01:00:00'
        with self.assertRaises(ValueError):t.prove()

    def test_shared_head_is_scoped_to_verified_pr_associations(self):
        t=Transcript()
        other={**t.run, 'id':21, 'run_number':21, 'pull_requests':[dict(number=46)],
               'display_title':t.run['display_title'].replace('pr:45 ', 'pr:46 ')}
        t.runs.append(other)
        self.assertEqual(t.prove()['run'],10)
        t=Transcript();t.list_race=lambda runs:runs.append(other)
        self.assertEqual(t.prove()['run'],10)
        for associations in [None,[],[dict(number=45),dict(number=46)],[dict(number='46')]]:
            t=Transcript();t.runs.append({**other,'pull_requests':associations})
            with self.subTest(associations=associations),self.assertRaises(ValueError):t.prove()


class EntrypointTransportTests(unittest.TestCase):
    """A dropped API reply proves nothing, so only it joins the bounded wait."""

    def main(self,outcome):
        with tempfile.TemporaryDirectory() as temp:
            event=Path(temp)/'event.json';event.write_text(json.dumps(Transcript().event))
            with mock.patch.dict(os.environ,dict(GITHUB_EVENT_PATH=str(event),GH_TOKEN='test'),clear=True), \
                    mock.patch.object(gate,'prove',side_effect=outcome),mock.patch('sys.argv',['verify-ci-metadata.py']), \
                    mock.patch('sys.stdout',new_callable=io.StringIO), \
                    mock.patch('sys.stderr',new_callable=io.StringIO) as stderr:
                return gate.main(),stderr.getvalue()

    def test_dropped_connections_and_server_failures_wait_but_api_answers_reject(self):
        def reply(code):return urllib.error.HTTPError('https://api.github.com/repos/x',code,'reply',{},None)
        # PR #71 metadata run #504 failed after 409 waits on the first error.
        waits=[http.client.RemoteDisconnected('Remote end closed connection without response'),
               ConnectionResetError(104,'Connection reset by peer'),TimeoutError('The read operation timed out'),
               urllib.error.URLError(OSError('Temporary failure in name resolution')),http.client.IncompleteRead(b'{'),
               urllib.error.URLError(ssl.SSLEOFError(8,'EOF occurred in violation of protocol')),
               *map(reply,(429,500,502,503,504)),gate.PendingValidation('latest bound native validation is still running')]
        for error in waits:
            status,stderr=self.main(error)
            with self.subTest(error=repr(error)):
                self.assertEqual(status,75);self.assertIn('CI metadata waiting',stderr)
        rejects=[*map(reply,(401,403,404,422)),ValueError('latest real validation has not succeeded'),
                 urllib.error.URLError(ssl.SSLCertVerificationError(1,'[SSL: CERTIFICATE_VERIFY_FAILED] certificate verify failed')),
                 KeyError('pull_request'),json.JSONDecodeError('Expecting value','',0)]
        for error in rejects:
            status,stderr=self.main(error)
            with self.subTest(error=repr(error)):
                self.assertEqual(status,1);self.assertIn('CI metadata gate rejected',stderr)
        self.assertEqual(self.main(lambda *args:dict(run=10))[0],0)


RESET=1796564547
LIMITED='You have exceeded a secondary rate limit. Please wait a few minutes before you try again.'
DENIED='Resource not accessible by integration'


def reply(code,headers=None,message=None,body=None):
    """An HTTP error reply as urllib raises it: status, headers and GitHub's JSON error body."""
    if body is None and message is not None:body=json.dumps(dict(message=message,status=str(code))).encode()
    return urllib.error.HTTPError('https://api.github.com/repos/'+REPO+'/pulls/45',code,'Forbidden',
                                  dict(headers or {}),None if body is None else io.BytesIO(body))


def at(seconds):return formatdate(seconds,usegmt=True)


class RateLimitTests(unittest.TestCase):
    """An exhausted request budget joins the bounded wait; every other 403 still rejects at once.

    On 2026-12-06 13:42Z every job token of the repository got 403 at once. The gates
    of PR 92 and PR 94 failed on the first such reply, and their logs kept neither the
    headers nor the body that tell an exhausted budget from a denied permission.
    """

    def main(self,outcome,hint=True):
        with tempfile.TemporaryDirectory() as temp:
            event=Path(temp)/'event.json';event.write_text(json.dumps(Transcript().event))
            note=Path(temp)/'seconds'
            environment=dict(GITHUB_EVENT_PATH=str(event),GH_TOKEN='test')
            if hint:environment[gate.WAIT_HINT]=str(note)
            with mock.patch.dict(os.environ,environment,clear=True), \
                    mock.patch.object(gate,'prove',side_effect=outcome),mock.patch('sys.argv',['verify-ci-metadata.py']), \
                    mock.patch('sys.stdout',new_callable=io.StringIO), \
                    mock.patch('sys.stderr',new_callable=io.StringIO) as stderr:
                status=gate.main()
            return status,stderr.getvalue(),note.read_text() if note.exists() else None

    def limits(self):
        exhausted={'x-ratelimit-limit':'1000','x-ratelimit-remaining':'0','x-ratelimit-used':'1000',
                   'x-ratelimit-reset':str(RESET),'x-ratelimit-resource':'core'}
        return [  # (reply, seconds GitHub asks the caller to stay away)
            (lambda:reply(403,{**exhausted,'date':at(RESET-1800)},'API rate limit exceeded for installation ID 1.'),1801),
            (lambda:reply(429,{**exhausted,'date':at(RESET-1800)}),1801),
            (lambda:reply(403,{**exhausted,'date':at(RESET+30)}),1),
            (lambda:reply(403,{'x-ratelimit-remaining':'0'}),60),
            (lambda:reply(403,{'retry-after':'120'},LIMITED),120),
            (lambda:reply(403,{'retry-after':'120',**exhausted,'date':at(RESET-30)}),120),
            (lambda:reply(403,{'retry-after':'5',**exhausted,'date':at(RESET-900)}),901),
            (lambda:reply(403,{'retry-after':'Wed, 21 Oct 2026 07:28:00 GMT'}),60),
            (lambda:reply(403,{'x-ratelimit-remaining':'4999'},LIMITED),60),
            (lambda:reply(403,{},'API rate limit exceeded for installation ID 1.'),60),
            (lambda:reply(429),60),(lambda:reply(429,{'x-ratelimit-remaining':'12'},'Too Many Requests'),60)]

    def denials(self):
        marked={'retry-after':'60','x-ratelimit-remaining':'0','x-ratelimit-reset':str(RESET)}
        return [lambda:reply(403),lambda:reply(403,{},DENIED),
                lambda:reply(403,{'x-ratelimit-limit':'1000','x-ratelimit-remaining':'431','x-ratelimit-reset':str(RESET)},DENIED),
                lambda:reply(403,{'x-ratelimit-remaining':'1'}),lambda:reply(403,{'x-ratelimit-remaining':'none'}),
                lambda:reply(403,{'x-ratelimit-remaining':''}),lambda:reply(403,{'x-ratelimit-reset':str(RESET)}),
                lambda:reply(403,{},body=b'rate limit'),lambda:reply(403,{},body=b'["rate limit"]'),
                lambda:reply(403,{},body=json.dumps(dict(message=['rate limit'])).encode()),
                lambda:reply(403,{},body=b'{"message": "rate limit"'+b' '*70000+b'}'),
                # Only 403 and 429 are GitHub's rate-limit statuses, whatever else a reply carries.
                *[lambda code=code:reply(code,marked,LIMITED) for code in (400,401,404,409,422)]]

    def test_rate_limit_replies_wait_exactly_as_long_as_github_asks(self):
        for make,seconds in self.limits():
            error=make()
            with self.subTest(code=error.code,headers=dict(error.headers)):
                self.assertEqual(gate.limit_wait(error,clock=lambda:RESET+10**6),seconds)
                status,stderr,note=self.main(make())
                self.assertEqual((status,note),(75,str(seconds)))
                self.assertIn(f'CI metadata waiting: GitHub API rate limit, no retry for {seconds}s',stderr)
                self.assertNotIn('rejected',stderr)

    def test_every_other_403_and_every_other_status_still_rejects_at_once(self):
        for make in self.denials():
            error=make()
            with self.subTest(code=error.code,headers=dict(error.headers)):
                self.assertIsNone(gate.limit_wait(error))
                status,stderr,note=self.main(make())
                self.assertEqual((status,note),(1,None))
                self.assertIn('CI metadata gate rejected: HTTP Error %d: Forbidden'%error.code,stderr)
                self.assertNotIn('waiting',stderr)
        for other in [ValueError('rate limit'),KeyError('x-ratelimit-remaining'),TimeoutError('rate limit'),
                      urllib.error.URLError('rate limit')]:
            self.assertIsNone(gate.limit_wait(other))

    def test_reply_without_a_date_measures_the_reset_against_the_local_clock(self):
        headers={'x-ratelimit-remaining':'0','x-ratelimit-reset':str(RESET)}
        for date in [None,'yesterday','']:
            marks=dict(headers) if date is None else {**headers,'date':date}
            with self.subTest(date=date):
                self.assertEqual(gate.limit_wait(reply(403,marks),clock=lambda:RESET-10.5),12)
        self.assertEqual(gate.limit_wait(reply(403,{**headers,'date':at(RESET-300)}),clock=lambda:RESET-10),301)

    def test_rejections_and_waits_name_the_marks_github_sent(self):
        status,stderr,_=self.main(reply(403,{'x-ratelimit-limit':'1000','x-ratelimit-remaining':'431',
                                             'x-ratelimit-resource':'core','x-github-request-id':'ABCD'},DENIED))
        self.assertEqual(status,1)
        self.assertIn('[x-ratelimit-limit=1000, x-ratelimit-remaining=431, x-ratelimit-resource=core; '
                      'GitHub: Resource not accessible by integration]',stderr)
        self.assertNotIn('ABCD',stderr)
        status,stderr,_=self.main(reply(403,{'x-ratelimit-remaining':'0','x-ratelimit-reset':str(RESET),'date':at(RESET-5)},
                                        'API rate limit exceeded for installation ID 1.'))
        self.assertIn(f'[x-ratelimit-remaining=0, x-ratelimit-reset={RESET}; '
                      'GitHub: API rate limit exceeded for installation ID 1.]',stderr)
        # GitHub's text is evidence only: one bounded printable line, never a new log line.
        hostile='::error::x\n::set-output name=ready::true\r'+chr(0x2028)+chr(27)+'[31m'+chr(0xe9)+'y'*500
        status,stderr,_=self.main(reply(403,{'x-ratelimit-remaining':'7\n::warning::z'},hostile))
        self.assertEqual((status,stderr.count('\n')),(1,1))
        self.assertNotIn('x-ratelimit-remaining=',stderr)
        shown='::error::x ::set-output name=ready::true ?[31m?'
        self.assertIn('[GitHub: '+shown+'y'*(200-len(shown))+']\n',stderr)
        self.assertLess(len(stderr),300)

    def test_wait_hint_is_written_only_for_a_rate_limit_and_is_never_required(self):
        limited=lambda:reply(403,{'retry-after':'90'})
        self.assertEqual(self.main(limited(),hint=False),(75,mock.ANY,None))
        with tempfile.TemporaryDirectory() as temp:
            gate.advise(90,{gate.WAIT_HINT:str(Path(temp)/'missing'/'seconds')})
            gate.advise(90,{})
            self.assertEqual(os.listdir(temp),[])
        # An absurd request still reaches the wrapper in the form it reads, and so still ends the wait.
        for headers in [{'retry-after':'999999999999'},
                        {'x-ratelimit-remaining':'0','x-ratelimit-reset':'999999999999','date':at(RESET)}]:
            status,stderr,note=self.main(reply(403,headers))
            self.assertEqual((status,note),(75,'999999999'))
            self.assertRegex(note,'^[0-9]{1,9}$')
        for outcome in [gate.PendingValidation('latest bound native validation is still running'),
                        ConnectionResetError(104,'Connection reset by peer'),reply(502),
                        ValueError('latest real validation has not succeeded'),lambda *args:dict(run=10)]:
            with self.subTest(outcome=repr(outcome)):
                self.assertIsNone(self.main(outcome)[2])

    def test_real_reply_parsing_reads_headers_in_any_case_and_the_error_body(self):
        def get(raw):
            response=http.client.HTTPResponse(Socket(raw));response.begin()
            error=urllib.error.HTTPError('https://api.github.com/repos/'+REPO+'/pulls/45',response.status,
                                         response.reason,response.headers,response)
            opener=mock.Mock();opener.open.side_effect=error
            with mock.patch.object(gate,'build_opener',return_value=opener),self.assertRaises(urllib.error.HTTPError) as caught:
                gate.API(REPO,'test').get(f'repos/{REPO}/pulls/45')
            return caught.exception
        body=json.dumps(dict(message='API rate limit exceeded for installation ID 1.')).encode()
        limited=get(b'HTTP/1.1 403 Forbidden\r\nDate: %s\r\nX-RateLimit-Limit: 1000\r\nX-RateLimit-Remaining: 0\r\n'
                    b'X-RateLimit-Reset: %d\r\nContent-Length: %d\r\n\r\n%s'%(at(RESET-600).encode(),RESET,len(body),body))
        self.assertEqual(gate.limit_wait(limited,clock=lambda:0),601)
        self.assertIn(f'x-ratelimit-limit=1000, x-ratelimit-remaining=0, x-ratelimit-reset={RESET}; GitHub: API rate limit',
                      gate.describe(limited))
        body=json.dumps(dict(message=LIMITED)).encode()
        secondary=get(b'HTTP/1.1 403 Forbidden\r\nRetry-After: 60\r\nX-RateLimit-Remaining: 4000\r\n'
                      b'Content-Length: %d\r\n\r\n%s'%(len(body),body))
        self.assertEqual(gate.limit_wait(secondary),60)
        unmarked=get(b'HTTP/1.1 403 Forbidden\r\nX-RateLimit-Remaining: 4000\r\nContent-Length: %d\r\n\r\n%s'%(len(body),body))
        self.assertEqual(gate.limit_wait(unmarked),60)
        body=json.dumps(dict(message=DENIED)).encode()
        denied=get(b'HTTP/1.1 403 Forbidden\r\nX-RateLimit-Remaining: 4000\r\nContent-Length: %d\r\n\r\n%s'%(len(body),body))
        self.assertIsNone(gate.limit_wait(denied))
        self.assertIn('x-ratelimit-remaining=4000; GitHub: '+DENIED,gate.describe(denied))
        # A body cut short of its length or never sent only removes the message.
        cut=get(b'HTTP/1.1 403 Forbidden\r\nX-RateLimit-Remaining: 4000\r\nContent-Length: 500\r\n\r\n{"message": "API rate lim')
        self.assertIsNone(gate.limit_wait(cut))
        self.assertTrue(gate.describe(cut).endswith('[x-ratelimit-remaining=4000]'))

    def test_one_pending_verification_reads_six_api_objects(self):
        # The cost the wait repeats: 6 reads an attempt. At the 300s ceiling of
        # metadata_wait.py that is at most 72 requests an hour for one waiting gate.
        class Counted(Transcript):
            calls=0
            def get(self,path):
                self.calls+=1;return super().get(path)
            def pages(self,path,key):
                self.calls+=1;return super().pages(path,key)
        t=Counted();t.run.update(status='in_progress',conclusion=None)
        with self.assertRaises(gate.PendingValidation):t.prove()
        self.assertEqual(t.calls,6)


class Socket:
    """Raw HTTP bytes ending where the connection closed; real http.client parsing, no network."""
    def __init__(self,raw):self.raw=raw
    def makefile(self,*args,**kwargs):return io.BytesIO(self.raw)


class ResponseBodyTests(unittest.TestCase):
    """A body cut short of its declared length is a dropped transfer, not malformed JSON."""

    def get(self,raw):
        response=http.client.HTTPResponse(Socket(raw));response.begin()
        opener=mock.Mock();opener.open.return_value=response
        with mock.patch.object(gate,'build_opener',return_value=opener):
            return gate.API(REPO,'test').get(f'repos/{REPO}/pulls/45')

    def test_short_bodies_join_the_wait_and_complete_or_oversized_ones_do_not(self):
        body=b'{"number": 45}'
        self.assertEqual(self.get(b'HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n%s'%(len(body),body)),dict(number=45))
        self.assertEqual(self.get(b'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\ne\r\n%s\r\n0\r\n\r\n'%body),
                         dict(number=45))
        for raw in [b'HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n{"number": 4',
                    b'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n64\r\n{"number": 4']:
            with self.subTest(raw=raw[:40]),self.assertRaises(http.client.IncompleteRead) as caught:
                self.get(raw)
            self.assertTrue(gate.transient(caught.exception))
        oversized=b'HTTP/1.1 200 OK\r\nContent-Length: 9000000\r\n\r\n'+b' '*8_000_001
        with self.assertRaisesRegex(ValueError,'oversized'):self.get(oversized)
