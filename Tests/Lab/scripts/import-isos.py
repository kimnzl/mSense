#!/usr/bin/env python3
"""Import verified OPNsense DVD images into the local lab."""

import argparse
import bz2
import hashlib
from pathlib import Path
import sys
import tempfile

LAB_DIR = Path(__file__).resolve().parents[1]
ARCHIVES = {}
for line in (LAB_DIR / "versions").read_text().splitlines():
    version, _, digest = line.split()
    ARCHIVES[version] = digest
IMAGES = dict(line.split() for line in (LAB_DIR / "iso.sha256").read_text().splitlines())


def verify(source, expected, output=None):
    digest = hashlib.sha256()
    while chunk := source.read(1024 * 1024):
        digest.update(chunk)
        if output is not None:
            output.write(chunk)
    if digest.hexdigest() != expected:
        raise ValueError(f"SHA-256 mismatch (got {digest.hexdigest()}, expected {expected})")


def use_original(source):
    while True:
        answer = input(f"Use {source} in place instead of copying it? [y/n] ").strip().lower()
        if answer in ("y", "yes", "n", "no"):
            return answer.startswith("y")


def configure(version, source, mode):
    config = LAB_DIR / "lab" / f"{version}.iso-path"
    config.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    if not source.name.endswith(".bz2") and (mode == "in-place" or (mode is None and use_original(source))):
        path = source.resolve(strict=True)
        if "\n" in str(path) or "\r" in str(path):
            raise ValueError("ISO paths cannot contain line breaks")
        with path.open("rb") as media:
            verify(media, IMAGES[version])
        with tempfile.TemporaryDirectory(dir=config.parent) as staging:
            tmp = Path(staging) / config.name
            tmp.write_text(str(path) + "\n")
            tmp.chmod(0o600)
            tmp.replace(config)
        print(f"{version}: verified and configured {path}")
    else:
        install(version, source)
        config.unlink(missing_ok=True)


def install(version, source):
    target = LAB_DIR / "lab" / version / "installer.iso"
    if target.is_file():
        with target.open("rb") as existing:
            try:
                verify(existing, IMAGES[version])
            except ValueError:
                print(f"{version}: existing installer failed verification, replacing it", file=sys.stderr)
            else:
                print(f"{version}: already verified")
                return

    target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    compressed = source.name.endswith(".bz2")
    print(f"{version}: verifying {source}", flush=True)
    with source.open("rb") as media:
        if compressed:
            verify(media, ARCHIVES[version])
            media.seek(0)
        # Only publish a complete, verified ISO, even when extraction is interrupted.
        with tempfile.TemporaryDirectory(dir=target.parent) as staging:
            tmp = Path(staging) / "installer.iso"
            with tmp.open("wb") as output:
                if compressed:
                    with bz2.BZ2File(media) as image:
                        verify(image, IMAGES[version], output)
                else:
                    verify(media, IMAGES[version], output)
            tmp.chmod(0o600)
            tmp.replace(target)
    print(f"{version}: installed {target}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="DVD directory, or one image with --version")
    parser.add_argument("--version", choices=ARCHIVES, help="Import only this release")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--in-place", dest="mode", action="store_const", const="in-place",
                      help="Use existing ISOs directly, extracting archives when necessary")
    mode.add_argument("--copy", dest="mode", action="store_const", const="copy",
                      help="Always install a local copy without prompting")
    args = parser.parse_args()
    source = args.source.expanduser()
    if not source.is_dir() and not (args.version and source.is_file()):
        parser.error("Supply a media directory or a file with --version")

    found = False
    failed = False
    for version in [args.version] if args.version else ARCHIVES:
        image = source
        if source.is_dir():
            image = source / f"OPNsense-{version}-dvd-amd64.iso"
            if not image.is_file():
                image = image.with_suffix(".iso.bz2")
            if not image.is_file():
                print(f"{version}: no DVD found in {source}", file=sys.stderr)
                continue
        found = True
        try:
            configure(version, image, args.mode)
        except EOFError as error:
            if not image.name.endswith(".bz2"):
                parser.error("Choose --copy or --in-place for non-interactive use")
            print(f"{version}: incomplete archive ({error})", file=sys.stderr)
            failed = True
        except (OSError, ValueError) as error:
            print(f"{version}: {error}", file=sys.stderr)
            failed = True
    return 0 if found and not failed else 1


if __name__ == "__main__":
    sys.exit(main())
