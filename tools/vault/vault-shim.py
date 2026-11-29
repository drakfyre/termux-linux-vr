#!/data/data/com.termux/files/usr/bin/python3
"""vault-shim — long-file-name layer UNDER rclone crypt (part of ~/bin/vault).

    Thunar -> rclone serve webdav -> :crypt: -> :webdav: -> THIS -> ~/.vault/data

Android allows 255 bytes per file name, and crypt's encrypted names are ~1.6x
the original, so long names failed. This tiny WebDAV server stores the files and
maps any too-long name segment to "~<sha256>" plus a sidecar "~<sha256>.n"
holding the full (encrypted) name.

Leak-proof by position: it sits BELOW crypt, so every name and every byte it
ever receives is already ciphertext. It holds no keys and could not decrypt
anything if it tried. The sidecars are ciphertext too.

Short names pass through untouched, so existing vaults need no migration.
Crypt names only use [0-9a-v], so "~" and "." prefixes can't collide; any
segment starting with them is mapped too, just in case.

It listens only on a unix socket inside ~/.vault (mode 700), so other Android
apps can't reach it. Only top-level folders named on the command line are served.

usage: vault-shim.py ROOT SOCKET TOPDIR [TOPDIR...]
Idle tracking: if VAULT_SHIM_ACTIVITY names a file, its mtime is bumped (at most
every few seconds) whenever a request or transfer is going on; `vault` closes
itself after a while without any.
Debug: VAULT_SHIM_DEBUG=1 logs every request line + headers to stderr
(only ever ciphertext paths).
"""
import email.utils
import hashlib
import os
import shutil
import socketserver
import sys
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler
from xml.sax.saxutils import escape

MAX_SEG = 200                # bytes; longer segments get mapped
TMP_PREFIX = ".~tmp-"
SIDE = ".n"
DEBUG = os.environ.get("VAULT_SHIM_DEBUG") == "1"
CHUNK = 1 << 16
ACTIVITY = os.environ.get("VAULT_SHIM_ACTIVITY")
_last_mark = 0.0


def mark_activity():
    """bump the idle-timer file (throttled; cheap enough to call per chunk)"""
    global _last_mark
    now = time.monotonic()
    if not ACTIVITY or now - _last_mark < 5:
        return
    _last_mark = now
    try:
        with open(ACTIVITY, "a"):
            os.utime(ACTIVITY)
    except OSError:
        pass


def needs_map(seg):
    return len(seg.encode()) > MAX_SEG or seg.startswith(("~", "."))


def disk_name(seg):
    if not needs_map(seg):
        return seg
    return "~" + hashlib.sha256(seg.encode()).hexdigest()[:48]


class Store:
    def __init__(self, root, tops):
        self.root = os.path.realpath(root)
        self.tops = set(tops)
        self.lock = threading.Lock()

    def segs(self, urlpath):
        path = urllib.parse.unquote(urllib.parse.urlsplit(urlpath).path)
        segs = [s for s in path.split("/") if s != ""]
        if any(s in (".", "..") or "\0" in s for s in segs):
            raise PermissionError("bad path")
        if segs and segs[0] not in self.tops:
            raise PermissionError("not served")
        return segs

    def disk(self, segs):
        return os.path.join(self.root, *[disk_name(s) for s in segs])

    def side(self, segs):
        """sidecar path for the last segment if it is mapped, else None"""
        if segs and needs_map(segs[-1]):
            return self.disk(segs) + SIDE
        return None

    def write_side(self, segs):
        sp = self.side(segs)
        if sp:
            tmp = os.path.join(os.path.dirname(sp), TMP_PREFIX + os.urandom(8).hex())
            with open(tmp, "w") as f:
                f.write(segs[-1])
            os.replace(tmp, sp)

    def drop_side(self, segs):
        sp = self.side(segs)
        if sp:
            try:
                os.remove(sp)
            except FileNotFoundError:
                pass

    def listdir(self, dpath):
        """[(real name, disk path)] for a directory, hiding temp files + sidecars"""
        out = []
        for n in os.listdir(dpath):
            p = os.path.join(dpath, n)
            if n.startswith(TMP_PREFIX):
                continue
            if n.startswith("~"):
                if n.endswith(SIDE):
                    continue
                try:
                    with open(p + SIDE) as f:
                        real = f.read()
                except OSError:
                    continue            # orphan (crash mid-write): hide it
                if disk_name(real) != n:
                    continue
                out.append((real, p))
            else:
                out.append((n, p))
        return out

    def cleanup(self):
        """remove temp files and orphan sidecars left by a crash"""
        for top in self.tops:
            base = os.path.join(self.root, top)
            for d, dirs, files in os.walk(base):
                for n in files:
                    p = os.path.join(d, n)
                    if n.startswith(TMP_PREFIX):
                        os.remove(p)
                    elif n.startswith("~") and n.endswith(SIDE) and not os.path.lexists(p[:-len(SIDE)]):
                        os.remove(p)
                for n in dirs:
                    if n.startswith(TMP_PREFIX):
                        shutil.rmtree(os.path.join(d, n), ignore_errors=True)


def http_date(ts):
    return email.utils.formatdate(ts, usegmt=True)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "vault-shim"
    store = None

    def log_message(self, fmt, *args):
        pass

    def address_string(self):
        return "unix"

    # ---------------------------------------------------------------- helpers
    def reply(self, code, body=b"", headers=None, ctype="text/plain"):
        self.send_response(code)
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        if body or code not in (204, 304):
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body and self.command != "HEAD":
            self.wfile.write(body)

    def drain(self):
        """read and discard any request body (keep-alive needs it consumed)"""
        for _ in self.body_chunks():
            pass

    def body_chunks(self):
        if self._body_done:
            return
        self._body_done = True
        te = self.headers.get("Transfer-Encoding", "").lower()
        if "chunked" in te:
            while True:
                line = self.rfile.readline(1024)
                if not line:
                    raise ConnectionError("eof in chunked body")
                size = int(line.split(b";")[0].strip() or b"0", 16)
                if size == 0:
                    while self.rfile.readline(1024) not in (b"\r\n", b"\n", b""):
                        pass        # trailers
                    return
                left = size
                while left:
                    b = self.rfile.read(min(CHUNK, left))
                    if not b:
                        raise ConnectionError("eof in chunk")
                    left -= len(b)
                    mark_activity()
                    yield b
                self.rfile.readline(1024)
        else:
            left = int(self.headers.get("Content-Length") or 0)
            while left:
                b = self.rfile.read(min(CHUNK, left))
                if not b:
                    raise ConnectionError("eof in body")
                left -= len(b)
                mark_activity()
                yield b

    def handle_one_request(self):
        self._body_done = False
        super().handle_one_request()

    def run(self, fn):
        mark_activity()
        if DEBUG:
            sys.stderr.write(f"{self.command} {self.path}\n{self.headers}")
            sys.stderr.flush()
        try:
            fn()
        except PermissionError:
            self.drain_quiet()
            self.reply(403)
        except FileNotFoundError:
            self.drain_quiet()
            self.reply(404)
        except (ConnectionError, BrokenPipeError):
            self.close_connection = True
        except Exception as e:     # only ciphertext paths could appear here
            sys.stderr.write(f"{time.strftime('%F %T')} {self.command} error: {type(e).__name__}: {e}\n")
            self.drain_quiet()
            try:
                self.reply(500)
            except Exception:
                self.close_connection = True

    def drain_quiet(self):
        try:
            self.drain()
        except Exception:
            self.close_connection = True

    # ---------------------------------------------------------------- methods
    def do_OPTIONS(self):
        self.run(lambda: (self.drain(), self.reply(200, headers={
            "DAV": "1, 2", "Allow": "OPTIONS, GET, HEAD, PUT, DELETE, MKCOL, MOVE, COPY, PROPFIND, PROPPATCH"})))

    def do_GET(self):
        self.run(self._get)

    def do_HEAD(self):
        self.run(self._get)

    def _get(self):
        self.drain()
        segs = self.store.segs(self.path)
        p = self.store.disk(segs)
        if os.path.isdir(p):
            return self.reply(200, b"", ctype="text/html")
        st = os.stat(p)
        size = st.st_size
        start, end = 0, size - 1
        code = 200
        rng = self.headers.get("Range", "")
        if rng.startswith("bytes=") and "," not in rng and size > 0:
            a, _, b = rng[6:].strip().partition("-")
            if a == "":
                n = int(b)
                start = max(0, size - n)
            else:
                start = int(a)
                if b != "":
                    end = min(int(b), size - 1)
            if start >= size or start > end:
                return self.reply(416, headers={"Content-Range": f"bytes */{size}"})
            code = 206
        self.send_response(code)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(max(0, end - start + 1)))
        self.send_header("Last-Modified", http_date(st.st_mtime))
        self.send_header("Accept-Ranges", "bytes")
        if code == 206:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        if self.command == "HEAD":
            return
        with open(p, "rb") as f:
            f.seek(start)
            left = end - start + 1
            while left > 0:
                b = f.read(min(CHUNK, left))
                if not b:
                    break
                self.wfile.write(b)
                left -= len(b)
                mark_activity()

    def do_PUT(self):
        self.run(self._put)

    def _put(self):
        segs = self.store.segs(self.path)
        if not segs or len(segs) < 2:
            self.drain()
            return self.reply(403)
        p = self.store.disk(segs)
        d = os.path.dirname(p)
        if not os.path.isdir(d):
            self.drain()
            return self.reply(409)
        if os.path.isdir(p):
            self.drain()
            return self.reply(405)
        existed = os.path.exists(p)
        tmp = os.path.join(d, TMP_PREFIX + os.urandom(8).hex())
        try:
            with open(tmp, "wb") as f:
                for b in self.body_chunks():
                    f.write(b)
                f.flush()
                os.fsync(f.fileno())
            mt = self.headers.get("X-OC-Mtime")
            if mt:
                t = float(mt)
                os.utime(tmp, (t, t))
            self.store.write_side(segs)     # sidecar first, then the file
            os.replace(tmp, p)
        except BaseException:
            try:
                os.remove(tmp)
            except OSError:
                pass
            raise
        hdr = {"X-OC-Mtime": "accepted"} if self.headers.get("X-OC-Mtime") else {}
        self.reply(204 if existed else 201, headers=hdr)

    def do_MKCOL(self):
        self.run(self._mkcol)

    def _mkcol(self):
        self.drain()
        segs = self.store.segs(self.path)
        if not segs:
            return self.reply(405)
        p = self.store.disk(segs)
        if os.path.lexists(p):
            return self.reply(405)
        if not os.path.isdir(os.path.dirname(p)):
            return self.reply(409)
        self.store.write_side(segs)
        os.mkdir(p)
        self.reply(201)

    def do_DELETE(self):
        self.run(self._delete)

    def _delete(self):
        self.drain()
        segs = self.store.segs(self.path)
        if len(segs) < 2:
            return self.reply(403)
        p = self.store.disk(segs)
        if os.path.isdir(p) and not os.path.islink(p):
            shutil.rmtree(p)
        else:
            os.remove(p)
        self.store.drop_side(segs)
        self.reply(204)

    def do_MOVE(self):
        self.run(lambda: self._move_copy(move=True))

    def do_COPY(self):
        self.run(lambda: self._move_copy(move=False))

    def _move_copy(self, move):
        self.drain()
        src = self.store.segs(self.path)
        dst = self.store.segs(self.headers.get("Destination", ""))
        if len(src) < 2 or len(dst) < 2:
            return self.reply(403)
        sp, dp = self.store.disk(src), self.store.disk(dst)
        if not os.path.lexists(sp):
            return self.reply(404)
        if not os.path.isdir(os.path.dirname(dp)):
            return self.reply(409)
        overwrite = self.headers.get("Overwrite", "T").upper() != "F"
        with self.store.lock:
            existed = os.path.lexists(dp)
            if existed and not overwrite:
                return self.reply(412)
            if sp == dp:
                return self.reply(204)
            if existed and os.path.isdir(dp) and not os.path.islink(dp):
                shutil.rmtree(dp)
            self.store.write_side(dst)
            if move:
                if existed and not os.path.isdir(dp):
                    os.replace(sp, dp)
                else:
                    os.rename(sp, dp)
                self.store.drop_side(src)
            elif os.path.isdir(sp):
                shutil.copytree(sp, dp)
            else:
                tmp = os.path.join(os.path.dirname(dp), TMP_PREFIX + os.urandom(8).hex())
                shutil.copy2(sp, tmp)
                os.replace(tmp, dp)
        self.reply(204 if existed else 201)

    def do_PROPPATCH(self):
        self.run(self._proppatch)

    def _proppatch(self):
        body = b"".join(self.body_chunks())
        segs = self.store.segs(self.path)
        p = self.store.disk(segs)
        if not os.path.lexists(p):
            return self.reply(404)
        # rclone sets modtime as <lastmodified>unix seconds</lastmodified> or an HTTP date
        import re
        m = re.search(rb"lastmodified[^>]*>([^<]+)<", body)
        if m:
            v = m.group(1).decode().strip()
            try:
                t = float(v)
            except ValueError:
                t = email.utils.parsedate_to_datetime(v).timestamp()
            os.utime(p, (t, t))
        href = escape(self.href(segs, os.path.isdir(p)))
        xml = ('<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">'
               f'<D:response><D:href>{href}</D:href><D:propstat><D:prop/>'
               '<D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response></D:multistatus>')
        self.reply(207, xml.encode(), ctype='application/xml; charset="utf-8"')

    def href(self, segs, isdir):
        h = "/" + "/".join(urllib.parse.quote(s, safe="") for s in segs)
        if isdir and not h.endswith("/"):
            h += "/"
        return h

    def entry(self, segs, p):
        st = os.stat(p)
        isdir = os.path.isdir(p)
        props = [f"<D:getlastmodified>{http_date(st.st_mtime)}</D:getlastmodified>"]
        if isdir:
            props.append("<D:resourcetype><D:collection/></D:resourcetype>")
        else:
            props.append("<D:resourcetype/>")
            props.append(f"<D:getcontentlength>{st.st_size}</D:getcontentlength>")
            props.append("<D:getcontenttype>application/octet-stream</D:getcontenttype>")
        return (f"<D:response><D:href>{escape(self.href(segs, isdir))}</D:href><D:propstat>"
                f"<D:prop>{''.join(props)}</D:prop><D:status>HTTP/1.1 200 OK</D:status>"
                "</D:propstat></D:response>")

    def do_PROPFIND(self):
        self.run(self._propfind)

    def _propfind(self):
        self.drain()
        segs = self.store.segs(self.path)
        p = self.store.disk(segs) if segs else self.store.root
        if not os.path.exists(p):
            return self.reply(404)
        depth = self.headers.get("Depth", "1")
        parts = [self.entry(segs, p)]
        if depth != "0" and os.path.isdir(p):
            if not segs:
                kids = [(t, os.path.join(self.store.root, t)) for t in sorted(self.store.tops)
                        if os.path.isdir(os.path.join(self.store.root, t))]
            else:
                kids = self.store.listdir(p)
            for name, kp in kids:
                try:
                    parts.append(self.entry(segs + [name], kp))
                except FileNotFoundError:
                    pass        # vanished meanwhile
        xml = ('<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">'
               + "".join(parts) + "</D:multistatus>")
        self.reply(207, xml.encode(), ctype='application/xml; charset="utf-8"')


class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True

    def get_request(self):
        req, _ = super().get_request()
        return req, ("unix", 0)


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    root, sock, tops = sys.argv[1], sys.argv[2], sys.argv[3:]
    Handler.store = Store(root, tops)
    Handler.store.cleanup()
    try:
        os.remove(sock)
    except FileNotFoundError:
        pass
    old = os.umask(0o077)
    srv = Server(sock, Handler)
    os.umask(old)
    os.chmod(sock, 0o600)
    try:
        srv.serve_forever()
    finally:
        try:
            os.remove(sock)
        except OSError:
            pass


if __name__ == "__main__":
    main()
