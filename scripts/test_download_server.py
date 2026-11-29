#!/usr/bin/env python3
"""Local fixture: TABNEST_DOWNLOAD_TEST_URL=http://127.0.0.1:18765 swift test."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get('Content-Length', '0')))
        if body != b'token=export' or 'downloadSession=ok' not in self.headers.get('Cookie', ''):
            self.send_error(403)
            return
        if self.path == '/redirect':
            self.send_response(307)
            self.send_header('Location', '/attachment')
            self.end_headers()
            return
        payload = b'authenticated POST export'
        self.send_response(200)
        self.send_header('Content-Type', 'text/plain')
        self.send_header('Content-Disposition', 'attachment; filename="export.txt"')
        self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


ThreadingHTTPServer(('127.0.0.1', 18765), Handler).serve_forever()
