"""Revalidate native CI evidence for a metadata event; never synthesize a pass.

Only the latest real validation of this exact PR head, base, workflow definition
and validation-label set is accepted. All transport is read-only and bounded.
"""
import argparse
from datetime import datetime, timedelta, timezone
from email.utils import parsedate_to_datetime
import http.client
import json
import math
import os
from pathlib import Path
import re
import ssl
import sys
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote
from urllib.request import Request, build_opener, HTTPRedirectHandler

CONFIG = {'repository': 'InnoSquadCorp/InnoFlow', 'workflow': '.github/workflows/ci.yml', 'labels': ['release-validation', 'run-asan'], 'checks': ['CI Required', 'Build Documentation']}
FLAGS = ('release-validation', 'run-asan', 'concurrency-review')
FORMAT = (r'CI validation v2 pr:([1-9][0-9]*) head:([0-9a-f]{40}) '
          r'base:([0-9a-f]{40}) source:([0-9a-f]{40}) '
          r'release:(true|false) asan:(true|false) concurrency:(true|false)')
TITLE = re.compile(FORMAT)
METADATA_PREFIX = 'CI metadata-only v1 '
VERIFY_STEP = 'Verify prior validation for metadata'


class PendingValidation(ValueError):
    """Only a correctly bound native validation still running may be retried."""


# GitHub answered nothing about validation on these: a dropped connection,
# timeout or server-side failure. API answers and proof failures stay fatal.
# limit_wait() below reads a 429 first, for the time GitHub asks the caller to wait.
RETRYABLE_STATUS = {429, 500, 502, 503, 504}


def transient(error):
    if isinstance(error, HTTPError):
        return error.code in RETRYABLE_STATUS
    if isinstance(error, URLError) and isinstance(error.reason, ssl.SSLCertVerificationError):
        return False  # An untrusted certificate stays untrusted; waiting cannot fix it.
    return isinstance(error, (URLError, ConnectionError, TimeoutError, http.client.IncompleteRead))


# Every job token of the repository draws on one request budget. GitHub answers
# an exhausted primary or secondary rate limit with 403 or 429, marked by
# retry-after, an x-ratelimit-remaining of 0 or its own rate-limit message. That
# reply says nothing about validation, so it joins the bounded wait. A 403
# carrying none of those marks is a denied permission and stays fatal.
LIMIT_STATUS = {403, 429}
LIMIT_HEADERS = ('retry-after', 'x-ratelimit-limit', 'x-ratelimit-remaining', 'x-ratelimit-used',
                 'x-ratelimit-reset', 'x-ratelimit-resource')
# GitHub's rule for a rate-limit reply that names no time: wait at least a minute.
MINIMUM_LIMIT_WAIT = 60
# The waiting wrapper names a file here; the verifier leaves only a number of seconds in it.
WAIT_HINT = 'INNO_METADATA_WAIT_HINT'


def reply_headers(error):
    return error.headers if error.headers is not None else {}


def whole(value, default=None):
    return int(value) if isinstance(value, str) and re.fullmatch(r'\s*[0-9]{1,12}\s*', value) else default


def reply_text(error):
    """GitHub's own message in an HTTP error reply, read once and bounded."""
    # vars(): an HTTPError built without a body raises on unknown attribute lookups.
    cache = vars(error)
    if 'reply_text' not in cache:
        text = None
        try:
            body = error.fp.read(65537) if error.fp is not None else b''
            if 0 < len(body) <= 65536:
                parsed = json.loads(body)
                text = parsed.get('message') if isinstance(parsed, dict) else None
        except Exception:  # An unreadable body only removes evidence; the marks above still decide.
            pass
        text = ' '.join(text.split()) if isinstance(text, str) else ''
        cache['reply_text'] = ''.join(c if ' ' <= c <= '~' else '?' for c in text)[:200]
    return cache['reply_text']


def limit_wait(error, clock=time.time):
    """Seconds GitHub tells a rate-limited caller to stay away, or None for every other reply."""
    if not isinstance(error, HTTPError) or error.code not in LIMIT_STATUS:
        return None
    headers = reply_headers(error)
    waits = []
    if headers.get('retry-after') is not None:
        waits.append(whole(headers.get('retry-after'), MINIMUM_LIMIT_WAIT))
    if whole(headers.get('x-ratelimit-remaining')) == 0:
        reset = whole(headers.get('x-ratelimit-reset'))
        try:
            # The reply's own clock, so a skewed runner clock cannot shorten the wait.
            now = parsedate_to_datetime(headers.get('date')).timestamp()
        except (TypeError, ValueError):
            now = clock()
        waits.append(MINIMUM_LIMIT_WAIT if reset is None else max(reset - now, 0) + 1)
    if not waits and (error.code == 429 or 'rate limit' in reply_text(error).lower()):
        waits.append(MINIMUM_LIMIT_WAIT)
    return math.ceil(max(waits)) if waits else None


def describe(error):
    """The error with the rate-limit marks GitHub sent, so a logged 403 names its cause."""
    if not isinstance(error, HTTPError):
        return str(error)
    headers = reply_headers(error)
    marks = [f'{name}={value.strip()}' for name in LIMIT_HEADERS for value in [headers.get(name)]
             if isinstance(value, str) and re.fullmatch(r'\s*[\w .:,-]{1,40}\s*', value)]
    text = reply_text(error)
    detail = '; '.join(part for part in (', '.join(marks), 'GitHub: ' + text if text else '') if part)
    return str(error) + (f' [{detail}]' if detail else '')


def advise(seconds, env=None):
    """Tell the waiting wrapper how long GitHub asked us to stay away; never a verdict."""
    path = (os.environ if env is None else env).get(WAIT_HINT)
    if path:
        try:
            # The wrapper reads at most nine digits; a longer request is still longer than any wait.
            Path(path).write_text(str(min(seconds, 999_999_999)))
        except OSError:
            pass  # Without the hint the wrapper retries on its own schedule; the wait stays bounded.


def require(value, message):
    if not value:
        raise ValueError(message)


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        raise ValueError('unexpected GitHub API redirect')


class API:
    def __init__(self, repository, token):
        self.prefix = 'repos/' + repository + '/'
        self.token = token

    def get(self, route):
        require(route.startswith(self.prefix) and not any(c in route for c in '\r\n'), 'foreign API route')
        request = Request('https://api.github.com/' + route,
                          headers={'Authorization': 'Bearer ' + self.token,
                                   'Accept': 'application/vnd.github+json',
                                   'X-GitHub-Api-Version': '2022-11-28'})
        with build_opener(NoRedirect).open(request, timeout=30) as response:
            payload = response.read(8_000_001)
            # read(amt) returns a body cut short of Content-Length instead of
            # raising; http.client keeps the undelivered byte count in length.
            missing = getattr(response, 'length', None)
        require(len(payload) <= 8_000_000, 'oversized GitHub response')
        if missing:
            raise http.client.IncompleteRead(payload, missing)
        return json.loads(payload)

    def pages(self, route, key):
        result = []
        for page in range(1, 21):
            data = self.get(route + ('&' if '?' in route else '?') + f'per_page=100&page={page}')
            items = data[key]
            require(isinstance(items, list), 'malformed API page')
            result.extend(items)
            if len(items) < 100:
                require(len(result) == data['total_count'], 'incomplete API inventory')
                return result
        raise ValueError('excessive API pagination')


def flags(pr):
    labels = pr.get('labels')
    require(isinstance(labels, list) and all(isinstance(x, dict) and isinstance(x.get('name'), str) for x in labels),
            'missing validation labels')
    names = {x['name'].lower() for x in labels}
    return tuple(str(label in names and label in CONFIG['labels']).lower() for label in FLAGS)


def binding(pr):
    return (pr['number'], pr['head']['sha'], pr['base']['sha'], flags(pr))


def base_tip(api, route, ref):
    require(isinstance(ref, str) and bool(ref), 'missing base branch ref')
    data = api.get(route + 'git/ref/heads/' + quote(ref, safe=''))
    obj = data.get('object', {})
    require(data.get('ref') == 'refs/heads/' + ref and obj.get('type') == 'commit' and
            isinstance(obj.get('sha'), str) and re.fullmatch('[0-9a-f]{40}', obj['sha']),
            'invalid live base branch identity')
    return obj['sha']


def belongs_to_other_pr(run, number):
    # PR associations are native API data. Missing/malformed/ambiguous evidence
    # stays eligible so an unknown or manual failure cannot disappear.
    associated = run.get('pull_requests')
    return (run.get('event') == 'pull_request' and isinstance(associated, list) and bool(associated) and
            all(isinstance(pr, dict) and type(pr.get('number')) is int and pr['number'] > 0
                for pr in associated) and all(pr['number'] != number for pr in associated))


def prove(api, event, env, check_name='CI Required'):
    repo = CONFIG['repository']
    route = 'repos/' + repo + '/'
    require(env.get('GITHUB_REPOSITORY') == repo and env.get('GITHUB_EVENT_NAME') == 'pull_request',
            'metadata proof is PR-only in this repository')
    pr = event['pull_request']
    number, head, base, labels = binding(pr)
    require(type(number) is int and number > 0 and
            all(re.fullmatch('[0-9a-f]{40}', value) for value in (head, base)), 'invalid PR identity')
    require(env.get('GITHUB_REF') == f'refs/pull/{number}/merge', 'not the native PR merge ref')
    action = event.get('action')
    require((action == 'edited' and not event.get('changes', {}).get('base')) or
            (action in {'labeled', 'unlabeled'} and isinstance(event.get('label', {}).get('name'), str) and
             event['label']['name'] and event['label']['name'].lower() not in CONFIG['labels']),
            'validation-affecting events cannot reuse a metadata verdict')
    require(check_name in CONFIG['checks'], 'unknown required check')
    current = api.get(route + f'pulls/{number}')
    require(current.get('state') == 'open' and binding(current) == binding(pr), 'PR changed before validation')
    require(current['base']['repo']['full_name'] == repo, 'foreign base repository')
    base_ref = pr['base'].get('ref')
    require(current['base'].get('ref') == base_ref, 'PR base branch changed before validation')
    # GitHub may retain the PR's recorded base SHA after the target branch
    # advances. Keep that immutable event/title binding, but prove the actual
    # merge against the live target tip, never an arbitrary first parent.
    live_base = base_tip(api, route, base_ref)
    own_id = int(env['GITHUB_RUN_ID'])
    own = api.get(route + f'actions/runs/{own_id}')
    source = env['GITHUB_SHA']
    require(own.get('head_sha') == head and own.get('path') == CONFIG['workflow'] and
            own.get('event') == 'pull_request' and own.get('repository', {}).get('full_name') == repo,
            'current run is not bound to the PR')
    require(own.get('run_attempt') == int(env['GITHUB_RUN_ATTEMPT']), 'current attempt changed')
    workflow = own['workflow_id']
    require(current.get('merge_commit_sha') == source, 'checkout is not the current native PR merge')
    merge = api.get(route + 'git/commits/' + source)
    require(merge.get('sha') == source and [p['sha'] for p in merge.get('parents', [])] == [live_base, head],
            'checkout does not combine the current base and head')
    runs = api.pages(route + f'actions/workflows/{workflow}/runs?head_sha={head}', 'workflow_runs')
    validations = [r for r in runs if r.get('id') != own_id and
                   not str(r.get('display_title', '')).startswith(METADATA_PREFIX) and
                   not belongs_to_other_pr(r, number)]
    require(validations, 'no real validation exists for this head')
    require(all(type(r.get('run_number')) is int and r['run_number'] > 0 for r in validations), 'invalid run ordering')
    listed = max(validations, key=lambda r: r['run_number'])
    run = api.get(route + f"actions/runs/{listed['id']}")
    match = TITLE.fullmatch(run.get('display_title', ''))
    require(match is not None, 'latest validation lacks immutable PR binding')
    n, h, b, definition, *bound_labels = match.groups()
    require((int(n), h, b, tuple(bound_labels)) == binding(pr) and definition == source,
            'latest validation used a different head, base, workflow or label set')
    require(run.get('id') == listed['id'] and run.get('run_number') == listed['run_number'] and
            run.get('workflow_id') == workflow and run.get('path') == CONFIG['workflow'] and
            run.get('event') == 'pull_request' and run.get('head_sha') == head and
            run.get('repository', {}).get('full_name') == repo,
            'latest real validation identity mismatch')
    if run.get('status') in {'queued', 'in_progress', 'waiting', 'pending', 'requested'} and run.get('conclusion') is None:
        raise PendingValidation('latest bound native validation is still running')
    require(run.get('status') == 'completed' and run.get('conclusion') == 'success',
            'latest real validation has not succeeded')
    attempt = run['run_attempt']
    require(type(attempt) is int and attempt > 0, 'invalid validation attempt')
    jobs = api.pages(route + f"actions/runs/{run['id']}/attempts/{attempt}/jobs", 'jobs')
    require(jobs and all(j.get('status') == 'completed' and j.get('conclusion') in {'success', 'skipped'}
                        for j in jobs), 'validation contains failed or unfinished jobs')
    for name in {'CI Required', check_name}:
        selected = [j for j in jobs if j.get('name') == name]
        require(len(selected) == 1, 'missing or duplicate required validation job')
        job = selected[0]
        require(job.get('run_id') == run['id'] and job.get('run_attempt') == attempt and
                job.get('head_sha') == head and job.get('conclusion') == 'success', 'required job did not succeed')
        completed = datetime.fromisoformat(job['completed_at'].replace('Z', '+00:00'))
        require(completed.tzinfo is not None and
                timedelta(0) <= datetime.now(timezone.utc) - completed <= timedelta(hours=24),
                'source validation is older than 24 hours or has an invalid completion time')
        steps = job.get('steps', [])
        require(any(s.get('name') == VERIFY_STEP and s.get('conclusion') == 'skipped' for s in steps),
                'metadata verification cannot replace real validation')
        require(any(s.get('name', '').startswith('Require ') and s.get('conclusion') == 'success' for s in steps),
                'real required validation was skipped')
        prefix = 'https://api.github.com/' + route + 'check-runs/'
        url = job.get('check_run_url', '')
        require(url.startswith(prefix) and url[len(prefix):].isdigit(), 'foreign job/check association')
        check = api.get(route + 'check-runs/' + url[len(prefix):])
        require(check.get('name') == name and check.get('app', {}).get('id') == 15368 and
                check.get('check_suite', {}).get('id') == run['check_suite_id'] and
                check.get('head_sha') in {head, source} and check.get('status') == 'completed' and
                check.get('conclusion') == 'success' and check.get('details_url') ==
                f"https://github.com/{repo}/actions/runs/{run['id']}/job/{job['id']}", 'unverified native check')
    final = api.get(route + f"actions/runs/{run['id']}")
    require(all(final.get(k) == run.get(k) for k in ('id', 'run_number', 'run_attempt', 'head_sha', 'workflow_id',
                'path', 'event', 'display_title', 'status', 'conclusion', 'check_suite_id')), 'validation changed during proof')
    latest = api.pages(route + f'actions/workflows/{workflow}/runs?head_sha={head}', 'workflow_runs')
    require(not any(r.get('run_number', 0) > run['run_number'] and r.get('id') != own_id and
                    not str(r.get('display_title', '')).startswith(METADATA_PREFIX) and
                    not belongs_to_other_pr(r, number) for r in latest),
            'newer real validation appeared')
    final_pr = api.get(route + f'pulls/{number}')
    require(final_pr.get('state') == 'open' and binding(final_pr) == binding(pr), 'PR changed during proof')
    require(final_pr['base'].get('ref') == base_ref and final_pr['base']['repo']['full_name'] == repo and
            final_pr.get('merge_commit_sha') == source, 'PR merge or base branch changed during proof')
    require(base_tip(api, route, base_ref) == live_base, 'live base branch changed during proof')
    return dict(run=run['id'], attempt=attempt, head=head, base=base, source=source, check=check_name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', default='CI Required')
    args = parser.parse_args()
    try:
        event = json.loads(Path(os.environ['GITHUB_EVENT_PATH']).read_text())
        proof = prove(API(CONFIG['repository'], os.environ['GH_TOKEN']), event, os.environ, args.check)
        message = 'Revalidated exact PR validation: ' + json.dumps(proof, sort_keys=True)
        print(message)
        if os.environ.get('GITHUB_STEP_SUMMARY'):
            with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as stream:
                stream.write(message + '\n')
        return 0
    except PendingValidation as error:
        print('CI metadata waiting: ' + str(error), file=sys.stderr)
        return 75
    except Exception as error:
        wait = limit_wait(error)
        if wait is not None:
            # GitHub asks a rate-limited caller not to retry before this; the wrapper honors it.
            advise(wait)
            print(f'CI metadata waiting: GitHub API rate limit, no retry for {wait}s: {describe(error)}',
                  file=sys.stderr)
            return 75
        if transient(error):
            # Retry the unchanged verifier inside the same bounded wait.
            print(f'CI metadata waiting: transient GitHub API failure: {type(error).__name__}: {describe(error)}',
                  file=sys.stderr)
            return 75
        print('CI metadata gate rejected: ' + describe(error), file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
