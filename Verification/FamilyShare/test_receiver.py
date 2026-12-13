#!/usr/bin/env python3
"""Exercise the loopback receiver with generated photos in temporary directories only."""

import concurrent.futures
import hashlib
import http.client
import json
from pathlib import Path
import sqlite3
import struct
import subprocess
import sys
import tempfile
import time
import unittest
import uuid
import zlib
from urllib.parse import quote


RECEIVER = Path(__file__).resolve().parents[2] / 'FamilyShare' / 'receiver.py'


def png(red=30):
    def chunk(tag, data):
        return struct.pack('>I', len(data)) + tag + data + struct.pack('>I', zlib.crc32(tag + data))
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 1, 1, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(bytes([0, red, 40, 60]))) + chunk(b'IEND', b''))


class ReceiverTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.state = self.base / 'state'
        self.state.mkdir()
        self.output = self.base / 'output'
        self.portfile = self.state / 'port'
        self.page = self.base / 'portal.html'
        self.page.write_text('<script>window.ready=true</script>')
        self.token = uuid.uuid4().hex
        self.config = dict(tokenHash=hashlib.sha256(self.token.encode()).hexdigest(), recipient='Test recipient',
                           expiresAt=int(time.time()) + 600, maxPhotoBytes=2048, maxTotalBytes=4096, maxPhotos=2)
        self.save()
        self.start()

    def save(self):
        (self.state / 'invite.json').write_text(json.dumps(self.config))

    def start(self):
        self.portfile.unlink(missing_ok=True)
        self.proc = subprocess.Popen([sys.executable, str(RECEIVER), '--state', str(self.state), '--output', str(self.output),
                                      '--port', '0', '--port-file', str(self.portfile), '--web', str(self.page)])
        proc = self.proc
        def stop():
            if proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=4)
        self.addCleanup(stop)
        for _ in range(150):
            if self.portfile.exists() or proc.poll() is not None:
                break
            time.sleep(.02)
        self.port = int(self.portfile.read_text())

    def request(self, method, path, body=None, headers=None):
        client = http.client.HTTPConnection('127.0.0.1', self.port, timeout=10)
        try:
            client.request(method, path, body=body, headers={'Authorization': 'Bearer ' + self.token, **(headers or {})})
            resp = client.getresponse()
            self.assertEqual(resp.getheader('Cache-Control'), 'no-store')
            self.assertEqual(resp.getheader('Referrer-Policy'), 'no-referrer')
            self.assertIn("frame-ancestors 'none'", resp.getheader('Content-Security-Policy'))
            data = resp.read()
            return resp.status, json.loads(data) if 'application/json' in resp.getheader('Content-Type') else data
        finally:
            client.close()

    def post(self, data=None, photo_id=None, name='家庭照片.png'):
        return self.request('POST', '/v1/photos', png() if data is None else data,
                            {'X-Photo-ID': photo_id or str(uuid.uuid4()), 'X-Photo-Name': quote(name, safe='')})

    def test_portal_and_auth_boundaries(self):
        self.assertEqual(self.request('GET', '/'), (200, self.page.read_bytes()))
        self.assertEqual(self.request('GET', '/v1/invitation', headers={'Authorization': 'Bearer wrong'})[0], 401)
        self.assertEqual(self.request('GET', '/v1/photos')[0], 404)
        self.assertEqual(self.request('GET', '/state/invite.json')[0], 404)
        self.assertEqual(self.request('GET', '/v1/invitation')[1]['recipient'], 'Test recipient')
        self.config['expiresAt'] = int(time.time()) - 1
        self.save()
        self.assertEqual(self.post()[0], 410)

    def test_upload_replay_conflict_restart(self):
        photo_id = str(uuid.uuid4())
        self.assertEqual(self.post(photo_id=photo_id), (201, {'id': photo_id, 'duplicate': False}))
        self.proc.terminate()
        self.proc.wait(timeout=4)
        self.start()
        self.assertEqual(self.post(photo_id=photo_id), (200, {'id': photo_id, 'duplicate': True}))
        self.assertEqual(self.post(png(50), photo_id)[0], 409)
        final = self.output / (photo_id + '-家庭照片.png')
        self.assertEqual(final.read_bytes(), png())
        self.assertEqual(final.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.output.stat().st_mode & 0o777, 0o700)
        self.assertEqual(self.request('GET', '/v1/invitation')[1]['remainingBytes'], 4096 - len(png()))
        self.assertEqual(len(list((self.output / '.studybuddy-receiver').iterdir())), 0)

    def test_input_validation_and_byte_quotas(self):
        self.assertEqual(self.post(photo_id='abc')[0], 400)
        self.assertEqual(self.post(name='../escape.png')[0], 400)
        self.assertEqual(self.post(b'<svg></svg>')[0], 415)
        self.assertEqual(self.post(b'\x89PNG\r\n\x1a\ntruncated')[0], 415)
        self.assertEqual(self.post(b'q' * 2049)[0], 413)
        self.config['maxTotalBytes'] = len(png())
        self.save()
        self.assertEqual(self.post(name='renamed.pdf')[0], 201)
        self.assertEqual(len(list(self.output.glob('*-renamed.png'))), 1)
        self.assertEqual(self.post()[0], 413)
        self.assertEqual(list((self.output / '.studybuddy-receiver').iterdir()), [])

    def test_parallel_uploads_share_last_slot(self):
        self.config['maxPhotos'] = 1
        self.save()
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            statuses = sorted(pool.map(lambda _: self.post()[0], range(2)))
        self.assertEqual(statuses, [201, 413])
        self.assertEqual(self.request('GET', '/v1/invitation')[1]['remainingPhotos'], 0)

    def test_replay_after_recipient_deletes_photo(self):
        photo_id = str(uuid.uuid4())
        self.config['maxInboxBytes'] = len(png())
        self.save()
        self.assertEqual(self.post(photo_id=photo_id)[0], 201)
        original = next(self.output.glob('*-家庭照片.png'))
        original.unlink()
        self.assertEqual(self.post(photo_id=photo_id), (200, {'id': photo_id, 'duplicate': True}))
        self.assertFalse(original.exists())
        self.assertEqual(self.request('GET', '/v1/invitation')[1]['remainingPhotos'], 1)
        self.assertEqual(self.post()[0], 201)

    def test_legacy_receipt_remembers_deleted_photo(self):
        photo_id = str(uuid.uuid4())
        self.assertEqual(self.post(photo_id=photo_id)[0], 201)
        original = next(self.output.glob('*-家庭照片.png'))
        original.unlink()
        self.proc.terminate()
        self.proc.wait(timeout=5)
        with sqlite3.connect(self.state / 'photos.sqlite3') as db:
            db.execute('ALTER TABLE photos RENAME TO newer')
            db.execute('CREATE TABLE photos (invite TEXT, id TEXT, digest TEXT, size INTEGER, name TEXT UNIQUE, PRIMARY KEY(invite,id))')
            db.execute('INSERT INTO photos SELECT invite,id,digest,size,name FROM newer')
            db.execute('DROP TABLE newer')
        self.start()
        self.assertEqual(self.post(photo_id=photo_id)[0], 200)
        self.assertFalse(original.exists())

    def test_pending_journal_can_finish_after_restart(self):
        photo_id = str(uuid.uuid4())
        self.assertEqual(self.post(photo_id=photo_id)[0], 201)
        original = next(self.output.glob('*-家庭照片.png'))
        with sqlite3.connect(self.state / 'photos.sqlite3') as db:
            db.execute('UPDATE photos SET delivered=0 WHERE id=?', (photo_id,))
        original.unlink()
        self.proc.terminate()
        self.proc.wait(timeout=5)
        self.start()
        self.assertEqual(self.post(photo_id=photo_id)[0], 200)
        self.assertEqual(original.read_bytes(), png())
        original.unlink()
        self.assertEqual(self.post(photo_id=photo_id)[0], 200)
        self.assertFalse(original.exists())

    def test_short_upload_is_cleaned(self):
        import socket
        client = http.client.HTTPConnection('127.0.0.1', self.port, timeout=5)
        self.addCleanup(client.close)
        client.request('POST', '/v1/photos', body=b'a', headers={'Authorization': 'Bearer ' + self.token,
                       'Content-Length': '100', 'X-Photo-Name': 'photo.jpg', 'X-Photo-ID': str(uuid.uuid4())})
        client.sock.shutdown(socket.SHUT_WR)
        response = client.getresponse()
        self.assertEqual(response.status, 400)
        self.assertEqual(json.loads(response.read())['error'], 'incomplete_upload')
        self.assertEqual(list((self.output / '.studybuddy-receiver').iterdir()), [])
        self.assertEqual(self.request('GET', '/v1/invitation')[1]['remainingPhotos'], 2)

    def test_existing_file_is_preserved(self):
        photo_id = str(uuid.uuid4())
        existing = self.output / (photo_id + '-家庭照片.png')
        existing.write_bytes(b'Existing local file')
        self.assertEqual(self.post(photo_id=photo_id)[0], 201)
        self.assertEqual(existing.read_bytes(), b'Existing local file')
        own = [f for f in self.output.glob('*-家庭照片.png') if f != existing]
        self.assertEqual(len(own), 1)
        self.assertEqual(own[0].read_bytes(), png())

    def test_global_quota_across_invitations(self):
        self.config['maxInboxBytes'] = len(png())
        self.save()
        self.assertEqual(self.post()[0], 201)
        self.token = uuid.uuid4().hex
        self.config['tokenHash'] = hashlib.sha256(self.token.encode()).hexdigest()
        self.save()
        self.assertEqual(self.post()[0], 413)
        self.assertEqual(self.request('GET', '/v1/invitation')[1]['remainingBytes'], 0)

    def test_real_heic(self):
        original = self.base / 'test.png'
        original.write_bytes(png())
        heic = self.base / 'test.heic'
        subprocess.run(['/usr/bin/sips', '-s', 'format', 'heic', str(original), '--out', str(heic)],
                       check=True, stdout=subprocess.DEVNULL)
        self.assertEqual(self.post(heic.read_bytes(), name='IMG_0001.HEIC')[0], 201)
        self.assertEqual(next(self.output.glob('*-IMG_0001.HEIC')).read_bytes(), heic.read_bytes())


if __name__ == '__main__':
    unittest.main(verbosity=2)
