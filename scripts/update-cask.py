#!/usr/bin/env python3
"""Update only the version and checksum in an existing MacWebcamController cask."""

import hashlib
import re
import sys
from pathlib import Path


def update(cask: Path, archive: Path) -> None:
    match = re.fullmatch(r"MacWebcamController-(\d+\.\d+\.\d+)\.zip", archive.name)
    if not match:
        raise ValueError("Unexpected archive name")
    version = match[1]
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    checksum = archive.with_suffix(".zip.sha256").read_text().strip()
    if checksum != f"{digest}  {archive.name}":
        raise ValueError("Release checksum mismatch")

    text = cask.read_text()
    expected_url = 'https://github.com/CaskLabs/MacWebcamController/releases/download/v#{version}/MacWebcamController-#{version}.zip'
    if f'  url "{expected_url}"' not in text:
        raise ValueError("Unexpected cask URL")
    versions = re.findall(r'^  version "(\d+\.\d+\.\d+)"$', text, re.MULTILINE)
    hashes = re.findall(r'^  sha256 "([a-f0-9]{64})"$', text, re.MULTILINE)
    if len(versions) != 1 or len(hashes) != 1:
        raise ValueError("Expected exactly one version and checksum")
    previous = versions[0]
    if previous == version and hashes[0] == digest:
        return
    if tuple(map(int, previous.split("."))) >= tuple(map(int, version.split("."))):
        raise ValueError("Refusing to downgrade or replace an existing release")
    text = text.replace(f'  version "{previous}"', f'  version "{version}"')
    text = text.replace(f'  sha256 "{hashes[0]}"', f'  sha256 "{digest}"')
    cask.write_text(text)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("Usage: update-cask.py CASK_FILE RELEASE_ZIP")
    try:
        update(Path(sys.argv[1]), Path(sys.argv[2]))
    except (OSError, ValueError) as error:
        sys.exit(str(error))
