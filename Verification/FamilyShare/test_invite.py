#!/usr/bin/env python3
"""Verify invitation renewal and provisioning using isolated local files and a fake tunnel."""

import contextlib
import json
from pathlib import Path
import tempfile
import threading
import time
import unittest
from unittest.mock import patch
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'FamilyShare'))
import invite
from receiver import Inbox, Problem

HOST = 'https://fixture.trycloudflare.com'


class Tunnel:
    def __init__(self):
        self.finished = False

    def poll(self):
        return 0 if self.finished else None

    def terminate(self):
        self.finished = True

    def wait(self, timeout):
        return 0


class InviteTests(unittest.TestCase):
    def setUp(self):
        self.cleanup = contextlib.ExitStack()
        self.addCleanup(self.cleanup.close)
        self.base = Path(self.cleanup.enter_context(tempfile.TemporaryDirectory()))
        self.state = self.base / 'state'
        self.state.mkdir()
        self.web = self.base / 'portal.html'
        self.web.write_text('<title>Fixture</title>')
        self.card = self.base / 'card.txt'
        self.cfg = dict(invite.CONFIG, output=str(self.base / 'photos'), hours=2 / 3600,
                        startupSeconds=1, provisionBackoffSeconds=[0, 0])
        for attr, value in dict(BASE=self.base, STATE=self.state, RUNTIME=self.base, SOURCE=self.base,
                                CARD=self.card, CONFIG=self.cfg).items():
            self.cleanup.enter_context(patch.object(invite, attr, value))
        self.cleanup.enter_context(patch.object(invite, 'reachable', return_value=True))

    def test_renew_extends_running_service_and_revokes_old_key(self):
        tunnel = Tunnel()
        self.cleanup.enter_context(patch.object(invite, 'provision', return_value=(tunnel, HOST)))
        self.cleanup.enter_context(patch.object(invite.signal, 'signal'))
        (self.base / 'session.json').write_text(json.dumps(dict(recipient='Fixture', cloudflared='unused')))
        thread = threading.Thread(target=invite.serve)
        thread.start()
        try:
            deadline = time.monotonic() + 4
            while not (self.base / 'online.json').exists() and time.monotonic() < deadline:
                time.sleep(.01)
            old = self.card.read_text().splitlines()[0]
            original_expiration = invite.current()[1]['expiresAt']
            self.cfg['hours'] = 1
            invite.renew(HOST, 'Updated')
            new = self.card.read_text().splitlines()[0]
            self.assertEqual(old.split('#')[0], new.split('#')[0])
            self.assertFalse(old == new)
            self.assertEqual(self.card.stat().st_mode & 0o777, 0o600)
            # Run the real request authentication without starting another receiver.
            inbox = object.__new__(Inbox)
            inbox.state = self.state
            with self.assertRaises(Problem) as stale:
                inbox.invitation('Bearer ' + old.split('#')[1])
            self.assertEqual(stale.exception.status, 401)
            fresh = inbox.invitation('Bearer ' + new.split('#')[1])
            self.assertEqual(fresh['recipient'], 'Updated')
            self.assertEqual(fresh['maxPhotos'], 100)
            self.assertGreater(fresh['expiresAt'], original_expiration)
            time.sleep(max(0, original_expiration - time.time()) + 1.1)
            self.assertTrue(thread.is_alive())
            self.assertFalse(tunnel.finished)
            self.assertTrue(self.card.exists())
        finally:
            with invite.issuing():
                invite.clear_invitation()
            thread.join(timeout=5)
        self.assertFalse(thread.is_alive())
        self.assertTrue(tunnel.finished)

    def test_rate_limit_retries_are_bounded_and_reaped(self):
        binary = self.base / 'fake'
        counter = self.base / 'count'
        binary.write_text('#!/bin/sh\necho "status 429"\necho x >> "' + str(counter) + '"\nexit 1\n')
        binary.chmod(0o700)
        server = type('Endpoint', (), {'server_port': 1})()
        tunnel, host = invite.provision(server, threading.Event(), b'fixture', str(binary))
        self.assertIsNone(tunnel)
        self.assertIsNone(host)
        self.assertEqual(len(counter.read_text().splitlines()), 3)
        self.assertEqual(json.loads((self.base / 'startup.json').read_text())['phase'], 'rate_limited')
        self.assertFalse(self.card.exists())
        self.assertTrue((self.state / 'provision-after.json').is_file())

    def test_temporarily_unreachable_host_preserves_active_card(self):
        invite.issue(HOST, 'Original', int(time.time()) + 30)
        (self.base / 'online.json').write_text(json.dumps({'host': HOST}))
        previous = self.card.read_bytes()
        with patch.object(invite, 'reachable', return_value=False), self.assertRaises(SystemExit):
            invite.renew(HOST, 'Updated')
        self.assertTrue(self.card.read_bytes() == previous)
        self.assertEqual(invite.current()[1]['recipient'], 'Original')


if __name__ == '__main__':
    unittest.main()
