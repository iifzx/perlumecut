#!/usr/bin/env python3
"""Publish site/ to the gh-pages branch used by GitHub Pages.

The repository token available on this machine has no `workflow` scope, so the
Pages workflow file cannot be pushed. The site is therefore published as a
plain `gh-pages` branch (Pages build type: legacy). Run this after changing
anything under site/:

    python scripts/publish_site.py

The branch is rebuilt from scratch on every run, so deleted files do not linger.
"""

from __future__ import annotations

import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SITE = ROOT / "site"
WORK = ROOT / ".shots" / "site-publish"


def run(args: list[str], cwd: Path) -> None:
    print("+", " ".join(args))
    subprocess.run(args, cwd=cwd, check=True)


def main() -> None:
    if not (SITE / "index.html").exists():
        raise SystemExit("site/index.html is missing")

    if WORK.exists():
        shutil.rmtree(WORK)
    shutil.copytree(SITE, WORK)
    shutil.rmtree(WORK / ".git", ignore_errors=True)

    run(["git", "init", "-b", "gh-pages"], WORK)
    run(["git", "config", "user.name", "iifzx"], WORK)
    run(["git", "config", "user.email", "iifzx@users.noreply.github.com"], WORK)
    run(["git", "add", "-A"], WORK)
    run(["git", "commit", "-m", "deploy: publish PerlumeCut site"], WORK)

    remote = subprocess.check_output(
        ["git", "-C", str(ROOT), "remote", "get-url", "origin"], text=True
    ).strip()
    run(["git", "remote", "add", "origin", remote], WORK)
    run(["git", "push", "-f", "origin", "gh-pages"], WORK)
    print("published site/ to gh-pages")


if __name__ == "__main__":
    main()
