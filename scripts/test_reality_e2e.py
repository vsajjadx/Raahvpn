#!/usr/bin/env python3
"""Real, local VLESS/Reality HTTPS exchange with generated Raah configurations.

No external servers, credentials, TUN or OS route changes are used. Set
RAAH_SING_BOX_CHECK to the pinned 1.14.4 core and RAAH_DART to the Dart binary.
"""
import http.client
import http.server
import json
import os
from pathlib import Path
import shutil
import socket
import ssl
import subprocess
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

CORE = os.environ.get("RAAH_SING_BOX_CHECK")
DART = os.environ.get("RAAH_DART") or shutil.which("dart")
XRAY = os.environ.get("RAAH_XRAY")
GENERATOR = Path(__file__).with_name("generate_reality_fixture.dart")
PACKAGE_CONFIG = GENERATOR.parent.parent / ".dart_tool/package_config.json"
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))
UUID = "11111111-1111-4111-8111-111111111111"


def unused_port():
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        return listener.getsockname()[1]


class HTTPSFixture(http.server.BaseHTTPRequestHandler):
    def do_HEAD(self):
        self.send_response(204)
        self.end_headers()

    def log_message(self, *args):
        pass


class TLSFixtureServer(http.server.ThreadingHTTPServer):
    def __init__(self, address, handler, context):
        self.tls_context = context
        super().__init__(address, handler)

    def finish_request(self, request, client_address):
        # Handshake in the worker, not accept(): an intentionally invalid
        # Reality client must not stall the listener or fixture shutdown.
        request.settimeout(10)
        try:
            with self.tls_context.wrap_socket(request, server_side=True) as secured:
                super().finish_request(secured, client_address)
        except (OSError, ssl.SSLError):
            pass


def request(url):
    return OPENER.open(urllib.request.Request(url, headers={"Authorization": "Bearer fixture"}), timeout=7)


def ready(process, port):
    until = time.monotonic() + 5
    while time.monotonic() < until:
        if process.poll() is not None:
            raise AssertionError("Fixture core exited before readiness")
        try:
            with request(f"http://127.0.0.1:{port}/version") as response:
                assert response.status == 200
                return
        except urllib.error.URLError:
            time.sleep(0.05)
    raise AssertionError("Fixture controller did not start")


def stop(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


def run():
    if not CORE or not DART:
        raise SystemExit("Set RAAH_SING_BOX_CHECK and RAAH_DART (or put dart on PATH).")
    version = subprocess.check_output([CORE, "version"], text=True)
    assert version.splitlines()[0] == "sing-box version 1.14.4", "Use the pinned engine"
    with tempfile.TemporaryDirectory(prefix="raah-reality-fixture-") as temporary:
        directory = Path(temporary)
        cert, key = directory / "cert.pem", directory / "key.pem"
        subprocess.run([
            "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", str(key), "-out", str(cert), "-days", "1", "-subj", "/CN=localhost",
            "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1",
        ], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_3
        context.set_ecdh_curve("X25519")
        context.set_alpn_protocols(["h2", "http/1.1"])
        context.load_cert_chain(cert, key)
        https = TLSFixtureServer(("127.0.0.1", 0), HTTPSFixture, context)
        thread = threading.Thread(target=https.serve_forever, daemon=True)
        thread.start()
        keys = dict(line.split(": ", 1) for line in subprocess.check_output(
            [CORE, "generate", "reality-keypair"], text=True).splitlines())
        processes = []
        try:
            for flow in ["", "xtls-rprx-vision"]:
                vpn_port = unused_port()
                server = {
                    "log": {"level": "warn"},
                    "inbounds": [{"type": "vless", "listen": "127.0.0.1", "listen_port": vpn_port,
                        "users": [{"uuid": UUID, "flow": flow}],
                        "tls": {"enabled": True, "server_name": "localhost", "reality": {
                            "enabled": True, "private_key": keys["PrivateKey"], "short_id": ["12345678"],
                            "handshake": {"server": "127.0.0.1", "server_port": https.server_port}}}}],
                    "outbounds": [{"type": "direct", "tag": "direct"}],
                }
                if XRAY:
                    server = {
                        "log": {"loglevel": "warning"},
                        "inbounds": [{"listen": "127.0.0.1", "port": vpn_port, "protocol": "vless",
                            "settings": {"clients": [{"id": UUID, "flow": flow}], "decryption": "none"},
                            "streamSettings": {"network": "raw", "security": "reality", "realitySettings": {
                                "target": f"127.0.0.1:{https.server_port}", "serverNames": ["localhost"],
                                "privateKey": keys["PrivateKey"], "shortIds": ["12345678"]}}}],
                        # Xray 26.11 blocks private destinations by default. Permit only
                        # this fixture's local HTTPS destination in its test-only server.
                        "outbounds": [{"protocol": "freedom", "settings": {"finalRules": [
                            {"action": "allow", "ip": ["127.0.0.1/32"], "port": https.server_port}]}}],
                    }
                server_file = directory / "server.json"
                server_file.write_text(json.dumps(server))
                server_process = subprocess.Popen([XRAY or CORE, "run", "-c", str(server_file)],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                processes.append(server_process)
                if XRAY:
                    # Validate the camouflage fixture with the official native client
                    # first. This also warms Xray's post-handshake record cache.
                    http_port = unused_port()
                    native_config = {
                        "log": {"loglevel": "warning"},
                        "inbounds": [{"listen": "127.0.0.1", "port": http_port, "protocol": "http"}],
                        "outbounds": [{"protocol": "vless", "settings": {"vnext": [{
                            "address": "127.0.0.1", "port": vpn_port,
                            "users": [{"id": UUID, "encryption": "none", "flow": flow}]}]},
                            "streamSettings": {"network": "raw", "security": "reality", "realitySettings": {
                                "serverName": "localhost", "fingerprint": "chrome",
                                "publicKey": keys["PublicKey"], "shortId": "12345678"}}}],
                    }
                    native_file = directory / "native-client.json"
                    native_file.write_text(json.dumps(native_config))
                    native = subprocess.Popen([XRAY, "run", "-c", str(native_file)],
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    processes.append(native)
                    try:
                        until = time.monotonic() + 5
                        while True:
                            try:
                                with socket.create_connection(("127.0.0.1", http_port), timeout=.1):
                                    break
                            except OSError:
                                assert native.poll() is None and time.monotonic() < until
                                time.sleep(.05)
                        trust = ssl.create_default_context(cafile=str(cert))
                        connection = http.client.HTTPSConnection("127.0.0.1", http_port, context=trust, timeout=20)
                        connection.set_tunnel("127.0.0.1", https.server_port)
                        try:
                            connection.request("HEAD", "/")
                            assert connection.getresponse().status == 204
                        finally:
                            connection.close()
                        print(f"PASS Xray native control {flow or 'no-flow'}: HTTPS204", flush=True)
                    finally:
                        stop(native)
                for platform in ["windows", "android"]:
                    api_port = unused_port()
                    query = urllib.parse.urlencode({"security": "reality", "type": "tcp", "headerType": "none",
                        "sni": "localhost", "fp": "chrome", "pbk": keys["PublicKey"], "sid": "12345678", "flow": flow})
                    uri = f"vless://{UUID}@127.0.0.1:{vpn_port}?{query}"
                    generated = subprocess.run([DART, f"--packages={PACKAGE_CONFIG}", str(GENERATOR)], input=json.dumps({
                        "uri": uri, "platform": platform, "port": api_port}), text=True,
                        capture_output=True, check=True)
                    config = json.loads(generated.stdout)
                    client_file = directory / "client.json"
                    environment = dict(os.environ, SSL_CERT_FILE=str(cert))
                    url = f"http://127.0.0.1:{api_port}/proxies/proxy/delay?" + urllib.parse.urlencode({
                        "url": f"https://127.0.0.1:{https.server_port}/", "timeout": 5000})
                    for valid in [True, False]:
                        if not valid:
                            config["outbounds"][0]["uuid"] = "22222222-2222-4222-8222-222222222222"
                        client_file.write_text(json.dumps(config))
                        process = subprocess.Popen([CORE, "run", "-c", str(client_file)],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=environment)
                        processes.append(process)
                        try:
                            ready(process, api_port)
                            if valid:
                                with request(url) as response:
                                    result = json.load(response)
                                    assert response.status == 200 and 0 < result["delay"] <= 5000
                                print(f"PASS {platform} {flow or 'no-flow'}: HTTPS via Reality ({result['delay']} ms)", flush=True)
                            else:
                                try:
                                    with request(url):
                                        raise AssertionError("Wrong credentials unexpectedly passed")
                                except urllib.error.HTTPError as error:
                                    assert error.code == 503, error.code
                                print(f"PASS {platform} {flow or 'no-flow'}: wrong UUID rejected; no direct fallback", flush=True)
                        finally:
                            stop(process)
                stop(server_process)
        finally:
            for process in processes:
                stop(process)
            https.shutdown()
            https.server_close()
            thread.join(timeout=2)


if __name__ == "__main__":
    run()
