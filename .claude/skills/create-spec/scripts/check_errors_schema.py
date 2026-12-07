#!/usr/bin/env python3
"""check_errors_schema.py — every spec's `errors` section against smart-router's JSON Schema
(Draft 2020-12; smart-router PRD for per-chain error classification, §2 and §8.1; MAG-5846).

    check_errors_schema.py <schema-dir> <catalog-dir> [<base-catalog-dir>]

schema-dir holds errors.v<N>.schema.json, copied from a smart-router release
(protocol/specvalidate), one per schema_version the router reads. Each section is validated
against the schema of its own schema_version, and every section in the catalog must carry the
same schema_version (PRD §2.1: a router drops a section of a version it doesn't know, whole).

With base-catalog-dir (the change's base tree), the base is checked too, and a finding the base
has as well (same file, spec, place and message) is main's: a warning, so a router release that
tightens the schema never fails a change that didn't add the finding. A finding in a row or a shape
is placed by that item's id, not its position, so a row inserted above it doesn't make it new
(MAG-6081). Without the base, every finding fails: the push to main, and the scheduled run over
the whole catalog.

The catalog is catalog-dir's top-level *.json files other than compatibility.json: specs live flat
at the repository root, and what sits below (skill fixtures) is not the catalog.

Exit: 0 PASS · 1 FAIL · 2 usage or unreadable input.
"""
import json
import re
import sys
from pathlib import Path

try:
    from jsonschema import Draft202012Validator
except ImportError:
    print("check_errors_schema.py needs the jsonschema package (pip install 'jsonschema>=4.18')", file=sys.stderr)
    sys.exit(2)


class Unreadable(Exception):
    pass


def pointer(path):
    return "/" + "/".join(str(step) for step in path) if path else "(the section)"


def place(section, path):
    """Where a finding is, for matching it with the base's: its pointer, with a row's or a shape's
    position replaced by that item's id when it has one."""
    steps = list(path)
    if len(steps) >= 2 and steps[0] in ("rows", "shapes") and isinstance(steps[1], int):
        items = section.get(steps[0]) if isinstance(section, dict) else None
        if isinstance(items, list) and 0 <= steps[1] < len(items):
            item = items[steps[1]]
            if isinstance(item, dict) and isinstance(item.get("id"), str):
                steps[1] = "id=" + item["id"]
    return pointer(steps)


def load_validators(schema_dir):
    validators = {}
    for path in sorted(schema_dir.glob("errors.v*.schema.json")):
        match = re.fullmatch(r"errors\.v(\d+)\.schema\.json", path.name)
        if not match:
            continue
        try:
            schema = json.loads(path.read_text())
            Draft202012Validator.check_schema(schema)
        except Exception as err:  # noqa: BLE001 — any unreadable schema stops the check
            raise Unreadable(f"{path}: not a Draft 2020-12 schema: {err}") from err
        validators[int(match.group(1))] = Draft202012Validator(schema)
    if not validators:
        raise Unreadable(f"no errors.v<N>.schema.json in {schema_dir}")
    return validators


def finding(file, index, where, message, matched_at=None):
    return (file, index, where, message), (file, index, matched_at or where, message)


def check(validators, catalog):
    """The catalog's findings as ((file, index, pointer, message), key), the key being what a
    finding is matched by (its place for the pointer), and its passing sections."""
    findings, passes, versions = [], [], {}
    for path in sorted(catalog.glob("*.json")):
        if path.name == "compatibility.json":
            continue
        try:
            document = json.loads(path.read_text())
        except (OSError, ValueError) as err:
            raise Unreadable(f"{path}: {err}") from err
        for spec in (document.get("proposal") or {}).get("specs") or []:
            if not isinstance(spec, dict) or spec.get("errors") is None:
                continue
            index, section = spec.get("index", "?"), spec["errors"]
            version = section.get("schema_version") if isinstance(section, dict) else None
            if not isinstance(version, int) or isinstance(version, bool):
                findings.append(finding(path.name, index, "/schema_version", "an integer schema_version is required"))
                continue
            versions.setdefault(version, []).append(index)
            validator = validators.get(version)
            if validator is None:
                known = ", ".join(str(v) for v in sorted(validators))
                findings.append(finding(path.name, index, "/schema_version", f"schema_version {version}: the router release reads {known}"))
                continue
            errors = sorted(validator.iter_errors(section), key=lambda e: list(e.absolute_path))
            for error in errors:
                findings.append(finding(path.name, index, pointer(error.absolute_path), error.message,
                                        place(section, error.absolute_path)))
            if not errors:
                passes.append(f"PASS|{path.name}|{index}|v{version}")
    if len(versions) > 1:
        spread = "; ".join(f"v{v}: {', '.join(specs)}" for v, specs in sorted(versions.items()))
        findings.append(finding("", "", "/schema_version", f"every section carries one schema_version, and the catalog mixes {spread}"))
    return findings, passes


def main(argv):
    if len(argv) not in (3, 4):
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    schema_dir, catalog = Path(argv[1]), Path(argv[2])
    base = Path(argv[3]) if len(argv) == 4 else None
    for directory in (schema_dir, catalog, base):
        if directory is not None and not directory.is_dir():
            print(f"not a directory: {directory}", file=sys.stderr)
            return 2
    try:
        validators = load_validators(schema_dir)
        findings, passes = check(validators, catalog)
        known = {key for _, key in check(validators, base)[0]} if base is not None else set()
    except Unreadable as err:
        print(err, file=sys.stderr)
        return 2

    fails = [f for f, key in findings if key not in known]
    warns = [f for f, key in findings if key in known]
    print("=== PASS ===")
    print("\n".join(passes))
    print("=== WARN (the base has it too) ===")
    print("\n".join("WARN|" + "|".join(f) for f in warns))
    print("=== FAIL ===")
    print("\n".join("FAIL|" + "|".join(f) for f in fails))
    if fails:
        print(f"RESULT: FAIL ({len(fails)} finding(s) this change adds, {len(warns)} from before it)")
        return 1
    print(f"RESULT: PASS ({len(passes)} section(s), {len(warns)} finding(s) from before this change)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
