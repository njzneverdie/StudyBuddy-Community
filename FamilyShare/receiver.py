#!/usr/bin/env python3
"""Receive explicitly submitted family photos through a loopback HTTPS tunnel origin."""

import argparse
import base64
import contextlib
import fcntl
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import shutil
import socket
import sqlite3
import subprocess
import tempfile
import threading
import time
import unicodedata
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote


class Problem(Exception):
    def __init__(self, status, code):
        self.status = status
        self.code = code


def private_dir(path):
    path.mkdir(parents=True, mode=0o700, exist_ok=True)
    if path.is_symlink() or not path.is_dir() or path.stat().st_uid != os.getuid():
        raise ValueError('Expected a private directory owned by the current user')
    path.chmod(0o700)
    return path


def source_name(value):
    if not value or len(value) > 1024 or re.search(r'%(?![0-9A-Fa-f]{2})', value):
        raise Problem(400, 'invalid_name')
    try:
        value.encode('ascii')
        name = unicodedata.normalize('NFC', unquote(value, errors='strict'))
    except UnicodeError:
        raise Problem(400, 'invalid_name')
    if (not name.strip() or name.startswith('.') or len(name.encode()) > 190
            or any(c in '/\\:' or unicodedata.category(c).startswith('C') for c in name)):
        raise Problem(400, 'invalid_name')
    return name


FORMATS = {'jpeg': ('jpg', 'jpeg'), 'png': ('png',), 'heic': ('heic', 'heif', 'hif'),
           'gif': ('gif',), 'tiff': ('tif', 'tiff'), 'webp': ('webp',)}


def image_format(path):
    with path.open('rb') as stream:
        header = stream.read(64)
    if header.startswith(b'\xff\xd8\xff'):
        expected = 'jpeg'
    elif header.startswith(b'\x89PNG\r\n\x1a\n'):
        expected = 'png'
    elif header.startswith((b'GIF87a', b'GIF89a')):
        expected = 'gif'
    elif header.startswith((b'II*\0', b'MM\0*')):
        expected = 'tiff'
    elif header[:4] == b'RIFF' and header[8:12] == b'WEBP':
        expected = 'webp'
    elif header[4:8] == b'ftyp' and header[8:12] in (b'heic', b'heix', b'hevc', b'hevx', b'mif1', b'msf1'):
        expected = 'heic'
    else:
        raise Problem(415, 'unsupported_image')
    try:
        result = subprocess.run(['/usr/bin/sips', '-g', 'format', '-g', 'pixelWidth', '-g', 'pixelHeight', str(path)],
                                capture_output=True, timeout=12, env={'LC_ALL': 'C', 'PATH': '/usr/bin:/bin'})
        fields = dict(re.findall(rb'^\s*(format|pixelWidth|pixelHeight): (\S+)\s*$', result.stdout, re.M))
        actual = fields[b'format'].decode('ascii').lower()
        width, height = (int(fields[key]) for key in (b'pixelWidth', b'pixelHeight'))
        if (result.returncode or actual not in ({expected, 'heif'} if expected == 'heic' else {expected})
                or min(width, height) < 1 or width * height > 100_000_000):
            raise Problem(415, 'invalid_image')
        preview = path.parent / 'preview.png'
        result = subprocess.run(['/usr/bin/sips', '-Z', '1', '-s', 'format', 'png', str(path), '--out', str(preview)],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20)
        if result.returncode or not preview.is_file() or preview.stat().st_size == 0:
            raise Problem(415, 'invalid_image')
    except (KeyError, ValueError, UnicodeError, subprocess.TimeoutExpired):
        raise Problem(415, 'invalid_image')
    return expected


def protected_name(name, kind):
    if Path(name).suffix.lower().lstrip('.') in FORMATS[kind]:
        return name
    return Path(name).stem + '.' + FORMATS[kind][0]


def atomic_text(path, value):
    with tempfile.NamedTemporaryFile(mode='w', dir=path.parent, delete=False) as file:
        try:
            file.write(value)
            file.flush()
            os.fsync(file.fileno())
            os.replace(file.name, path)
        finally:
            Path(file.name).unlink(missing_ok=True)


class Inbox:
    def __init__(self, state, output, web):
        self.state, self.output = private_dir(state), private_dir(output)
        self.lock = (state / 'receiver.lock').open('a')
        fcntl.flock(self.lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        self.stage = private_dir(output / '.studybuddy-receiver')
        self.stage_fd = os.open(self.stage, os.O_RDONLY)
        fcntl.flock(self.stage_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        # A previous process might have stopped while reading the request body.
        for old in self.stage.glob('upload-*'):
            if old.is_dir() and not old.is_symlink():
                shutil.rmtree(old)
        self.page = web.read_bytes()
        source = self.page.decode('utf-8').replace('\r\n', '\n').replace('\r', '\n')
        def hashes(tag):
            blocks = re.findall(r'<' + tag + r'(?:\s+[^>]*)?>(.*?)</' + tag + '>', source, re.S | re.I)
            return ' '.join("'sha256-" + base64.b64encode(hashlib.sha256(s.encode()).digest()).decode() + "'" for s in blocks) or "'none'"
        self.csp = ("default-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'; "
                    "connect-src 'self'; img-src 'self' blob: data:; script-src " + hashes('script') + '; style-src ' + hashes('style'))
        self.uploads = threading.BoundedSemaphore(2)
        self.mutex = threading.Lock()
        self.database = state / 'photos.sqlite3'
        with contextlib.closing(self.db()) as conn:
            conn.execute('CREATE TABLE IF NOT EXISTS photos (invite TEXT, id TEXT, digest TEXT, size INTEGER, name TEXT UNIQUE, delivered INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(invite,id))')
            columns = {row[1] for row in conn.execute('PRAGMA table_info(photos)')}
            if 'delivered' not in columns:
                # Old receipts cannot distinguish a user deletion from a pending delivery.
                conn.execute('ALTER TABLE photos ADD COLUMN delivered INTEGER NOT NULL DEFAULT 1')

    def db(self):
        return sqlite3.connect(self.database, isolation_level=None)

    def invitation(self, bearer):
        if not bearer or not re.fullmatch(r'Bearer [A-Za-z0-9._~+/-]+={0,2}', bearer) or len(bearer) > 1024:
            raise Problem(401, 'invalid_invitation')
        try:
            config = json.loads((self.state / 'invite.json').read_text())
            valid = (re.fullmatch('[0-9a-f]{64}', config['tokenHash']) and isinstance(config['recipient'], str)
                     and isinstance(config['expiresAt'], (float, int)) and all(type(config[k]) is int and config[k] > 0
                     for k in ('maxPhotoBytes', 'maxTotalBytes', 'maxPhotos')))
            if not valid:
                raise ValueError()
        except (OSError, ValueError, TypeError, KeyError):
            raise Problem(401, 'invalid_invitation')
        if not hmac.compare_digest(config['tokenHash'], hashlib.sha256(bearer[7:].encode()).hexdigest()):
            raise Problem(401, 'invalid_invitation')
        if not time.time() < config['expiresAt']:
            raise Problem(410, 'invitation_expired')
        return config

    def usage(self, conn, invite):
        return conn.execute('SELECT count(*), coalesce(sum(size),0) FROM photos WHERE invite=?', (invite,)).fetchone()

    @staticmethod
    def file_digest(path):
        digest = hashlib.sha256()
        with path.open('rb') as file:
            for chunk in iter(lambda: file.read(128 * 1024), b''):
                digest.update(chunk)
        return digest.hexdigest()

    def inbox_bytes(self, conn):
        total = 0
        with os.scandir(self.output) as files:
            for entry in files:
                try:
                    if entry.is_file(follow_symlinks=False):
                        total += entry.stat(follow_symlinks=False).st_size
                except FileNotFoundError:
                    continue
        for name, size in conn.execute('SELECT name,size FROM photos WHERE delivered=0'):
            if not (self.output / name).exists():
                total += size
        return total

    def limits(self, conn, config, photo_id, length):
        row = conn.execute('SELECT digest,size,name,delivered FROM photos WHERE invite=? AND id=?', (config['tokenHash'], photo_id)).fetchone()
        if length > config['maxPhotoBytes']:
            raise Problem(413, 'photo_too_large')
        if row and row[1] != length:
            raise Problem(409, 'photo_id_conflict')
        if not row:
            count, size = self.usage(conn, config['tokenHash'])
            total = self.inbox_bytes(conn)
            if (count >= config['maxPhotos'] or size + length > config['maxTotalBytes']
                    or total + length > config.get('maxInboxBytes', 2 * 1024**3)):
                raise Problem(413, 'quota_reached')
        return row

    def store(self, config, photo_id, name, length, stream, sock, bearer):
        with contextlib.closing(self.db()) as conn:
            existing = self.limits(conn, config, photo_id, length)
            with tempfile.TemporaryDirectory(prefix='upload-', dir=self.stage) as temp:
                original = Path(temp) / 'original'
                digest = hashlib.sha256()
                left, deadline = length, time.monotonic() + 120
                with original.open('xb') as dest:
                    while left:
                        remaining = deadline - time.monotonic()
                        if remaining <= 0:
                            raise Problem(408, 'upload_timeout')
                        sock.settimeout(min(20, remaining))
                        chunk = stream.read1(min(128 * 1024, left))
                        if not chunk:
                            raise Problem(400, 'incomplete_upload')
                        dest.write(chunk)
                        digest.update(chunk)
                        left -= len(chunk)
                    dest.flush()
                    os.fsync(dest.fileno())
                checksum = digest.hexdigest()
                if existing and not hmac.compare_digest(checksum, existing[0]):
                    raise Problem(409, 'photo_id_conflict')
                # Previously journaled bytes have already passed the image decoder.
                kind = None if existing else image_format(original)
                with self.mutex:
                    config = self.invitation(bearer)
                    row = self.limits(conn, config, photo_id, length)
                    if row and not hmac.compare_digest(checksum, row[0]):
                        raise Problem(409, 'photo_id_conflict')
                    if row:
                        final = self.output / row[2]
                        if row[3]:
                            return True
                    else:
                        # Reserve first so a crash between the journal and link can be retried safely.
                        final = self.output / (photo_id + '-' + protected_name(name, kind))
                        if final.exists() or final.is_symlink():
                            final = self.output / (photo_id + '-' + uuid.uuid4().hex[:12] + '-' + protected_name(name, kind))
                        conn.execute('INSERT INTO photos (invite,id,digest,size,name,delivered) VALUES (?,?,?,?,?,0)',
                                     (config['tokenHash'], photo_id, checksum, length, final.name))
                    if not row or not final.is_file():
                        os.link(original, final)
                    elif final.is_symlink() or final.stat().st_size != length or self.file_digest(final) != checksum:
                        raise Problem(409, 'photo_id_conflict')
                    fd = os.open(self.output, os.O_RDONLY)
                    try:
                        os.fsync(fd)
                    finally:
                        os.close(fd)
                    conn.execute('UPDATE photos SET delivered=1 WHERE invite=? AND id=?', (config['tokenHash'], photo_id))
                    return bool(row)


class Server(ThreadingHTTPServer):
    daemon_threads = True
    def __init__(self, port, inbox):
        self.slots = threading.BoundedSemaphore(12)
        self.inbox = inbox
        super().__init__(('127.0.0.1', port), Handler)

    def process_request(self, request, address):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            request.settimeout(15)
            super().process_request(request, address)
        except BaseException:
            self.slots.release()
            raise

    def process_request_thread(self, request, address):
        try:
            super().process_request_thread(request, address)
        finally:
            self.slots.release()


class Handler(BaseHTTPRequestHandler):
    server_version = 'StudyBuddy'
    sys_version = ''

    def log_message(self, *args):
        pass

    def end_headers(self):
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Referrer-Policy', 'no-referrer')
        self.send_header('Content-Security-Policy', self.server.inbox.csp)
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Connection', 'close')
        self.close_connection = True
        super().end_headers()

    def respond(self, status, obj):
        is_page = isinstance(obj, bytes)
        body = obj if is_page else json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header('Content-Type', ('text/html' if is_page else 'application/json') + '; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        if self.command != 'HEAD':
            self.wfile.write(body)

    def send_error(self, code, message=None, explain=None):
        self.respond(code, {'error': 'unsupported_request'})

    def one(self, name):
        values = self.headers.get_all(name, [])
        return values[0] if len(values) == 1 else None

    def dispatch(self):
        inbox = self.server.inbox
        if self.command == 'GET' and self.path == '/':
            return self.respond(200, inbox.page)
        if (self.command, self.path) not in [('GET', '/v1/invitation'), ('POST', '/v1/photos')]:
            raise Problem(404, 'not_found')
        bearer = self.one('Authorization')
        config = inbox.invitation(bearer)
        if self.command == 'GET':
            with contextlib.closing(inbox.db()) as conn:
                count, size = inbox.usage(conn, config['tokenHash'])
                total = inbox.inbox_bytes(conn)
                capacity = min(config['maxTotalBytes'] - size, config.get('maxInboxBytes', 2 * 1024**3) - total)
                return self.respond(200, {'recipient': config['recipient'], 'expiresAt': config['expiresAt'],
                                          'maxPhotoBytes': config['maxPhotoBytes'], 'remainingBytes': max(0, capacity),
                                          'remainingPhotos': max(0, config['maxPhotos'] - count)})
        if self.headers.get('Transfer-Encoding') is not None or self.headers.get('Content-Encoding') is not None:
            raise Problem(400, 'unsupported_encoding')
        length = self.one('Content-Length')
        if length is None:
            raise Problem(411, 'length_required')
        if not re.fullmatch('[1-9][0-9]{0,15}', length):
            raise Problem(400, 'invalid_length')
        photo_id = self.one('X-Photo-ID') or ''
        try:
            if str(uuid.UUID(photo_id)) != photo_id.lower():
                raise ValueError()
        except ValueError:
            raise Problem(400, 'invalid_photo_id')
        photo_id = photo_id.lower()
        name = source_name(self.one('X-Photo-Name'))
        if not inbox.uploads.acquire(blocking=False):
            raise Problem(429, 'busy')
        try:
            duplicate = inbox.store(config, photo_id, name, int(length), self.rfile, self.connection, bearer)
        finally:
            inbox.uploads.release()
        self.respond(200 if duplicate else 201, {'id': photo_id, 'duplicate': duplicate})

    def do_GET(self):
        try:
            self.dispatch()
        except Problem as exc:
            self.respond(exc.status, {'error': exc.code})
        except socket.timeout:
            self.respond(408, {'error': 'upload_timeout'})
        except (OSError, sqlite3.Error):
            self.respond(503, {'error': 'storage_unavailable'})

    do_POST = do_GET


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ('state', 'output', 'port-file', 'web'):
        parser.add_argument('--' + key, type=Path, required=True)
    parser.add_argument('--port', type=int, default=0)
    args = parser.parse_args()
    os.umask(0o077)
    inbox = Inbox(args.state, args.output, args.web)
    with Server(args.port, inbox) as server:
        atomic_text(args.port_file, str(server.server_port) + '\n')
        server.serve_forever()


if __name__ == '__main__':
    main()
