"""Fail closed on local overlays, credentials and profile data before publishing."""
import argparse
from pathlib import Path, PurePosixPath
import re
import subprocess
import zipfile

SENSITIVE = {
    "profile or signing data": re.compile(
        r"(?i)(?:^|/)(?:\.env(?:\..*)?|key\.properties|local\.properties|"
        r"google_service_account\.json|[^/]+\.(?:jks|keystore|p12|p8|mobileprovision|sqlite3?|db))$"),
    "local extension": re.compile(
        r"(?i)(?:^|/)(?:assets/bookshop|lib/extensions|apple/SourceSession\.swift|AnxSource\.framework)(?:/|$)"),
}
BINARY = {
    "embedded key": re.compile(rb"-----BEGIN (?:[A-Z0-9]+ )?PRIVATE KEY-----"),
    "credential": re.compile(rb"(?:gh[pousr]_[a-zA-Z0-9]{35,}|github_pat_[a-zA-Z0-9_]{75,}|"
                             rb"sk-[A-Za-z0-9_-]{30,}|AKIA[A-Z0-9]{16})"),
    "embedded extension": re.compile(rb"anx_source_" rb"invoke|package:anx_reader/" rb"extensions/"),
}


def verify(name, stream):
    name = name.replace("\\", "/")
    if name.startswith("/") or ".." in PurePosixPath(name).parts:
        raise ValueError("unexpected archive path")
    for reason, pattern in SENSITIVE.items():
        if pattern.search(name):
            raise ValueError(reason)
    overlap = b""
    while chunk := stream.read(1024 * 1024):
        data = overlap + chunk
        for reason, pattern in BINARY.items():
            if pattern.search(data):
                raise ValueError(reason)
        overlap = data[-256:]


def files(path):
    if path is None:
        names = subprocess.check_output(["git", "ls-files", "-z"]).decode().split("\0")
        for name in filter(None, names):
            p = Path(name)
            if p.is_symlink():
                continue
            with p.open("rb") as f:
                yield name, f
    elif path.is_dir():
        for p in path.rglob("*"):
            if p.is_file() and not p.is_symlink():
                with p.open("rb") as f:
                    yield p.relative_to(path).as_posix(), f
    else:
        with zipfile.ZipFile(path) as z:
            for member in z.infolist():
                if not member.is_dir():
                    with z.open(member) as f:
                        yield member.filename, f


def check(path):
    count = 0
    has_bundle = False
    for name, stream in files(path):
        try:
            verify(name, stream)
        except ValueError as error:
            raise SystemExit(f"Distribution denied ({error}) in member #{count + 1}") from None
        count += 1
        if name.endswith("flutter_assets/AssetManifest.bin"):
            has_bundle = True
    if not count or (path is not None and not has_bundle):
        raise SystemExit("Expected an application with Flutter assets.")
    print(f"Checked {count} files.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    selection = parser.add_mutually_exclusive_group(required=True)
    selection.add_argument("--tracked", action="store_true")
    selection.add_argument("package", type=Path, nargs="?")
    check(parser.parse_args().package)
