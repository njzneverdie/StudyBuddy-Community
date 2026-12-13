#!/usr/bin/env python3
"""Observe two presence changes on a local classroom host. Dry run by default."""
import argparse
import datetime
import getpass
import http.client
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import uuid

RULES = json.loads((Path(__file__).resolve().parents[2] / 'StudyBuddy/Classroom/classroom.json').read_text())
SUBJECT = 'StudyBuddy 教室更新'
MAIL_SCRIPT = '''
on run argv
  set destination to system attribute "STUDYBUDDY_TRIAL_RECIPIENT"
  set notificationSubject to item 1 of argv
  tell application "Mail"
    set note to make new outgoing message with properties {subject:notificationSubject, visible:false}
    set message signature of note to missing value
    set content of note to "StudyBuddy"
    make new to recipient at end of to recipients of note with properties {address:destination}
    if (count to recipients of note) is not 1 or (count cc recipients of note) is not 0 or (count bcc recipients of note) is not 0 then error "Unexpected recipients"
    if not (send note) then error "Mail declined the message"
  end tell
end run
'''
EMAIL = re.compile(r"[A-Za-z0-9_+%-]+(?:\.[A-Za-z0-9_+%-]+)*@(?:[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,63}", re.ASCII)


def email_argument(value):
    if len(value) > 254 or not EMAIL.fullmatch(value):
        raise argparse.ArgumentTypeError('Specify exactly one plain email address.')
    return value


def active_ids(response):
    if not isinstance(response, dict) or response.get('error') or not isinstance(response.get('seats'), list):
        raise ValueError('Invalid classroom response')
    active = set()
    for seat in response['seats']:
        if not isinstance(seat, dict) or type(seat.get('isAway')) is not bool or not isinstance(seat.get('id'), str):
            raise ValueError('Invalid presence')
        member = uuid.UUID(seat['id'])
        if not seat['isAway']:
            active.add(member)
    return active


def read_presence(port, request):
    conn = http.client.HTTPConnection('127.0.0.1', port, timeout=RULES['directoryRequestSeconds'])
    try:
        conn.request('POST', RULES['path'], request, {'Content-Type': 'application/json'})
        response = conn.getresponse()
        data = response.read(RULES['maxBodyBytes'] + 1)
        if len(data) > RULES['maxBodyBytes']:
            raise ValueError('Oversized classroom response')
        room = json.loads(data)
        if not isinstance(room, dict):
            raise ValueError('Invalid classroom response')
        if room.get('error') == 'invalidRoom':
            raise SystemExit('Room closed or incorrect code. Stopped.')
        if response.status != 200:
            raise ValueError('Room temporarily unavailable')
        return active_ids(room)
    finally:
        conn.close()


def report(event):
    print(json.dumps({'at': datetime.datetime.now().astimezone().isoformat(timespec='milliseconds'),
                      'event': event}), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--port', required=True, type=int)
    parser.add_argument('--code', required=True)
    parser.add_argument('--timeout', type=int, default=RULES['pairingSeconds'], help='Maximum run time in seconds')
    parser.add_argument('--send-to-self', action='store_true',
                        help='Read your own email address from standard input and send up to two trial notices.')
    args = parser.parse_args()
    if not (0 < args.port < 65536 and args.timeout > 0):
        parser.error('Invalid port or timeout.')
    code = args.code.upper()
    if len(code) != RULES['codeLength'] or any(c not in RULES['alphabet'] for c in code):
        parser.error('Invalid classroom code.')
    destination = None
    if args.send_to_self:
        address = getpass.getpass('Your iPhone Mail address: ') if sys.stdin.isatty() else sys.stdin.readline().rstrip('\n')
        try:
            destination = email_argument(address)
        except argparse.ArgumentTypeError as error:
            parser.error(str(error))
    request = json.dumps({'code': code, 'memberID': str(uuid.uuid4()), 'credential': '', 'action': 'watch', 'sequence': 0})
    deadline = time.monotonic() + args.timeout
    previous = None
    events = 0
    while time.monotonic() < deadline:
        try:
            current = read_presence(args.port, request)
        except (OSError, http.client.HTTPException, KeyError, TypeError, ValueError):
            # A failed read is never interpreted as a classroom with zero students.
            current = None
        if current is not None:
            if previous is None:
                report('ready')
            elif current != previous:
                joined, left = current - previous, previous - current
                if joined and left:
                    report('changed')
                elif joined:
                    report('joined-or-back')
                else:
                    report('away-or-left')
                if destination:
                    # Pass the address as data. A timeout or an ambiguous Mail result is never retried.
                    try:
                        subprocess.run(['/usr/bin/osascript', '-', SUBJECT], input=MAIL_SCRIPT, text=True,
                                       env={**os.environ, 'STUDYBUDDY_TRIAL_RECIPIENT': destination},
                                       check=True, capture_output=True, timeout=RULES['pairingSeconds'])
                    except (OSError, subprocess.SubprocessError):
                        raise SystemExit('Mail handoff failed or could not be confirmed. Stopped without retrying.')
                    report('mail-accepted')
                events += 1
                if events == 2:
                    return
            previous = current
        time.sleep(min(RULES['displayRefreshSeconds'], max(0, deadline - time.monotonic())))
    if events < 2:
        raise SystemExit('Observation expired before two changes.')


if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(130)
