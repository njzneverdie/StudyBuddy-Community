#!/usr/bin/env python3
"""Start, check, or revoke a private StudyBuddy family photo invitation on macOS."""

import argparse
from contextlib import contextmanager
from datetime import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import secrets
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
from urllib import error, request

from receiver import Inbox, Server, atomic_text, private_dir


SOURCE = Path(__file__).resolve().parent
BASE = Path.home() / 'Library/Application Support/StudyBuddy/FamilyInbox'
RUNTIME = BASE / 'runtime'
STATE = BASE / 'state'
CARD = BASE / '給家人的邀請.txt'
LABEL = 'org.studybuddycommunity.StudyBuddy.FamilyInbox'
DOMAIN = 'gui/' + str(os.getuid())
JOB = DOMAIN + '/' + LABEL
PLIST = BASE / (LABEL + '.plist')
CONFIG = json.loads((SOURCE / 'config.json').read_text())
REGISTERED = re.compile(r'https://[a-z0-9-]+\.trycloudflare\.com\b')


class NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def reachable(url, expected_page):
    # Confirm the expected page via public TLS before publishing its invitation.
    try:
        with request.build_opener(NoRedirect()).open(url + '/', timeout=5) as response:
            return response.read(len(expected_page) + 1) == expected_page
    except error.URLError as exc:
        if not isinstance(exc.reason, socket.gaierror):
            return False
    except (OSError, ValueError):
        return False
    # Some local resolvers retain NXDOMAIN for a newly registered Quick Tunnel.
    # Retry only this public hostname via the relay provider's DNS over HTTPS.
    check = subprocess.run(['/usr/bin/curl', '--disable', '--silent', '--fail', '--max-time', '6',
                            '--proto', '=https', '--max-filesize', str(len(expected_page)),
                            '--doh-url', 'https://cloudflare-dns.com/dns-query', url + '/'],
                           capture_output=True)
    return check.returncode == 0 and check.stdout == expected_page


def service_loaded():
    return subprocess.run(['launchctl', 'print', JOB], capture_output=True).returncode == 0


@contextmanager
def issuing():
    with (BASE / 'issuance.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def clear_invitation():
    (STATE / 'invite.json').unlink(missing_ok=True)
    CARD.unlink(missing_ok=True)
    (BASE / 'online.json').unlink(missing_ok=True)


def revoke():
    with issuing():
        clear_invitation()
    if service_loaded():
        subprocess.run(['launchctl', 'bootout', JOB], check=True)
    with (BASE / 'service.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
    # Also cover a service which was starting while the stop command ran.
    with issuing():
        clear_invitation()


def current():
    try:
        link = CARD.read_text().splitlines()[0]
        host, token = link.split('/#')
        invitation = json.loads((STATE / 'invite.json').read_text())
        if (REGISTERED.fullmatch(host) and invitation['expiresAt'] > time.time()
                and hashlib.sha256(token.encode()).hexdigest() == invitation['tokenHash']):
            return host, invitation
    except (OSError, IndexError, KeyError, ValueError):
        pass
    return None


def issue(host, recipient, expires):
    token = secrets.token_urlsafe(32)
    invite = {key: CONFIG[key] for key in ('maxPhotoBytes', 'maxTotalBytes', 'maxPhotos', 'maxInboxBytes')}
    invite.update(recipient=recipient, expiresAt=expires, tokenHash=hashlib.sha256(token.encode()).hexdigest())
    when = datetime.fromtimestamp(expires).astimezone().strftime('%Y-%m-%d %H:%M %Z')
    card = (host + '/#' + token + '\n\n' + recipient + ' 邀請你分享照片。\n'
            '打開上方連結，核對收件人、選照片，再按傳送。選好的照片會存到收件人的 Mac。\n'
            '這是私人邀請，請保留給受邀的人使用。有效至 ' + when + '，收件時 Mac 需要開機連網。\n')
    try:
        atomic_text(CARD, card)
        atomic_text(STATE / 'invite.json', json.dumps(invite))
    except OSError:
        clear_invitation()
        raise


def renew(host, recipient):
    # A transient network issue should leave today's invitation and its tunnel intact.
    if not reachable(host, (RUNTIME / 'portal.html').read_bytes()):
        raise SystemExit('暫時無法確認現有收件頁的連線，請稍後再試。')
    with issuing():
        active = current()
        if not active or active[0] != host or not (BASE / 'online.json').is_file():
            raise SystemExit('邀請剛已到期或服務已停止，請重新建立邀請。')
        issue(host, recipient, int(time.time() + CONFIG['hours'] * 3600))


def service_status(phase, next_attempt=None):
    atomic_text(BASE / 'startup.json', json.dumps({'phase': phase, 'retryAt': next_attempt}))


def provision(server, stop, expected_page, binary):
    origin = 'http://127.0.0.1:' + str(server.server_port)
    command = [binary, 'tunnel', '--no-autoupdate', '--metrics', '127.0.0.1:0',
               '--grace-period', '2s', '--protocol', 'http2', '--edge-ip-version', '4', '--url', origin]
    logpath = BASE / 'tunnel.log'
    pauses = CONFIG['provisionBackoffSeconds']
    cooldown = STATE / 'provision-after.json'
    for attempt in range(len(pauses) + 1):
        if cooldown.exists():
            retry_at = json.loads(cooldown.read_text())['retryAt']
            delay = retry_at - time.time()
            if delay > 0:
                service_status('cooldown', retry_at)
                if stop.wait(min(delay, max(pauses))):
                    return None, None
        service_status('connecting')
        with logpath.open('w+') as log:
            tunnel = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT)
            keep = False
            try:
                deadline = time.monotonic() + CONFIG['startupSeconds']
                host = None
                while not stop.is_set() and tunnel.poll() is None and time.monotonic() < deadline:
                    if host is None:
                        with logpath.open() as reader:
                            match = REGISTERED.search(reader.read(65536))
                            if match:
                                host = match.group(0)
                    if host and reachable(host, expected_page):
                        cooldown.unlink(missing_ok=True)
                        keep = True
                        return tunnel, host
                    stop.wait(1)
            finally:
                if not keep:
                    stop_tunnel(tunnel)
        if stop.is_set():
            return None, None
        if not re.search(r'\b429\b', logpath.read_text(errors='replace')[:65536]):
            service_status('unavailable')
            return None, None
        next_attempt = time.time() + pauses[min(attempt, len(pauses) - 1)]
        atomic_text(cooldown, json.dumps({'retryAt': next_attempt}))
    service_status('rate_limited', next_attempt)
    return None, None


def stop_tunnel(tunnel):
    if tunnel.poll() is None:
        tunnel.terminate()
        try:
            tunnel.wait(timeout=6)
        except subprocess.TimeoutExpired:
            tunnel.kill()
            tunnel.wait()


def serve():
    state = private_dir(STATE)
    settings = json.loads((BASE / 'session.json').read_text())
    stop = threading.Event()
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: stop.set())
    inbox = Inbox(state, Path.home() / CONFIG['output'], SOURCE / 'portal.html')
    try:
        with Server(0, inbox) as server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            tunnel, host = provision(server, stop, inbox.page, settings['cloudflared'])
            if not tunnel:
                server.shutdown()
                return
            try:
                with issuing():
                    if stop.is_set():
                        return
                    issue(host, settings['recipient'], int(time.time() + CONFIG['hours'] * 3600))
                    atomic_text(BASE / 'online.json', json.dumps({'host': host}))
                service_status('ready')
                while tunnel.poll() is None and not stop.wait(1):
                    with issuing():
                        # Re-read the active credential so renew may extend this same tunnel.
                        if not current():
                            clear_invitation()
                            break
            finally:
                stop_tunnel(tunnel)
                server.shutdown()
    finally:
        try:
            with issuing():
                clear_invitation()
        finally:
            os.close(inbox.stage_fd)
            inbox.lock.close()


def prepare(recipient):
    binary = shutil.which('cloudflared') or next((str(p) for p in
        (Path('/opt/homebrew/bin/cloudflared'), Path('/usr/local/bin/cloudflared')) if p.is_file()), None)
    if not binary:
        raise SystemExit('請先安裝 cloudflared 後再建立跨網路邀請。')
    private_dir(RUNTIME)
    private_dir(STATE)
    for name in ('invite.py', 'receiver.py', 'portal.html', 'config.json'):
        if SOURCE != RUNTIME:
            atomic_text(RUNTIME / name, (SOURCE / name).read_text())
    service_status('starting')
    atomic_text(BASE / 'session.json', json.dumps(dict(recipient=recipient, cloudflared=binary)))
    (BASE / 'service.log').touch(mode=0o600)
    (BASE / 'service.log').chmod(0o600)
    # Loading a plist outside ~/Library/LaunchAgents registers only this login session.
    plist = dict(Label=LABEL, ProgramArguments=['/usr/bin/python3', '-B', str(RUNTIME / 'invite.py'), 'serve'],
                 RunAtLoad=True, StandardOutPath=str(BASE / 'service.log'), StandardErrorPath=str(BASE / 'service.log'))
    atomic_text(PLIST, plistlib.dumps(plist).decode())
    # bootout can return while launchd is still removing the preceding job label.
    deadline = time.monotonic() + 12
    while True:
        registration = subprocess.run(['launchctl', 'bootstrap', DOMAIN, str(PLIST)], capture_output=True)
        if registration.returncode == 0:
            break
        if registration.returncode != 5 or time.monotonic() >= deadline:
            raise SystemExit('無法註冊本機收件服務：' + registration.stderr.decode(errors='replace').strip())
        time.sleep(0.3)


def main():
    requested_at = time.monotonic_ns()
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=('start', 'renew', 'stop', 'status', 'serve'))
    parser.add_argument('--recipient', help='Name shown to the sender')
    args = parser.parse_args()
    os.umask(0o077)
    private_dir(BASE)
    if args.action == 'serve':
        with (BASE / 'service.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            try:
                serve()
            except Exception:
                service_status('unavailable')
                raise
        return
    cancellation = BASE / 'cancel-start.json'
    with (BASE / 'management.lock').open('a') as lock:
        if args.action == 'stop':
            # A pending startup can spend minutes waiting for a provider cooldown.
            # Wake its manager before waiting for the management lock it holds.
            atomic_text(cancellation, json.dumps({'requestedAt': requested_at}))
        fcntl.flock(lock, fcntl.LOCK_EX)
        if args.action == 'stop':
            revoke()
            cancellation.unlink(missing_ok=True)
            print('已停止家人照片收件，邀請已失效。')
            return
        active = current()
        if args.action == 'status' or (args.action == 'start' and active and service_loaded()):
            if active and service_loaded() and reachable(active[0], (RUNTIME / 'portal.html').read_bytes()):
                print('收件中。邀請檔位於', CARD)
            else:
                raise SystemExit('收件連線未就緒。請稍後再查；若持續無法連線，請先停止收件再建立邀請。')
            return
        name = (args.recipient or '').strip()
        if not name or len(name) > 80 or not name.isprintable():
            parser.error('請使用 --recipient 提供收件人名稱。')
        if args.action == 'renew' and active and service_loaded():
            renew(active[0], name)
            print('已換發私人邀請。邀請檔位於', CARD)
            return
        revoke()
        def cancelled(*_):
            raise SystemExit('已取消建立邀請。')
        previous_handler = signal.signal(signal.SIGTERM, cancelled)
        try:
            prepare(name)
            pauses = CONFIG['provisionBackoffSeconds']
            deadline = time.monotonic() + CONFIG['startupSeconds'] * (1 + len(pauses)) + sum(pauses) + max(pauses) + 20
            previous_retry = None
            while time.monotonic() < deadline:
                if cancellation.is_file() and json.loads(cancellation.read_text())['requestedAt'] >= requested_at:
                    raise SystemExit('已取消建立邀請。')
                if current() and (BASE / 'online.json').is_file():
                    print('家人照片邀請已建立。邀請檔位於', CARD)
                    return
                status = json.loads((BASE / 'startup.json').read_text())
                if status['phase'] in ('unavailable', 'rate_limited'):
                    break
                retry = status.get('retryAt')
                if status['phase'] == 'cooldown' and retry != previous_retry:
                    when = datetime.fromtimestamp(retry).astimezone().strftime('%H:%M:%S %Z')
                    print('公開收件服務暫時限流，預計於 ' + when + ' 再試。', flush=True)
                    previous_retry = retry
                time.sleep(1)
            raise SystemExit('目前無法建立公開邀請，已停止這次服務。請稍後再建立。')
        except BaseException:
            revoke()
            raise
        finally:
            signal.signal(signal.SIGTERM, previous_handler)


if __name__ == '__main__':
    main()
