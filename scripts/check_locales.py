#!/usr/bin/env python3
"""Validate the Concat locale files against the English baseline.

Checks, in order of severity:

* invalid JSON, duplicate keys, missing ``_`` metadata or non-string values -> error
* keys that do not exist in ``en.json`` -> error (they would never be used)
* empty / whitespace-only translations -> error
* placeholder sets that differ from English -> error
* keys missing from a locale -> warning (the UI falls back to English)

Run from anywhere: ``python scripts/check_locales.py``.
Use ``--strict`` to turn missing keys into errors once translations catch up.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LOCALES_DIR = ROOT / "port" / "engine" / "crates" / "concat" / "locales"
BASELINE = "en.json"
PLACEHOLDER = re.compile(r"\{[A-Za-z0-9_]+\}")


def load_json(path: Path) -> tuple[dict, list[str]]:
    duplicates: list[str] = []

    def hook(pairs):
        seen: dict = {}
        for key, value in pairs:
            if key in seen:
                duplicates.append(key)
            seen[key] = value
        return seen

    data = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=hook)
    if not isinstance(data, dict):
        raise ValueError("top-level JSON value is not an object")
    return data, duplicates


def placeholders(value: str) -> set[str]:
    return set(PLACEHOLDER.findall(value))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--strict", action="store_true", help="treat missing keys as errors")
    parser.add_argument("--locales-dir", type=Path, default=LOCALES_DIR)
    args = parser.parse_args()

    locales_dir: Path = args.locales_dir
    if not locales_dir.is_dir():
        print(f"error: locale directory not found: {locales_dir}", file=sys.stderr)
        return 1

    files = sorted(locales_dir.glob("*.json"))
    if not files:
        print(f"error: no locale files in {locales_dir}", file=sys.stderr)
        return 1

    baseline_path = locales_dir / BASELINE
    if not baseline_path.is_file():
        print(f"error: baseline {BASELINE} is missing", file=sys.stderr)
        return 1

    errors: list[str] = []
    warnings: list[str] = []

    try:
        baseline, duplicates = load_json(baseline_path)
    except (OSError, ValueError, json.JSONDecodeError) as exc:
        print(f"error: cannot read {BASELINE}: {exc}", file=sys.stderr)
        return 1
    if duplicates:
        errors.append(f"{BASELINE}: duplicate keys: {', '.join(sorted(set(duplicates)))}")

    base_keys = {key for key in baseline if key != "_"}
    base_placeholders = {
        key: placeholders(value)
        for key, value in baseline.items()
        if key != "_" and isinstance(value, str)
    }
    print(f"baseline {BASELINE}: {len(base_keys)} keys, {len(files)} locale files")

    for path in files:
        name = path.name
        try:
            data, duplicates = load_json(path)
        except (OSError, ValueError, json.JSONDecodeError) as exc:
            errors.append(f"{name}: invalid JSON: {exc}")
            continue

        if duplicates:
            errors.append(f"{name}: duplicate keys: {', '.join(sorted(set(duplicates)))}")

        metadata = data.get("_")
        if not isinstance(metadata, dict) or not str(metadata.get("name", "")).strip():
            errors.append(f"{name}: missing \"_\": {{\"name\": ...}} metadata")

        keys = {key for key in data if key != "_"}
        missing = sorted(base_keys - keys)
        extra = sorted(keys - base_keys)
        if extra:
            errors.append(f"{name}: {len(extra)} key(s) not in {BASELINE}: {', '.join(extra[:8])}")
        if missing:
            level = errors if args.strict else warnings
            level.append(
                f"{name}: {len(missing)} key(s) missing, falls back to English: "
                + ", ".join(missing[:8])
                + (" ..." if len(missing) > 8 else "")
            )

        empties = sorted(
            key for key in keys if not isinstance(data.get(key), str) or not data[key].strip()
        )
        if empties:
            errors.append(f"{name}: {len(empties)} empty or non-string value(s): {', '.join(empties[:8])}")

        mismatched = sorted(
            key
            for key in keys & base_keys
            if isinstance(data.get(key), str)
            and placeholders(data[key]) != base_placeholders.get(key, set())
        )
        if mismatched:
            errors.append(
                f"{name}: placeholder mismatch in {len(mismatched)} key(s): "
                + ", ".join(mismatched[:8])
            )

        status = "ok" if not missing and not extra and not empties and not mismatched else "check"
        print(f"  {name:<18} {len(keys):>5} keys  {status}")

    for message in warnings:
        print(f"warning: {message}")
    for message in errors:
        print(f"error: {message}", file=sys.stderr)

    print(f"{len(warnings)} warning(s), {len(errors)} error(s)")
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
