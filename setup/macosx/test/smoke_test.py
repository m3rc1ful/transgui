#!/usr/bin/env python3
"""Starts the app against a fake Transmission daemon and checks that it connects.

usage: smoke_test.py <path to transgui binary or .app> <output dir>

The daemon is HTTPS with a self-signed certificate, so this also proves that
the app can load OpenSSL. A magnet link is sent to the running app as well.
"""
import glob
import http.server
import json
import os
import ssl
import subprocess
import sys
import threading
import time

target, out = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
is_app = target.endswith(".app")
binary = target + "/Contents/MacOS/transgui" if is_app else target
home = os.path.join(out, "home")
os.makedirs(home, exist_ok=True)

MAGNET = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=smoke"
SESSION = "smoke-session"
seen = []
added = []
dropped = []
logins = []

TORRENT = {
    "id": 1, "name": "smoke-test.iso", "status": 4, "error": 0, "errorString": "",
    "announceResponse": "", "recheckProgress": 0, "sizeWhenDone": 1000000,
    "leftUntilDone": 250000, "haveValid": 750000, "haveUnchecked": 0,
    "rateDownload": 1000, "rateUpload": 100, "uploadedEver": 5000,
    "downloadedEver": 750000, "uploadRatio": 0.5, "trackers": [], "trackerStats": [],
    "peersSendingToUs": 1, "peersGettingFromUs": 0, "metadataPercentComplete": 1,
    "addedDate": 1700000000, "doneDate": 0, "activityDate": 1700000000,
    "seederCount": 1, "leecherCount": 1, "bandwidthPriority": 0, "queuePosition": 0,
    "downloadDir": "/downloads", "isPrivate": False, "labels": [], "eta": 250,
    "totalSize": 1000000, "peersConnected": 1, "webseedsSendingToUs": 0,
    "pieces": "8A==", "pieceCount": 8, "pieceSize": 125000, "comment": "", "creator": "",
    "hashString": "0" * 40, "magnetLink": "magnet:?xt=urn:btih:" + "0" * 40,
    "corruptEver": 0, "dateCreated": 1700000000, "nextAnnounceTime": 0,
    "downloadLimit": 0, "downloadLimitMode": 0, "downloadLimited": False,
    "uploadLimit": 0, "uploadLimitMode": 0, "uploadLimited": False,
    "maxConnectedPeers": 50, "seeders": 1, "leechers": 1,
    "secondsDownloading": 60, "secondsSeeding": 0,
    "files": [{"name": "smoke/" + name, "length": 250000, "bytesCompleted": done} for name, done in
              (("a/1.iso", 250000), ("b/2.iso", 250000), ("b/3.iso", 187500), ("readme.txt", 62500))],
    "priorities": [0, 1, -1, 0], "wanted": [1, 1, 1, 0],
}
TORRENTS = [TORRENT] + [
    dict(TORRENT, id=i, name=name, status=status, leftUntilDone=left, haveValid=1000000 - left,
         rateDownload=0, error=error, errorString="Tracker error" if error else "")
    for i, name, status, left, error in (
        (2, "finished-and-seeding.iso", 6, 0, 0), (3, "stopped.iso", 0, 900000, 0),
        (4, "waiting-in-the-queue.iso", 3, 1000000, 0), (5, "broken.iso", 4, 600000, 3))]
SESSION_INFO = {
    "rpc-version": 17, "rpc-version-minimum": 14, "version": "4.0.6 (smoke)",
    "download-dir": "/downloads", "alt-speed-enabled": False,
    "alt-speed-down": 50, "alt-speed-up": 50, "blocklist-enabled": False, "download-dir-free-space": 10**12,
    "speed-limit-down": 100, "speed-limit-down-enabled": False,
    "speed-limit-up": 100, "speed-limit-up-enabled": False, "peer-limit-per-torrent": 50,
}
STATS = {k: {"uploadedBytes": 1, "downloadedBytes": 1, "filesAdded": 1, "sessionCount": 1,
             "secondsActive": 1} for k in ("cumulative-stats", "current-stats")}
STATS.update(activeTorrentCount=1, pausedTorrentCount=0, torrentCount=1,
             downloadSpeed=1000, uploadSpeed=100)


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    last_reply = None

    def log_message(self, *args):
        pass

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        # Apache closes idle connections after 5 seconds, at times just when the next request arrives.
        if self.last_reply and time.time() - self.last_reply > 1.5:
            dropped.append(json.loads(body)["method"])
            self.close_connection = True
            return
        if self.headers.get("X-Transmission-Session-Id") != SESSION:
            logins.append(time.time())
            return self.reply(409, b"")
        req = json.loads(body)
        method = req["method"]
        seen.append(method)
        if method == "torrent-add":
            added.append(req["arguments"].get("filename"))
        args = {"session-get": SESSION_INFO, "session-stats": STATS,
                "free-space": {"path": "/downloads", "size-bytes": 10**12},
                "torrent-add": {"torrent-added": {"id": 1, "name": "smoke", "hashString": "0" * 40}},
                "torrent-get": {"torrents": ["TORRENT"]}}.get(method, {})
        reply = json.dumps({"result": "success", "arguments": args, "tag": req.get("tag")})
        if method == "torrent-get":
            # Like Transmission: only the requested fields, and twice if requested twice.
            fields = [f for f in req["arguments"]["fields"] if f in TORRENT]
            torrents = ["{" + ", ".join(json.dumps(f) + ": " + json.dumps(t[f]) for f in fields) + "}"
                        for t in TORRENTS if t["id"] in req["arguments"].get("ids", [t["id"]])]
            reply = reply.replace('"TORRENT"', ", ".join(torrents))
        self.reply(200, reply.encode())

    def reply(self, code, data):
        self.send_response(code)
        self.send_header("X-Transmission-Session-Id", SESSION)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
        self.last_reply = time.time()


def wait_for(what, check, timeout=25):
    end = time.time() + timeout
    while time.time() < end:
        if check():
            print("ok:", what)
            return True
        if app.poll() is not None:
            print("FAIL: app exited with code", app.returncode)
            return False
        time.sleep(0.5)
    print("FAIL: timed out:", what, "- requests seen:", seen)
    return False


# The first few exceptions with their call stacks, then the state at the crash.
LLDB_SCRIPT = """settings set interpreter.stop-command-source-on-error false
breakpoint set -n FPC_RAISEEXCEPTION -C "bt 25" -G true
run
bt 40
register read
memory read --format address --size 8 --count 400 --force "$sp - 1600"
thread backtrace all -c 12
kill
quit
"""


def print_crash_report():
    """Prints what macOS recorded about the crash; the report appears a bit later."""
    pattern = os.path.expanduser("~/Library/Logs/DiagnosticReports/transgui*.ips")
    end = time.time() + 40
    while not glob.glob(pattern) and time.time() < end:
        time.sleep(1)
    time.sleep(2)
    for path in glob.glob(pattern)[-1:]:
        with open(path) as f:
            f.readline()
            report = json.load(f)
        print({k: report.get(k) for k in ("exception", "termination", "asi", "faultingThread")})
        images = report.get("usedImages", [])
        for frame in report["threads"][report.get("faultingThread", 0)]["frames"][:60]:
            print("  ", images[frame["imageIndex"]].get("name"), hex(frame["imageOffset"]),
                  frame.get("symbol", ""))
        print("bottom of the stack:")
        for frame in report["threads"][report.get("faultingThread", 0)]["frames"][-40:]:
            print("  ", images[frame["imageIndex"]].get("name"), hex(frame["imageOffset"]),
                  frame.get("symbol", ""))
    print("requests seen:", seen)
    for use_ssl in (1, 0):
        print("running it again in the debugger, UseSSL =", use_ssl, flush=True)
        del seen[:]
        write_config(use_ssl)
        script = os.path.join(out, "lldb.txt")
        with open(script, "w") as f:
            f.write(LLDB_SCRIPT)
        # With no crash the app keeps running, so a timeout is the good outcome.
        proc = subprocess.Popen(["lldb", "--batch", "-s", script, "--", binary, "--home=" + home],
                                stdin=subprocess.DEVNULL)
        try:
            proc.wait(75)
        except subprocess.TimeoutExpired:
            print("still running")
            subprocess.run(["pkill", "-9", "-f", binary])
            proc.kill()
        print("requests seen:", seen, flush=True)


pem = os.path.join(out, "cert.pem")
subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
                "-subj", "/CN=localhost", "-keyout", pem, "-out", pem + ".crt"],
               check=True, stderr=subprocess.DEVNULL)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(pem + ".crt", pem)
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
server.socket = ctx.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
plain_server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
for s in (server, plain_server):
    threading.Thread(target=s.serve_forever, daemon=True).start()


def write_config(use_ssl):
    port = (server if use_ssl else plain_server).server_port
    with open(os.path.join(home, "transgui.ini"), "w") as f:
        f.write(f"""[Hosts]
Count=1
Host1=smoke
CurHost=smoke
[Connection.smoke]
Host=127.0.0.1
Port={port}
UseSSL={use_ssl}
[MainForm]
FirstRun=0
[Interface]
AskCheckNewVersion=0
RefreshInterval=8
LinksFromClipboard=0
""")


def screenshot(name):
    if sys.platform == "darwin":
        subprocess.run(["screencapture", "-x", os.path.join(out, name + ".png")])


def set_dark(dark):
    """Switches the whole system, so this also tests the switch in the running app."""
    subprocess.run(["osascript", "-e", 'tell application "System Events" to tell appearance '
                    "preferences to set dark mode to " + str(dark).lower()], timeout=20)


def keystroke(keys, name):
    """Presses the keys in the app and takes a screenshot of the result."""
    script = 'tell application "System Events" to ' + keys
    subprocess.run(["osascript", "-e", script], timeout=20)
    time.sleep(3)
    screenshot(name)


write_config(1)

log = open(os.path.join(out, "app.log"), "w")
app = subprocess.Popen([binary, "--home=" + home], stdout=log, stderr=log)
try:
    # List, details, list again. An error while handling a reply stops the refresh.
    ok = wait_for("torrent list fetched over HTTPS", lambda: seen.count("torrent-get") >= 3)
    if sys.platform == "darwin":
        time.sleep(3)
        screenshot("main")
    if ok:
        if is_app:
            subprocess.run(["open", "-a", target, MAGNET], check=True)
        else:
            # a second instance hands the link to the running one
            subprocess.run([binary, "--home=" + home, MAGNET], timeout=20, check=True)
        ok = wait_for("magnet link added", lambda: MAGNET in added, 12)
        # An error dialog after adding would stop the refresh.
        count = seen.count("torrent-get")
        ok = ok and wait_for("list still refreshes", lambda: seen.count("torrent-get") > count + 1, 45)
        # A connection that the server closed must not show up as a connection error.
        if ok and not (dropped and len(logins) == 1):
            print("FAIL: dropped", dropped, "and connected", len(logins), "times")
            ok = False
        # The app removes the torrent again if its add dialog fails to open.
        if ok and "torrent-remove" in seen:
            print("FAIL: the add dialog failed")
            ok = False
    screenshot("magnet")
    ok = ok and app.poll() is None
finally:
    if app.poll() is None:
        app.kill()
        app.wait()
    log.close()
    print(open(log.name).read(), flush=True)
    if sys.platform == "darwin" and app.returncode not in (0, -9):
        print_crash_report()


def take_screenshots():
    """Shows more of the interface. Only for people to look at, so it can't fail the test."""
    time.sleep(8)
    subprocess.run(["osascript", "-e", 'tell application "System Events" to set frontmost of '
                    'process "transgui" to true'], timeout=20)
    set_dark(True)
    time.sleep(5)
    screenshot("dark")
    keystroke('keystroke "," using command down', "dark-settings")
    set_dark(False)
    time.sleep(4)
    screenshot("light-settings")
    keystroke('key code 53', "light")
    keystroke('keystroke "f" using command down', "light")
    keystroke('keystroke "stop"', "search")


if sys.platform == "darwin" and ok:
    write_config(1)
    with open(os.path.join(out, "screenshots.log"), "w") as log:
        app = subprocess.Popen([binary, "--home=" + home], stdout=log, stderr=log)
        try:
            take_screenshots()
        except subprocess.TimeoutExpired:
            print("could not control the app")
        finally:
            app.kill()
            app.wait()
    print(open(log.name).read(), flush=True)
sys.exit(0 if ok else 1)
