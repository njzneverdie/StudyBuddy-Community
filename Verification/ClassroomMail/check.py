"""Exercise the dry run against the real Swift host in a private loopback room."""
import argparse
import http.client
import json
from pathlib import Path
import secrets
import selectors
import subprocess
import sys
import time
import uuid

import watch as observer


def read_line(pipe, timeout=10):
    with selectors.DefaultSelector() as selector:
        selector.register(pipe, selectors.EVENT_READ)
        if not selector.select(timeout):
            raise TimeoutError('Timed out waiting for a fixture event')
    line = pipe.readline()
    if not line:
        raise RuntimeError('Fixture exited early')
    return line.decode().strip()


for invalid in ['a@b.co,c@d.co', 'Name <a@b.co>', 'a@b.co\nBcc: other@example.test', '-e']:
    try:
        observer.email_argument(invalid)
    except argparse.ArgumentTypeError:
        continue
    raise AssertionError('Expected invalid address to be rejected')
assert observer.email_argument('study+test@example.test') == 'study+test@example.test'
a, b = str(uuid.uuid4()), str(uuid.uuid4())
def roster(ids, **extra):
    return {'seats': [{'id': identity, 'name': 'same name', 'isAway': False, **extra} for identity in ids]}
assert observer.active_ids(roster([a, b], bubble='first')) == observer.active_ids(roster([b, a], bubble='second'))
print('PASS one-address validation; seat order, duplicates of names, and message changes do not trigger notices')

host = subprocess.Popen([sys.argv[1]], stdout=subprocess.PIPE, bufsize=0)
watcher = None
try:
    port_text, code = read_line(host.stdout).split()
    port = int(port_text)
    def action(peer, command, seq):
        request = dict(peer, code=code, action=command, sequence=seq)
        conn = http.client.HTTPConnection('127.0.0.1', port, timeout=5)
        try:
            conn.request('POST', observer.RULES['path'], json.dumps(request), {'Content-Type': 'application/json'})
            response = conn.getresponse()
            data = json.load(response)
            assert response.status == 200 and not data.get('error')
            return data['seats']
        finally:
            conn.close()
    def peer():
        return {'name': 'fixture', 'memberID': str(uuid.uuid4()), 'credential': secrets.token_hex(32)}
    seated, friend = peer(), peer()
    assert len(action(seated, 'join', 1)) == 1
    watcher = subprocess.Popen([sys.executable, '-B', str(Path(__file__).with_name('watch.py')),
                                '--port', str(port), '--code', code, '--timeout', '20'], stdout=subprocess.PIPE, bufsize=0)
    def event():
        return json.loads(read_line(watcher.stdout))['event']
    assert event() == 'ready'
    action(seated, 'poll', 2)
    time.sleep(observer.RULES['displayRefreshSeconds'] + 0.3)
    action(friend, 'join', 1)
    assert event() == 'joined-or-back'
    action(friend, 'poll', 2)
    time.sleep(observer.RULES['displayRefreshSeconds'] + 0.3)
    action(friend, 'away', 3)
    assert event() == 'away-or-left'
    rest, _ = watcher.communicate(timeout=5)
    assert watcher.returncode == 0 and not rest
    assert len(action(friend, 'leave', 4)) == 1
    assert action(seated, 'leave', 3) == []
    print('PASS pre-existing audience and health polls remain quiet; exactly one join and one away; both test seats left; Mail never invoked')
finally:
    if watcher and watcher.poll() is None:
        watcher.terminate()
        watcher.wait(timeout=5)
    host.terminate()
    host.wait(timeout=5)
