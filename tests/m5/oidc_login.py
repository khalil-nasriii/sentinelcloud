#!/usr/bin/env python3
"""Headless browser for the lab tests: logs in through Keycloak's real login PAGES (browser flow,
including the conditional OTP form), like a person would. No password grant.

  oidc_login.py token  <user> [--no-otp]   Authorization Code + PKCE for client "kubernetes"; prints the
                                            token response JSON. Exit 3 if the flow stopped at the OTP form.
  oidc_login.py follow <url> <user>        Completes a login that kubelogin started (url = kubelogin's
                                            local http://localhost:8000 page); kubelogin receives the code.

Secrets come from ~/.sentinelcloud/keycloak/users.json and are never printed."""
import base64, hashlib, hmac, html.parser, http.cookiejar, json, os, secrets, ssl, struct, sys, time
import urllib.error, urllib.parse, urllib.request

ISSUER = os.environ.get("OIDC_ISSUER", "https://localhost:8443/realms/sentinel")
REDIRECT = "http://localhost:8000"
USERS = json.load(open(os.path.expanduser("~/.sentinelcloud/keycloak/users.json")))
CTX = ssl.create_default_context(cafile=os.path.expanduser("~/.sentinelcloud/sentinel-root-ca.crt"))


class Forms(html.parser.HTMLParser):
    def __init__(self):
        super().__init__(); self.forms = []; self.cur = None
    def handle_starttag(self, tag, a):
        a = dict(a)
        if tag == "form":
            self.cur = {"id": a.get("id", ""), "action": html.unescape(a.get("action", "")), "fields": {}}
            self.forms.append(self.cur)
        elif tag == "input" and self.cur is not None and a.get("name"):
            self.cur["fields"][a["name"]] = a.get("value", "")


class StopAtRedirect(urllib.request.HTTPRedirectHandler):
    """Follow redirects, but stop at the client's redirect URI when we are the client ("token" mode)."""
    stop = False
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if self.stop and newurl.startswith(REDIRECT):
            raise Landed(newurl)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


class Landed(Exception):
    pass


def totp(seed, skew=0):
    c = int(time.time()) // 30 + skew
    h = hmac.new(seed.encode(), struct.pack(">Q", c), hashlib.sha1).digest()
    o = h[-1] & 0x0F
    return f"{(struct.unpack('>I', h[o:o + 4])[0] & 0x7FFFFFFF) % 1000000:06d}"


def browser(stop_at_redirect):
    r = StopAtRedirect(); r.stop = stop_at_redirect
    return urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()),
                                       urllib.request.HTTPSHandler(context=CTX), r)


def page(op, url, data=None):
    body = urllib.parse.urlencode(data).encode() if data is not None else None
    with op.open(url, body, timeout=20) as resp:
        return resp.geturl(), resp.read().decode("utf-8", "replace")


def login(op, start, user, use_otp=True):
    """Drive the login pages from `start`. Returns the final URL; raises Landed in token mode."""
    u = USERS[user]
    url, body = page(op, start)
    for _ in range(4):
        p = Forms(); p.feed(body)
        form = next((f for f in p.forms if f["id"] in ("kc-form-login", "kc-otp-login-form")), None)
        if form is None:
            return url                                    # left Keycloak (kubelogin's "authenticated" page)
        fields = dict(form["fields"])
        if form["id"] == "kc-form-login":
            fields.update(username=user, password=u["password"])
        else:
            if not use_otp:
                print("stopped at the OTP form: a second factor is required", file=sys.stderr); sys.exit(3)
            if not u.get("totp_secret"):
                print("OTP asked but the user has no seed", file=sys.stderr); sys.exit(4)
            if "invalid" in body.lower() or "already" in body.lower():
                time.sleep(31 - time.time() % 30)         # code used in this window (replay protection)
            fields["otp"] = totp(u["totp_secret"])
        url, body = page(op, form["action"], fields)
    print("login did not finish (still on a Keycloak form)", file=sys.stderr); sys.exit(5)


def token_mode(user, use_otp):
    verifier = secrets.token_urlsafe(48)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    state = secrets.token_urlsafe(16)
    q = urllib.parse.urlencode({"client_id": "kubernetes", "response_type": "code", "scope": "openid",
                                "redirect_uri": REDIRECT, "state": state, "login_hint": user,
                                "code_challenge": challenge, "code_challenge_method": "S256"})
    op = browser(True)
    try:
        login(op, f"{ISSUER}/protocol/openid-connect/auth?{q}", user, use_otp)
        print("no authorization code returned", file=sys.stderr); sys.exit(6)
    except Landed as e:
        back = urllib.parse.parse_qs(urllib.parse.urlparse(str(e)).query)
    if back.get("state") != [state] or "code" not in back:
        print(f"bad redirect: {sorted(back)}", file=sys.stderr); sys.exit(7)
    data = {"grant_type": "authorization_code", "client_id": "kubernetes", "code": back["code"][0],
            "redirect_uri": REDIRECT, "code_verifier": verifier}
    _, body = page(browser(False), f"{ISSUER}/protocol/openid-connect/token", data)
    print(body)


if __name__ == "__main__":
    mode = sys.argv[1]
    if mode == "token":
        token_mode(sys.argv[2], "--no-otp" not in sys.argv)
    elif mode == "follow":
        final = login(browser(False), sys.argv[2], sys.argv[3])
        print(f"login finished at {urllib.parse.urlparse(final).netloc or final}")
    else:
        sys.exit(__doc__)
