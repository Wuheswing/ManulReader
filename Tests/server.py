from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import re
data = bytearray(b"%PDF-1.4\n")
offsets = []
def obj(text):
    offsets.append(len(data))
    data.extend(f"{len(offsets)} 0 obj\n{text}\nendobj\n".encode())
obj("<< /Type /Catalog /Pages 2 0 R >>")
obj("<< /Type /Pages /Count 5 /Kids [3 0 R 5 0 R 7 0 R 9 0 R 11 0 R] >>")
for i,content in enumerate(["1 0 0 rg 0 0 500 700 re f","1 0 1 rg 0 0 500 700 re f","1 0 0 rg 0 0 500 700 re f","0 0 1 rg 0 0 500 700 re f 0 1 0 rg 500 0 500 700 re f","1 0 1 rg 0 0 500 700 re f"]):
    obj(f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {1000 if i==3 else 500} 700] /Resources << >> /Contents {4+i*2} 0 R >>")
    data.extend(b"% filler\n"*91000)
    obj(f"<< /Length {len(content)+1} >>\nstream\n{content}\nendstream")
start=len(data)
data.extend(b"xref\n0 13\n0000000000 65535 f \n")
for offset in offsets:
    data.extend(f"{offset:010} 00000 n \n".encode())
data.extend(f"trailer\n<< /Size 13 /Root 1 0 R >>\nstartxref\n{start}\n%%EOF\n".encode())

class PDF(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path=="/size":
            self.send_response(200)
            self.end_headers()
            self.wfile.write(str(len(data)).encode())
            return
        m=re.fullmatch(r'bytes=(\d+)-(\d+)', self.headers.get('Range',''))
        if not m:
            self.send_error(416)
            return
        a,b=map(int,m.groups())
        self.send_response(206)
        self.send_header('Content-Range',f'bytes {a}-{b}/{len(data)}')
        self.send_header('Content-Type','application/pdf')
        self.send_header('Content-Length',str(b-a+1))
        self.end_headers()
        self.wfile.write(data[a:b+1])
ThreadingHTTPServer(('127.0.0.1',18772),PDF).serve_forever()
