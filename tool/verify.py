"""Check the Dart demo with the Python standard library."""

import sys
import zipfile
from pathlib import Path


def verify(path):
    entries = {
        "docs/README.md": Path("README.md").read_bytes(),
        "notes/café.txt": b"Hello from Dart!\n",
    }
    with zipfile.ZipFile(path) as archive:
        if archive.namelist() != list(entries):
            raise ValueError("Unexpected entry names or order")
        for name, expected in entries.items():
            if archive.getinfo(name).compress_type != zipfile.ZIP_STORED:
                raise ValueError(f"Unexpected compression for {name}")
            if archive.read(name) != expected:
                raise ValueError(f"Contents differ for {name}")
    print("Verified both entry names, payloads and checksums.")


if __name__ == "__main__":
    verify(sys.argv[1])
