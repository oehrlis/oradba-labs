#!/usr/bin/env python3
"""Browser login (auth code + PKCE, http://localhost redirect) for a public Entra client app.

Writes the access token to a token file for TOKEN_AUTH=OAUTH clients that cannot open a browser themselves
(Toad for Oracle on macOS runs under Wine: ORA-25722). Sanitized lab reference, evidence row 23.

Environment: ENTRA_TENANT_ID, ENTRA_CLIENT_ID, ENTRA_DB_APP_ID_URI, optional ENTRA_LOGIN_HINT,
ENTRA_TOKEN_DIR (default ~/.oracle/entra-lab/token). Run with python3 -I, standard library only."""
import base64, hashlib, http.server, json, os, secrets, sys, urllib.parse, urllib.request, webbrowser

TENANT = os.environ["ENTRA_TENANT_ID"]
CLIENT = os.environ["ENTRA_CLIENT_ID"]
SCOPE = "openid profile " + os.environ["ENTRA_DB_APP_ID_URI"] + "/session:scope:connect"
PORT = 8765
REDIRECT = f"http://localhost:{PORT}"
OUT = os.path.expanduser(os.environ.get("ENTRA_TOKEN_DIR", "~/.oracle/entra-lab/token"))
BASE = f"https://login.microsoftonline.com/{TENANT}/oauth2/v2.0"

verifier = secrets.token_urlsafe(64)
challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
state = secrets.token_urlsafe(16)
result = {}


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        if "code" not in q and "error" not in q:
            self.send_response(404); self.end_headers(); return
        result.update({k: v[0] for k, v in q.items()})
        self.send_response(200); self.send_header("Content-Type", "text/plain; charset=utf-8"); self.end_headers()
        self.wfile.write(b"Login received - you can close this tab.")

    def log_message(self, *args):
        pass


srv = http.server.HTTPServer(("127.0.0.1", PORT), Handler)
url = BASE + "/authorize?" + urllib.parse.urlencode({
    "client_id": CLIENT, "response_type": "code", "redirect_uri": REDIRECT, "scope": SCOPE,
    "code_challenge": challenge, "code_challenge_method": "S256", "state": state,
    "login_hint": os.environ.get("ENTRA_LOGIN_HINT", ""), "prompt": "select_account"})
print("Opening browser for the Entra login ...", flush=True)
webbrowser.open(url)
while not result:
    srv.handle_request()

if result.get("state") != state:
    sys.exit("ERROR: state mismatch")
if "error" in result:
    sys.exit(f"ERROR: {result.get('error')}: {result.get('error_description')}")

body = urllib.parse.urlencode({
    "client_id": CLIENT, "grant_type": "authorization_code", "code": result["code"],
    "redirect_uri": REDIRECT, "code_verifier": verifier, "scope": SCOPE}).encode()
try:
    tok = json.load(urllib.request.urlopen(BASE + "/token", body))
except urllib.error.HTTPError as e:
    sys.exit(f"ERROR: token request failed: {e.read().decode()}")

os.makedirs(OUT, mode=0o700, exist_ok=True)
path = os.path.join(OUT, "token")
fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w") as f:
    f.write(tok["access_token"])
claims = json.loads(base64.urlsafe_b64decode(tok["access_token"].split(".")[1] + "=="))
print(f"token written: {path}, upn={claims.get('upn')}, aud={claims.get('aud')}, expires_in={tok.get('expires_in')}s")
