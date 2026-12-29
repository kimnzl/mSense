#!/usr/bin/env python3
"""Download read-only OPNsense editor forms from a local lab guest."""

import argparse
import base64
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import ssl
import tempfile

LAB_DIR = Path(__file__).resolve().parents[1]
PORTS = {}
for line in (LAB_DIR / "versions").read_text().splitlines():
    if line.strip():
        version, port, _ = line.split()
        PORTS[version] = int(port)
FORMS = {
    "rule": ("firewall/filter/getRule", "rule"),
    "forward": ("firewall/d_nat/getRule", "rule"),
    "outbound": ("firewall/source_nat/getRule", "rule"),
    "alias": ("firewall/alias/getItem", "alias"),
    "host": ("unbound/settings/getHostOverride", "host"),
    "blocklist": ("unbound/settings/getDnsbl", "blocklist"),
}


def routes(form, version):
    path, _ = FORMS[form]
    snake = re.sub(r"[A-Z]", lambda m: "_" + m.group().lower(), path)
    modern = tuple(map(int, version.split(".")[:2])) >= (25, 7)
    return (snake, path) if modern else (path, snake)


def fetch(port, path, credentials):
    # Lab certificates are self-signed. Pin the actual connection before sending credentials.
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    conn = http.client.HTTPSConnection("127.0.0.1", port, timeout=30, context=context)
    try:
        conn.connect()
        actual = hashlib.sha256(conn.sock.getpeercert(binary_form=True)).digest()
        if actual != bytes.fromhex(credentials["pin"].replace(":", "")):
            raise ValueError("Lab certificate does not match the saved pin")
        auth = (credentials["key"] + ":" + credentials["secret"]).encode()
        conn.request("GET", "/api/" + path, headers={
            "Authorization": "Basic " + base64.b64encode(auth).decode("ascii"),
            "Accept": "application/json",
        })
        response = conn.getresponse()
        if response.status != 200:
            raise ValueError(f"{path} returned HTTP {response.status}")
        return json.load(response)
    finally:
        conn.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version", choices=PORTS)
    parser.add_argument("forms", nargs="+", choices=FORMS)
    args = parser.parse_args()
    version = args.version
    credentials = json.loads((LAB_DIR / ".secrets" / f"{version}.json").read_text())
    if not isinstance(credentials, dict) or not all(
        isinstance(credentials.get(key), str) and credentials[key] for key in ("pin", "key", "secret")
    ):
        parser.error("Expected key, secret and pin in the lab credentials")
    directory = LAB_DIR / "lab" / version
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    for form in args.forms:
        path = routes(form, version)[0]
        data = fetch(PORTS[version], path, credentials)
        if not isinstance(data, dict) or not isinstance(data.get(FORMS[form][1]), dict):
            raise ValueError(f"{path} did not return a {form} form")
        target = directory / path.replace("/", "_")
        with tempfile.NamedTemporaryFile(mode="w", dir=directory, delete=False) as output:
            json.dump(data, output, indent=2)
        os.replace(output.name, target)
        print(target)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, http.client.HTTPException) as error:
        raise SystemExit(str(error))
