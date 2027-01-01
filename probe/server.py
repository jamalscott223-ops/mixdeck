import http.server,os,re
class H(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        p=self.path.split('?')[0].lstrip('/')
        try: d=open(p,'rb').read()
        except OSError: return self.send_error(404)
        m=re.match(r'bytes=(\d+)-(\d*)',self.headers.get('Range','')); a,b=0,len(d)-1
        if m: a=int(m[1]); b=min(int(m[2] or b),b)
        self.send_response(206 if m else 200)
        self.send_header('Content-Type','video/mp4' if p.endswith('mp4') else 'text/html'); self.send_header('Accept-Ranges','bytes')
        if m: self.send_header('Content-Range','bytes %d-%d/%d'%(a,b,len(d)))
        self.send_header('Content-Length',str(b-a+1)); self.send_header('Access-Control-Allow-Origin','*'); self.end_headers()
        try: self.wfile.write(d[a:b+1])
        except OSError: pass
    def log_message(self,*a): pass
os.chdir(os.path.dirname(os.path.abspath(__file__)))
http.server.ThreadingHTTPServer(('127.0.0.1',8099),H).serve_forever()
