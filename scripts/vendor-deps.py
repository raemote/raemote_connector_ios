#!/usr/bin/env python3
"""Populate Vendor/ with pinned Swift packages and XCFramework artifacts.

The Xcode project uses the local packages under Vendor/ so builds do not depend
on Xcode fetching packages from GitHub. This script re-creates that directory
from scripts/vendor-deps.lock.json.

Downloads use curl, so the normal HTTPS_PROXY / ALL_PROXY / --proxy options
work. To update a dependency, edit its revision/version/artifact URL and
checksum in the lock file, then rerun this script (only changed items are
downloaded unless --force is passed).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
PROJECT_DIR = SCRIPT_DIR.parent
DEFAULT_LOCK = SCRIPT_DIR / "vendor-deps.lock.json"
DEFAULT_VENDOR = PROJECT_DIR / "Vendor"


def log(message: str) -> None:
    print(message, flush=True)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def run_curl(url: str, destination: Path, proxy: str | None) -> None:
    command = [
        "curl",
        "--fail",
        "--location",
        "--silent",
        "--show-error",
        "--retry",
        "3",
        "--retry-delay",
        "2",
        "--connect-timeout",
        "30",
        "--output",
        str(destination),
    ]
    if proxy:
        command.extend(["--proxy", proxy])
    command.append(url)
    subprocess.run(command, check=True)


def github_archive_url(repository_url: str, revision: str) -> str:
    repository_url = repository_url.removesuffix(".git").rstrip("/")
    prefix = "https://github.com/"
    if not repository_url.startswith(prefix):
        raise ValueError(f"unsupported repository URL: {repository_url}")
    repository = repository_url[len(prefix) :]
    return f"https://codeload.github.com/{repository}/tar.gz/{revision}"


def download_package(vendor_dir: Path, package: dict, proxy: str | None, force: bool) -> None:
    name = package["name"]
    revision = package["revision"]
    destination = vendor_dir / name
    revision_marker = destination / ".vendor-revision"

    if (
        not force
        and destination.is_dir()
        and revision_marker.is_file()
        and revision_marker.read_text().strip() == revision
    ):
        log(f"ok {name}@{revision[:12]}")
        return

    url = package.get("archive", github_archive_url(package["url"], revision))
    log(f"download {name} {package.get('version', '')} ({revision[:12]})")

    with tempfile.TemporaryDirectory(prefix=".vendor-", dir=vendor_dir) as temp_name:
        temp_dir = Path(temp_name)
        archive = temp_dir / "source.tar.gz"
        run_curl(url, archive, proxy)

        extract_dir = temp_dir / "extract"
        extract_dir.mkdir()
        with tarfile.open(archive, "r:gz") as archive_file:
            top_level = {member.name.split("/", 1)[0] for member in archive_file.getmembers() if member.name}
            if len(top_level) != 1:
                raise RuntimeError(f"{name}: expected one top-level directory, got {sorted(top_level)}")
            try:
                archive_file.extractall(extract_dir, filter="data")
            except TypeError:  # Python < 3.12
                archive_file.extractall(extract_dir)

        source_dir = extract_dir / next(iter(top_level))
        if not source_dir.is_dir():
            raise RuntimeError(f"{name}: archive did not contain a source directory")

        if destination.exists():
            shutil.rmtree(destination)
        shutil.move(str(source_dir), destination)
        revision_marker.write_text(revision + "\n")


def download_artifact(vendor_dir: Path, artifact: dict, proxy: str | None, force: bool) -> None:
    name = artifact["name"]
    package_dir = vendor_dir / artifact["package"]
    if not package_dir.is_dir():
        raise RuntimeError(f"{name}: package directory is missing: {package_dir}")

    destination = package_dir / artifact["destination"]
    checksum = artifact["sha256"]
    checksum_marker = package_dir / f".vendor-artifact-{name}.sha256"

    if (
        not force
        and destination.is_dir()
        and checksum_marker.is_file()
        and checksum_marker.read_text().strip() == checksum
    ):
        log(f"ok artifact {name}")
        return

    log(f"download artifact {name} ({artifact['url'].rsplit('/', 1)[-1]})")
    with tempfile.TemporaryDirectory(prefix=".vendor-", dir=vendor_dir) as temp_name:
        temp_dir = Path(temp_name)
        archive = temp_dir / "artifact.zip"
        run_curl(artifact["url"], archive, proxy)

        actual_checksum = sha256_file(archive)
        if actual_checksum != checksum:
            raise RuntimeError(
                f"{name}: checksum mismatch (expected {checksum}, got {actual_checksum})"
            )

        extract_dir = temp_dir / "extract"
        extract_dir.mkdir()
        with zipfile.ZipFile(archive) as zip_file:
            zip_file.extractall(extract_dir)

        xcframeworks: list[Path] = []
        for root, directories, _files in os.walk(extract_dir):
            for directory in list(directories):
                if directory.endswith(".xcframework"):
                    xcframeworks.append(Path(root) / directory)
                    directories.remove(directory)
        if len(xcframeworks) != 1:
            raise RuntimeError(f"{name}: expected one .xcframework, found {xcframeworks}")

        if destination.exists():
            shutil.rmtree(destination)
        shutil.move(str(xcframeworks[0]), destination)
        checksum_marker.write_text(checksum + "\n")


def replace_once(text: str, old: str, new: str, label: str) -> str:
    if old in text:
        return text.replace(old, new, 1)
    if new in text:
        return text
    raise RuntimeError(f"manifest patch failed for {label}")


def patch_iroh_manifest(path: Path) -> None:
    text = path.read_text()
    if 'let irohBinary: Target = .binaryTarget(' not in text:
        pattern = re.compile(
            r"let irohBinary: Target = useLocalXcframework.*?\n\n(let package = Package\()",
            re.S,
        )
        text, count = pattern.subn(
            'let irohBinary: Target = .binaryTarget(\n    name: "Iroh",\n    path: "Iroh.xcframework")\n\n\\1',
            text,
            count=1,
        )
        if count != 1:
            raise RuntimeError("manifest patch failed for iroh-ffi (binary target)")
    path.write_text(text)


def patch_libghostty_manifest(path: Path) -> None:
    text = path.read_text()
    if '.package(path: "../DisplayLink")' not in text:
        text, count = re.subn(
            r'\.package\(url:\s*"https://github\.com/Lakr233/DisplayLink\.git"[^)]*\)',
            '.package(path: "../DisplayLink")',
            text,
            count=1,
        )
        if count != 1:
            raise RuntimeError("manifest patch failed for libghostty-spm (DisplayLink)")

    if '.binaryTarget(name: "libghostty", path: "GhosttyKit.xcframework")' not in text:
        text, count = re.subn(
            r'\.binaryTarget\(\s*name:\s*"libghostty",\s*url:\s*"[^"]+",\s*checksum:\s*"[^"]+"\s*\)',
            '.binaryTarget(name: "libghostty", path: "GhosttyKit.xcframework")',
            text,
            count=1,
        )
        if count != 1:
            raise RuntimeError("manifest patch failed for libghostty-spm (binary target)")
    path.write_text(text)


def patch_swift_nio_ssh_manifest(path: Path) -> None:
    text = path.read_text()
    text = replace_once(
        text,
        '.package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),',
        '.package(path: "../swift-nio"),',
        "swift-nio-ssh -> swift-nio",
    )
    text = replace_once(
        text,
        '.package(url: "https://github.com/apple/swift-crypto.git", "1.0.0"..<"6.0.0"),',
        '.package(path: "../swift-crypto"),',
        "swift-nio-ssh -> swift-crypto",
    )
    text = replace_once(
        text,
        '.package(url: "https://github.com/apple/swift-atomics.git", from: "1.0.2"),',
        '.package(path: "../swift-atomics"),',
        "swift-nio-ssh -> swift-atomics",
    )
    path.write_text(text)


def patch_swift_nio_manifest(path: Path) -> None:
    old = '''if Context.environment["SWIFTCI_USE_LOCAL_DEPS"] == nil {
    package.dependencies += [
        .package(url: "https://github.com/apple/swift-atomics.git", from: "1.1.0"),
        .package(url: "https://github.com/apple/swift-collections.git", from: "1.1.0"),
        .package(url: "https://github.com/apple/swift-system.git", from: "1.4.0"),
    ]
} else {
    package.dependencies += [
        .package(path: "../swift-atomics"),
        .package(path: "../swift-collections"),
        .package(path: "../swift-system"),
    ]
}'''
    new = '''// Vendored by scripts/vendor-deps.py: resolve sibling packages locally.
package.dependencies += [
    .package(path: "../swift-atomics"),
    .package(path: "../swift-collections"),
    .package(path: "../swift-system"),
]'''
    path.write_text(replace_once(path.read_text(), old, new, "swift-nio dependencies"))


def patch_swift_crypto_manifest(path: Path) -> None:
    old = '''if ProcessInfo.processInfo.environment["SWIFTCI_USE_LOCAL_DEPS"] == nil {
    package.dependencies += [
        .package(url: "https://github.com/apple/swift-asn1.git", from: "1.2.0")
    ]
} else {
    package.dependencies += [
        .package(path: "../swift-asn1")
    ]
}'''
    new = '''// Vendored by scripts/vendor-deps.py: resolve sibling packages locally.
package.dependencies += [
    .package(path: "../swift-asn1")
]'''
    path.write_text(replace_once(path.read_text(), old, new, "swift-crypto dependencies"))


def patch_packages(vendor_dir: Path) -> None:
    patches = {
        "iroh-ffi": patch_iroh_manifest,
        "libghostty-spm": patch_libghostty_manifest,
        "swift-nio-ssh": patch_swift_nio_ssh_manifest,
        "swift-nio": patch_swift_nio_manifest,
        "swift-crypto": patch_swift_crypto_manifest,
    }
    for name, patcher in patches.items():
        manifest = vendor_dir / name / "Package.swift"
        if not manifest.is_file():
            raise RuntimeError(f"missing manifest: {manifest}")
        patcher(manifest)

    for name in patches:
        text = (vendor_dir / name / "Package.swift").read_text()
        if ".package(url:" in text:
            raise RuntimeError(f"{name}: Package.swift still contains a remote package")
        if re.search(r'\.binaryTarget\(\s*name:\s*"[^"]+",\s*url:', text, re.S):
            raise RuntimeError(f"{name}: Package.swift still contains a remote binary target")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--proxy",
        metavar="URL",
        help="Proxy URL passed to curl for downloads (default: curl's HTTPS_PROXY/ALL_PROXY environment)",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Download every package and artifact again even if already present",
    )
    parser.add_argument(
        "--vendor-dir",
        type=Path,
        default=Path(os.environ.get("RAEMOTE_VENDOR_DIR", DEFAULT_VENDOR)),
        help=f"Vendor directory (default: {DEFAULT_VENDOR})",
    )
    parser.add_argument(
        "--lock",
        type=Path,
        default=DEFAULT_LOCK,
        help=f"Vendor lock file (default: {DEFAULT_LOCK})",
    )
    args = parser.parse_args()

    vendor_dir = args.vendor_dir.resolve()
    lock = json.loads(args.lock.read_text())
    vendor_dir.mkdir(parents=True, exist_ok=True)

    for package in lock["packages"]:
        download_package(vendor_dir, package, args.proxy, args.force)
    for artifact in lock["artifacts"]:
        download_artifact(vendor_dir, artifact, args.proxy, args.force)

    patch_packages(vendor_dir)
    log(f"Vendor ready: {vendor_dir}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
