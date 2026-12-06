#!/usr/bin/env python3
"""Build lambda/build/db-bootstrap.zip: handler + hash-pinned pg8000 + the RDS CA bundle.

The zip is deterministic (sorted entries, fixed timestamps), so rebuilding unchanged
inputs gives the same source_code_hash and Terraform doesn't redeploy or re-invoke.
Usage: python3 build.py   (run by `make db-bootstrap-build`)
"""

import hashlib
import os
import shutil
import subprocess
import sys
import urllib.request
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
BUILD = os.path.join(HERE, "build")
PKG = os.path.join(BUILD, "pkg")
ZIP = os.path.join(BUILD, "db-bootstrap.zip")
CA_URL = "https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem"
CA_FILE = "rds-global-bundle.pem"
FIXED_TIME = (2020, 1, 1, 0, 0, 0)


def main():
    shutil.rmtree(PKG, ignore_errors=True)
    os.makedirs(PKG)
    subprocess.run(
        [
            sys.executable, "-m", "pip", "install", "--quiet", "--disable-pip-version-check",
            "--require-hashes", "--no-deps", "--only-binary=:all:",
            "--python-version", "3.13", "--implementation", "py", "--platform", "any",
            "--target", PKG, "-r", os.path.join(HERE, "requirements.txt"),
        ],
        check=True,
    )
    # Keep the .dist-info dirs: scramp and pg8000 read their own version from them at import.
    shutil.rmtree(os.path.join(PKG, "bin"), ignore_errors=True)

    shutil.copy(os.path.join(HERE, "handler.py"), PKG)
    with urllib.request.urlopen(CA_URL, timeout=30) as resp, open(os.path.join(PKG, CA_FILE), "wb") as out:
        bundle = resp.read()
        if b"BEGIN CERTIFICATE" not in bundle:
            sys.exit(f"build: {CA_URL} did not return a PEM bundle")
        out.write(bundle)

    files = []
    for root, dirs, names in os.walk(PKG):
        dirs[:] = sorted(d for d in dirs if d != "__pycache__")
        files += [os.path.join(root, n) for n in names if not n.endswith(".pyc")]
    with zipfile.ZipFile(ZIP, "w", zipfile.ZIP_DEFLATED) as zf:
        for path in sorted(files):
            info = zipfile.ZipInfo(os.path.relpath(path, PKG), FIXED_TIME)
            info.external_attr = 0o644 << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            with open(path, "rb") as f:
                zf.writestr(info, f.read())

    with open(ZIP, "rb") as f:
        digest = hashlib.sha256(f.read()).hexdigest()
    print(f"build: {os.path.relpath(ZIP)} sha256={digest[:12]} ({len(files)} files)")


if __name__ == "__main__":
    main()
