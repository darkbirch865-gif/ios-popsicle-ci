import socket, sys
cmd = ' '.join(sys.argv[1:])
s = socket.create_connection(('127.0.0.1', 4444), timeout=10)
s.settimeout(1)
try: s.recv(65536)
except Exception: pass
s.sendall((cmd + '\n').encode())
data = b''
s.settimeout(2)
try:
    while True:
        b = s.recv(65536)
        if not b: break
        data += b
except Exception:
    pass
print(data.decode(errors='replace'))
