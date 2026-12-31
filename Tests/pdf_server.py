"""Loopback-only HTTP range fixture for the simulated reader."""
import re
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

def document():
    data = bytearray(b"%PDF-1.4\n")
    offsets = []
    def obj(value):
        offsets.append(len(data))
        data.extend(f"{len(offsets)} 0 obj\n{value}\nendobj\n".encode())
    obj("<< /Type /Catalog /Pages 2 0 R >>")
    obj("<< /Type /Pages /Count 3 /Kids [3 0 R 5 0 R 7 0 R] >>")
    for i, color in enumerate(["1 0 0", "0 1 0", "0 0 1"]):
        obj(f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 800] /Resources << >> /Contents {4+i*2} 0 R >>")
        data.extend(b"% padding\n" * 54000)
        stream = f"{color} rg 0 0 400 800 re f\n"
        obj(f"<< /Length {len(stream)} >>\nstream\n{stream}endstream")
    start = len(data)
    data.extend(b"xref\n0 9\n0000000000 65535 f \n")
    for offset in offsets:
        data.extend(f"{offset:010} 00000 n \n".encode())
    data.extend(f"trailer\n<< /Size 9 /Root 1 0 R >>\nstartxref\n{start}\n%%EOF\n".encode())
    return data

pdf = document()
class Handler(BaseHTTPRequestHandler):
    def do_HEAD(self):
        self.send_response(200)
        self.send_header("Content-Length", str(len(pdf)))
        self.end_headers()

    def do_GET(self):
        match = re.fullmatch(r"bytes=(\d+)-(\d+)", self.headers.get("Range", ""))
        if not match:
            self.send_error(416)
            return
        start, end = map(int, match.groups())
        if not 0 <= start <= end < len(pdf):
            self.send_error(416)
            return
        self.send_response(206)
        self.send_header("Content-Type", "application/pdf")
        self.send_header("Content-Range", f"bytes {start}-{end}/{len(pdf)}")
        self.send_header("Content-Length", str(end-start+1))
        self.end_headers()
        self.wfile.write(pdf[start:end+1])

ThreadingHTTPServer(("127.0.0.1", 18934), Handler).serve_forever()
