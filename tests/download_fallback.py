"""Recipe-labelled mirror keys, diagnostic filenames, and signed redirects."""
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
from urllib.parse import parse_qs, urlsplit

binary = Path(sys.argv[1]).resolve()
requests = []
payload = b"mirrored source archive\n"
chunk = bytes(range(256)) * 256
observed_stream = threading.Event()
class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass
    def do_GET(self):
        requests.append(self.path)
        path = urlsplit(self.path).path
        if path.startswith('/download/'):
            self.send_response(302)
            self.send_header('Location', '/signed-object?X-Amz-Signature=' + 'a' * 64)
            self.end_headers()
        elif path == '/unavailable':
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b'not the requested archive')
        elif path == '/signed-object':
            self.send_response(200)
            self.end_headers()
            self.wfile.write(payload)
        elif path in ('/large', '/truncated'):
            self.send_response(200)
            self.send_header('Content-Length', str(64 * len(chunk)))
            self.end_headers()
            self.wfile.write(chunk * 4)
            if path == '/large':
                # Confirm the destination receives data before the response finishes.
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    if (root / '|archive').stat().st_size >= len(chunk):
                        observed_stream.set()
                        break
                    time.sleep(0.01)
                for _ in range(60):
                    self.wfile.write(chunk)
        else:
            self.send_error(404)

with tempfile.TemporaryDirectory(prefix="ttrek-fallback-") as temporary, ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
    root = Path(temporary)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f'http://127.0.0.1:{server.server_port}'
    url = base + '/missing?version=1'
    digest = hashlib.sha256(url.encode()).hexdigest()
    filename = "nested/archive ' & $.tar.gz"
    env = dict(os.environ, TTREK_NO_UPDATE_CHECK='1', TTREK_TEST_DOWNLOAD_ROOT=base + '/download')
    def run(*args, ok=True):
        result = subprocess.run([binary, *args], cwd=root, env=env, text=True, capture_output=True, timeout=30)
        assert (result.returncode == 0) == ok, (args, result.stdout, result.stderr)
        return result
    output = root / 'archive'
    # A single response larger than trequests' callback queue must stream in full.
    run('download', base.split('://', 1)[1] + '/large', '|archive')
    assert observed_stream.is_set() and (root / '|archive').read_bytes() == chunk * 64
    failed = run('download', base + '/truncated', output, ok=False)
    assert 'error while downloading' in failed.stderr and not output.exists()
    requests.clear()
    run('download', url, output, 'example-1.0.0', filename)
    assert output.read_bytes() == payload
    mirrored = [urlsplit(path) for path in requests if path.startswith('/download/')]
    assert len(mirrored) == 1 and mirrored[0].path == '/download/example-1.0.0-' + digest + '.archive'
    assert parse_qs(mirrored[0].query) == {'filename': [filename]}
    requests.clear()
    run('download', url, output, 'example-1.0.0')
    assert any(path == '/download/example-1.0.0-' + digest + '.archive' for path in requests)
    requests.clear()
    run('download', url, output, '../bad', ok=False)
    assert not requests
    url = base + '/unavailable'
    digest = hashlib.sha256(url.encode()).hexdigest()
    pin = hashlib.sha256(payload).hexdigest()
    run('download', '-sha256', pin, url, output, 'example-1.0.0', filename)
    assert output.read_bytes() == payload
    failure = run('download', '-sha256', '0' * 64, url, output, 'example-1.0.0', ok=False)
    assert pin in failure.stderr and '0' * 64 in failure.stderr
    assert output.read_bytes() == payload and not list(root.glob('.ttrek-download-*'))
    registry = root / 'registry/example/1.0.0'
    registry.mkdir(parents=True)
    (registry / 'ttrek.json').write_text(json.dumps({'name': 'example', 'version': '1.0.0', 'dependencies': {}, 'build': {'default': [
        {'cmd': 'download', 'url': url, 'filename': filename, 'sha256': pin}]}}))
    run('init', '-y', '-registry', str(root / 'registry'))
    for shell in ('sh', 'bash'):
        requests.clear()
        directory = root / shell
        directory.mkdir()
        script = directory / 'build.sh'
        script.write_text(run('gen-script', '-shell', shell, 'example@1.0.0').stdout)
        result = subprocess.run([shell, script], env=env, text=True, capture_output=True, timeout=30)
        assert result.returncode == 0, (result.stdout, result.stderr)
        assert (directory / 'build/download' / filename).read_bytes() == payload
        mirrored = [urlsplit(path) for path in requests if path.startswith('/download/')]
        assert len(mirrored) == 1 and parse_qs(mirrored[0].query) == {'filename': [filename]}
        # Both endpoints return HTTP 200 but neither matches the new expected pin.
        script.write_text(script.read_text().replace(pin, '0' * 64))
        result = subprocess.run([shell, script], env=env, text=True, capture_output=True, timeout=30)
        assert result.returncode and (directory / 'build/download' / filename).read_bytes() == payload
    server.shutdown()
print('fallback: recipe/URL SHA-256 keys, filename encoding, redirects, native/Bash/sh passed')
