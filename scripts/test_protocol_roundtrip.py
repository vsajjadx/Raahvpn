#!/usr/bin/env python3
"""Exercise app-imported proxy protocols against private localhost fixtures.

Python standard library + openssl + the pinned sing-box 1.14.4 binary are enough.
No TUN, host routes, system proxy, existing VPN, or public server is touched.
Every case sends a fresh HTTP nonce through:
  authenticated SOCKS client -> imported outbound -> local protocol server -> HTTP

TLS fixtures trust a temporary local certificate; insecure verification is never
enabled. Credentials/configs stay in private temporary files and process pipes.
The JSON report contains only fixed metadata and protocol/pass/duration records.
This verifies a TCP payload through each protocol, not UDP proxying, native VPN
integration, censorship resistance, performance, or remote provider compatibility.
"""

from __future__ import annotations

import argparse
import base64
import contextlib
import http.server
import json
import os
from pathlib import Path
import secrets
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from urllib.parse import urlencode


PINNED_VERSION = "1.14.4"
CASES = (
    "VLESS", "VMess", "Shadowsocks", "Trojan", "AnyTLS", "Hysteria 1",
    "Hysteria 2", "TUIC", "HTTP", "SOCKS", "Snell 4", "Snell 6",
)


class FixtureFailure(Exception):
    """Carries a fixed error category, never a credential or core diagnostic."""


def private_json(path: Path, value: object) -> None:
    with path.open("w", encoding="utf-8") as handle:
        os.chmod(path, 0o600)
        json.dump(value, handle)


def free_port(udp: bool = False) -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM if udp else socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def remaining(deadline: float, maximum: float = 10.0) -> float:
    value = deadline - time.monotonic()
    if value <= 0:
        raise FixtureFailure("timeout")
    return min(maximum, value)


def read_exact(sock: socket.socket, size: int) -> bytes:
    data = bytearray()
    while len(data) < size:
        part = sock.recv(size - len(data))
        if not part:
            raise FixtureFailure("closed_stream")
        data.extend(part)
    return bytes(data)


def send_http_via_socks(port: int, password: str, destination: int, nonce: bytes, timeout: float) -> None:
    with socket.create_connection(("127.0.0.1", port), timeout=timeout) as sock:
        sock.settimeout(timeout)
        sock.sendall(b"\x05\x01\x02")
        if read_exact(sock, 2) != b"\x05\x02":
            raise FixtureFailure("socks_method")
        username = b"fixture"
        encoded_password = password.encode("ascii")
        sock.sendall(b"\x01" + bytes([len(username)]) + username + bytes([len(encoded_password)]) + encoded_password)
        if read_exact(sock, 2) != b"\x01\x00":
            raise FixtureFailure("socks_authentication")
        sock.sendall(b"\x05\x01\x00\x01" + socket.inet_aton("127.0.0.1") + struct.pack("!H", destination))
        answer = read_exact(sock, 4)
        if answer[0] != 5 or answer[1] != 0:
            raise FixtureFailure("socks_connect")
        if answer[3] == 1:
            read_exact(sock, 4)
        elif answer[3] == 4:
            read_exact(sock, 16)
        elif answer[3] == 3:
            read_exact(sock, read_exact(sock, 1)[0])
        else:
            raise FixtureFailure("socks_address")
        read_exact(sock, 2)
        sock.sendall(b"GET /roundtrip HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
        response = bytearray()
        while True:
            chunk = sock.recv(16384)
            if not chunk:
                break
            response.extend(chunk)
            if len(response) > 128 * 1024:
                raise FixtureFailure("oversized_response")
        head, separator, body = bytes(response).partition(b"\r\n\r\n")
        if not separator or b" 200 " not in head.split(b"\r\n", 1)[0] or body != nonce:
            raise FixtureFailure("payload_mismatch")


@contextlib.contextmanager
def http_destination():
    payload = [b""]

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            nonce = payload[0]
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(nonce)))
            self.send_header("Connection", "close")
            self.end_headers()
            with contextlib.suppress(BrokenPipeError, ConnectionResetError):
                self.wfile.write(nonce)
            self.close_connection = True

        def log_message(self, *_args):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.daemon_threads = True
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield int(server.server_port), payload
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=2)


def stop(process: subprocess.Popen | None) -> None:
    if process is None or process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=2)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=2)


class ProtocolHarness:
    def __init__(self, core: Path, dart: Path, directory: Path, timeout: float):
        self.core, self.dart, self.directory, self.timeout = core, dart, directory, timeout
        self.certificate, self.key = self._certificate()
        importer = Path(__file__).resolve().parents[1] / "lib" / "core" / "profile_importer.dart"
        self.helper = directory / "import_fixture.dart"
        self.helper.write_text(
            "import 'dart:convert';\nimport 'dart:io';\n"
            f"import {json.dumps(importer.as_uri())};\n"
            "Future<void> main() async {\n"
            "  try {\n"
            "    final input = jsonDecode(await stdin.transform(utf8.decoder).join()) as Map<String,dynamic>;\n"
            "    final profile = ProfileImporter.parse(input['uri'] as String).single;\n"
            "    stdout.write(jsonEncode(profile.config));\n"
            "  } catch (_) { stderr.write('import_rejected'); exitCode = 2; }\n"
            "}\n", encoding="utf-8",
        )
        os.chmod(self.helper, 0o600)

    def _certificate(self) -> tuple[str, str]:
        key, cert = self.directory / "fixture.key", self.directory / "fixture.crt"
        command = [
            "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256",
            "-days", "1", "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1",
            "-addext", "extendedKeyUsage=serverAuth", "-keyout", str(key), "-out", str(cert),
        ]
        try:
            result = subprocess.run(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20)
        except (OSError, subprocess.TimeoutExpired) as error:
            raise FixtureFailure("certificate_setup") from error
        if result.returncode:
            raise FixtureFailure("certificate_setup")
        os.chmod(key, 0o600)
        os.chmod(cert, 0o600)
        return cert.read_text(encoding="utf-8"), key.read_text(encoding="utf-8")

    def _import(self, uri: str, deadline: float) -> dict:
        try:
            result = subprocess.run(
                [str(self.dart), str(self.helper)], input=json.dumps({"uri": uri}),
                text=True, capture_output=True, timeout=remaining(deadline, 12),
            )
            if result.returncode:
                raise FixtureFailure("app_import")
            config = json.loads(result.stdout)
            if not isinstance(config, dict) or len(config.get("outbounds", [])) != 1:
                raise FixtureFailure("app_import_shape")
            outbound = config["outbounds"][0]
            if "tls" in outbound:
                # Trust only our local fixture certificate; hostname verification
                # stays on, and no protocol credential/transport field is replaced.
                outbound["tls"]["certificate"] = [self.certificate]
                if outbound["tls"].get("insecure"):
                    raise FixtureFailure("unsafe_tls_fixture")
            return config
        except (OSError, ValueError, subprocess.TimeoutExpired) as error:
            raise FixtureFailure("app_import") from error

    def _fixture(self, name: str, port: int, deadline: float) -> tuple[dict, dict]:
        password, user_id = secrets.token_hex(20), str(uuid.uuid4())
        inbound = {"listen": "127.0.0.1", "listen_port": port, "tag": "fixture-server"}
        tls = {"enabled": True, "certificate": [self.certificate], "key": [self.key]}
        uri = ""
        if name == "VLESS":
            inbound.update(type="vless", users=[{"name": "fixture", "uuid": user_id}], tls=tls)
            uri = f"vless://{user_id}@127.0.0.1:{port}?security=tls&sni=localhost"
        elif name == "VMess":
            inbound.update(type="vmess", users=[{"name": "fixture", "uuid": user_id, "alterId": 0}], tls=tls)
            encoded = base64.urlsafe_b64encode(json.dumps({"v":"2","add":"127.0.0.1","port":port,"id":user_id,"aid":0,"net":"tcp","tls":"tls","sni":"localhost"}).encode()).decode()
            uri = "vmess://" + encoded
        elif name == "Shadowsocks":
            inbound.update(type="shadowsocks", method="aes-128-gcm", password=password)
            credentials = base64.urlsafe_b64encode(f"aes-128-gcm:{password}".encode()).decode().rstrip("=")
            uri = f"ss://{credentials}@127.0.0.1:{port}"
        elif name in {"Trojan", "AnyTLS"}:
            protocol = name.lower()
            inbound.update(type=protocol, users=[{"name":"fixture","password":password}], tls=tls)
            uri = f"{protocol}://{password}@127.0.0.1:{port}?sni=localhost"
        elif name == "Hysteria 1":
            tls["alpn"] = ["h3"]
            inbound.update(type="hysteria", users=[{"name":"fixture","auth_str":password}], tls=tls, up_mbps=10, down_mbps=10)
            uri = f"hysteria://{password}@127.0.0.1:{port}?" + urlencode({"upmbps":10,"downmbps":10,"sni":"localhost","alpn":"h3"})
        elif name == "Hysteria 2":
            tls["alpn"] = ["h3"]
            inbound.update(type="hysteria2", users=[{"name":"fixture","password":password}], tls=tls)
            uri = f"hy2://{password}@127.0.0.1:{port}?sni=localhost&alpn=h3"
        elif name == "TUIC":
            tls["alpn"] = ["h3"]
            inbound.update(type="tuic", users=[{"name":"fixture","uuid":user_id,"password":password}], tls=tls)
            uri = f"tuic://{user_id}:{password}@127.0.0.1:{port}?sni=localhost&alpn=h3"
        elif name in {"HTTP", "SOCKS"}:
            protocol = name.lower()
            inbound.update(type=protocol, users=[{"username":"fixture","password":password}])
            scheme = "http" if name == "HTTP" else "socks5"
            uri = f"{scheme}://fixture:{password}@127.0.0.1:{port}"
        elif name in {"Snell 4", "Snell 6"}:
            version = 4 if name == "Snell 4" else 6
            inbound.update(type="snell", version=5 if version == 4 else 6, psk=password)
            uri = f"snell://{password}@127.0.0.1:{port}?version={version}"
        else:
            raise FixtureFailure("unknown_fixture")
        server = {"log":{"level":"error"},"inbounds":[inbound],"outbounds":[{"type":"direct","tag":"direct"}],"route":{"final":"direct"}}
        client = self._import(uri, deadline)
        parsed = client["outbounds"][0]
        if parsed.get("type") != inbound["type"] or parsed.get("server") != "127.0.0.1" or parsed.get("server_port") != port:
            raise FixtureFailure("imported_destination_mismatch")
        client["log"] = {"level":"error"}
        client["route"] = {"final":client["outbounds"][0]["tag"]}
        return server, client

    def run(self, name: str, destination: int, nonce: bytes) -> dict:
        start = time.monotonic()
        deadline = start + self.timeout
        server_process = client_process = None
        passed = False
        with tempfile.TemporaryDirectory(prefix="case-", dir=self.directory) as case_name:
            case = Path(case_name)
            try:
                server_port = free_port(name in {"Hysteria 1", "Hysteria 2", "TUIC"})
                client_port = free_port()
                while client_port == server_port:
                    client_port = free_port()
                server, client = self._fixture(name, server_port, deadline)
                local_password = secrets.token_hex(16)
                client["inbounds"] = [{"type":"mixed","tag":"fixture-local","listen":"127.0.0.1","listen_port":client_port,"users":[{"username":"fixture","password":local_password}]}]
                server_path, client_path = case / "server.json", case / "client.json"
                private_json(server_path, server)
                private_json(client_path, client)
                for path in (server_path, client_path):
                    result = subprocess.run(
                        [str(self.core), "check", "-c", str(path)],
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                        timeout=remaining(deadline, 8),
                    )
                    if result.returncode:
                        raise FixtureFailure("core_preflight")
                server_process = subprocess.Popen([str(self.core),"run","-c",str(server_path)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,cwd=case)
                client_process = subprocess.Popen([str(self.core),"run","-c",str(client_path)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,cwd=case)
                while time.monotonic() < deadline:
                    if server_process.poll() is not None or client_process.poll() is not None:
                        raise FixtureFailure("core_exit")
                    try:
                        send_http_via_socks(client_port, local_password, destination, nonce, remaining(deadline, 3))
                        passed = True
                        break
                    except (OSError, FixtureFailure):
                        time.sleep(min(0.05, max(0, deadline-time.monotonic())))
            except (FixtureFailure, OSError, subprocess.TimeoutExpired):
                pass
            finally:
                for process in (client_process, server_process):
                    with contextlib.suppress(OSError, subprocess.TimeoutExpired):
                        stop(process)
        return {"protocol":name,"pass":passed,"duration_ms":round((time.monotonic()-start)*1000, 2)}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--core", type=Path, default=shutil.which("sing-box"))
    fallback = Path(__file__).resolve().parents[2] / "tools/flutter/bin/cache/dart-sdk/bin/dart"
    parser.add_argument("--dart", type=Path, default=shutil.which("dart") or (fallback if fallback.exists() else None))
    parser.add_argument("--output", type=Path, help="Safe JSON report destination")
    parser.add_argument("--timeout", type=float, default=30, help="Maximum seconds per protocol (default30)")
    parser.add_argument("--protocol", action="append", choices=CASES, help="Run only selected cases; repeat for several")
    args = parser.parse_args()
    if args.core is None or not args.core.is_file() or args.dart is None or not args.dart.is_file() or not shutil.which("openssl"):
        print("Missing required core, Dart SDK or openssl.", file=sys.stderr)
        return 2
    if not 1 <= args.timeout <= 30:
        parser.error("--timeout must be between1 and30 seconds")
    core, dart = args.core.resolve(), args.dart.resolve()
    try:
        version = subprocess.run([str(core),"version"],capture_output=True,text=True,timeout=8)
        if version.returncode or not version.stdout.startswith(f"sing-box version {PINNED_VERSION}\n"):
            print("The fixture requires sing-box1.14.4.", file=sys.stderr)
            return 2
        with tempfile.TemporaryDirectory(prefix="raah-local-roundtrips-") as name, http_destination() as (port, payload):
            directory = Path(name)
            os.chmod(directory, 0o700)
            harness = ProtocolHarness(core, dart, directory, args.timeout)
            results = []
            for protocol in args.protocol or CASES:
                nonce = secrets.token_hex(24).encode("ascii")
                payload[0] = nonce
                result = harness.run(protocol, port, nonce)
                results.append(result)
                print(f"{protocol}: {'PASS' if result['pass'] else 'FAIL'} ({result['duration_ms']:.2f} ms)", flush=True)
        report = {
            "engine_version":PINNED_VERSION,
            "outbounds_source":"ProfileImporter.parse",
            "scope":"Localhost TCP payloads; verified local TLS; no TUN, host routes, system proxy or public network",
            "measurement":"duration_ms includes import, process startup and cleanup; not VPN latency",
            "results":results,
        }
        if args.output:
            args.output.parent.mkdir(parents=True,exist_ok=True)
            args.output.write_text(json.dumps(report,indent=2)+"\n",encoding="utf-8")
        return 0 if all(result["pass"] for result in results) else 1
    except (FixtureFailure, OSError, subprocess.TimeoutExpired):
        print("Local fixture setup failed.",file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
