#!/usr/bin/env python3
"""Repository hygiene checks that do not need a HarmonyOS toolchain.

* tracked signing material / private keys / tokens -> error
* tracked files larger than 25 MiB -> error, larger than 10 MiB -> warning
* required community and legal files -> error
* relative links in the main documentation -> warning (``--strict-links`` -> error)

Run from anywhere: ``python scripts/check_repo.py``.
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
import urllib.parse
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

REQUIRED = [
    "README.md",
    "README.en.md",
    "LICENSE",
    "NOTICE",
    "PRIVACY.md",
    "CHANGELOG.md",
    "CONTRIBUTING.md",
    "SECURITY.md",
    "SUPPORT.md",
    "CODE_OF_CONDUCT.md",
    "TRANSLATING.md",
    "TRADEMARK.md",
    "docs/FAQ.md",
    "docs/MODELS.md",
    "docs/SIGNING.md",
    "docs/KEYBOARD_SHORTCUTS.md",
    "docs/README.md",
    ".github/CODEOWNERS",
    ".github/dependabot.yml",
]

FORBIDDEN_SUFFIXES = {
    ".p12",
    ".pfx",
    ".cer",
    ".p7b",
    ".csr",
    ".jks",
    ".keystore",
    ".mobileprovision",
}

FORBIDDEN_PATHS = [
    "projects/signature/",
    "projects/prebuilt/",
    "port/testdata/",
]

SENSITIVE = [
    ("signing password field", re.compile(r'"(?:keyPassword|storePassword)"\s*:')),
    (
        "private key block",
        re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----"),
    ),
    ("GitHub token", re.compile(r"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{30,}\b")),
    ("fine-grained GitHub token", re.compile(r"\bgithub_pat_[A-Za-z0-9_]{20,}\b")),
    ("AWS access key", re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
]

LINK_DOCS = [
    "README.md",
    "README.en.md",
    "SUPPORT.md",
    "CONTRIBUTING.md",
    "SECURITY.md",
    "CODE_OF_CONDUCT.md",
    "CHANGELOG.md",
    "PRIVACY.md",
    "TRANSLATING.md",
    "TRADEMARK.md",
    "docs/FAQ.md",
    "docs/MODELS.md",
    "docs/SIGNING.md",
    "docs/KEYBOARD_SHORTCUTS.md",
    "docs/README.md",
]

MARKDOWN_LINK = re.compile(r"!?\[[^\]]*\]\(([^)\s]+)")
HTML_LINK = re.compile(r"""(?:src|href)\s*=\s*["']([^"']+)["']""")
SKIP_PREFIXES = ("http://", "https://", "mailto:", "tel:", "data:", "#", "//")


def tracked_files() -> list[Path]:
    try:
        output = subprocess.run(
            ["git", "-C", str(ROOT), "ls-files", "-z"],
            check=True,
            capture_output=True,
        ).stdout
    except (OSError, subprocess.CalledProcessError):
        files: list[Path] = []
        ignored = {".git", "node_modules", "target", "build", "oh_modules", ".hvigor"}
        for base, dirs, names in os.walk(ROOT):
            dirs[:] = [name for name in dirs if name not in ignored]
            files.extend(Path(base) / name for name in names)
        return files
    return [ROOT / name for name in output.decode("utf-8").split("\0") if name]


def relative(path: Path) -> str:
    return path.relative_to(ROOT).as_posix()


def scan_sensitive(files: list[Path]) -> list[str]:
    errors: list[str] = []
    for path in files:
        try:
            if path.stat().st_size > 2 * 1024 * 1024:
                continue
            raw = path.read_bytes()
            if b"\0" in raw:
                continue
            text = raw.decode("utf-8", "ignore")
        except OSError:
            continue
        for label, pattern in SENSITIVE:
            if pattern.search(text):
                errors.append(f"{relative(path)}: looks like a {label}")
    return errors


def check_sizes(files: list[Path], max_mib: float, warn_mib: float) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    warnings: list[str] = []
    for path in files:
        try:
            size = path.stat().st_size
        except OSError:
            continue
        if size > max_mib * 1024 * 1024:
            errors.append(f"{relative(path)}: {size / 1024 / 1024:.1f} MiB (limit {max_mib:g} MiB)")
        elif size > warn_mib * 1024 * 1024:
            warnings.append(f"{relative(path)}: {size / 1024 / 1024:.1f} MiB (large file)")
    return errors, warnings


def check_paths(files: list[Path]) -> list[str]:
    errors: list[str] = []
    for path in files:
        name = relative(path)
        if path.suffix.lower() in FORBIDDEN_SUFFIXES:
            errors.append(f"{name}: signing material must not be tracked")
        for prefix in FORBIDDEN_PATHS:
            if name.startswith(prefix):
                errors.append(f"{name}: generated / sensitive directory must not be tracked")
    return errors


def check_build_profile() -> list[str]:
    path = ROOT / "projects" / "build-profile.json5"
    if not path.is_file():
        return ["projects/build-profile.json5: missing"]
    text = path.read_text(encoding="utf-8", errors="ignore")
    errors = []
    for label, pattern in SENSITIVE[:1]:
        if pattern.search(text):
            errors.append(f"projects/build-profile.json5: contains a {label}; use local signing config")
    return errors


def check_links(files: list[Path]) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    warnings: list[str] = []
    for name in LINK_DOCS:
        path = ROOT / name
        if not path.is_file():
            errors.append(f"{name}: missing (cannot check links)")
            continue
        text = path.read_text(encoding="utf-8", errors="ignore")
        targets = MARKDOWN_LINK.findall(text) + HTML_LINK.findall(text)
        for target in targets:
            target = target.strip().strip("<>")
            if not target or target.startswith(SKIP_PREFIXES):
                continue
            if "{" in target or "}" in target or "*" in target:
                continue
            local = urllib.parse.unquote(target.split("#", 1)[0].split("?", 1)[0])
            if not local:
                continue
            if local.startswith("/"):
                resolved = (ROOT / local.lstrip("/")).resolve()
            else:
                resolved = (path.parent / local).resolve()
            try:
                resolved.relative_to(ROOT)
            except ValueError:
                warnings.append(f"{name}: link escapes the repository: {target}")
                continue
            if not resolved.exists():
                warnings.append(f"{name}: broken relative link: {target}")
    return errors, warnings


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--strict-links", action="store_true", help="treat broken links as errors")
    parser.add_argument("--max-mib", type=float, default=25.0)
    parser.add_argument("--warn-mib", type=float, default=10.0)
    args = parser.parse_args()

    files = tracked_files()
    errors: list[str] = []
    warnings: list[str] = []

    missing = [name for name in REQUIRED if not (ROOT / name).is_file()]
    errors.extend(f"{name}: required file is missing" for name in missing)

    errors.extend(check_paths(files))
    errors.extend(scan_sensitive(files))
    errors.extend(check_build_profile())

    size_errors, size_warnings = check_sizes(files, args.max_mib, args.warn_mib)
    errors.extend(size_errors)
    warnings.extend(size_warnings)

    link_errors, link_warnings = check_links(files)
    if args.strict_links:
        errors.extend(link_errors + link_warnings)
    else:
        errors.extend(link_errors)
        warnings.extend(link_warnings)

    print(f"checked {len(files)} tracked files")
    for message in warnings:
        print(f"warning: {message}")
    for message in errors:
        print(f"error: {message}", file=sys.stderr)
    print(f"{len(warnings)} warning(s), {len(errors)} error(s)")
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
