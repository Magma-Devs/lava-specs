#!/usr/bin/env python3
"""check_errors_schema.py — every spec's `errors` section against smart-router's JSON Schema
(Draft 2020-12; smart-router PRD for per-chain error classification, §2 and §8.1; MAG-5846).

    check_errors_schema.py <schema-dir> <catalog-dir>

schema-dir holds errors.v<N>.schema.json, copied from a smart-router release
(protocol/specvalidate), one per schema_version the router reads. Each section is validated
against the schema of its own schema_version, and every section in the catalog must carry the
same schema_version (PRD §2.1: a router drops a section of a version it doesn't know, whole).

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


def pointer(path):
    return "/" + "/".join(str(step) for step in path) if path else "(the section)"


def main(argv):
    if len(argv) != 3:
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    schema_dir, catalog = Path(argv[1]), Path(argv[2])
    if not schema_dir.is_dir() or not catalog.is_dir():
        print(f"not a directory: {schema_dir if not schema_dir.is_dir() else catalog}", file=sys.stderr)
        return 2

    validators = {}
    for path in sorted(schema_dir.glob("errors.v*.schema.json")):
        match = re.fullmatch(r"errors\.v(\d+)\.schema\.json", path.name)
        if not match:
            continue
        try:
            schema = json.loads(path.read_text())
            Draft202012Validator.check_schema(schema)
        except Exception as err:  # noqa: BLE001 — any unreadable schema stops the check
            print(f"{path}: not a Draft 2020-12 schema: {err}", file=sys.stderr)
            return 2
        validators[int(match.group(1))] = Draft202012Validator(schema)
    if not validators:
        print(f"no errors.v<N>.schema.json in {schema_dir}", file=sys.stderr)
        return 2

    fails, passes, versions = [], [], {}
    for path in sorted(catalog.glob("*.json")):
        if path.name == "compatibility.json":
            continue
        try:
            document = json.loads(path.read_text())
        except (OSError, ValueError) as err:
            print(f"{path}: {err}", file=sys.stderr)
            return 2
        for spec in (document.get("proposal") or {}).get("specs") or []:
            if not isinstance(spec, dict) or spec.get("errors") is None:
                continue
            index, section = spec.get("index", "?"), spec["errors"]
            version = section.get("schema_version") if isinstance(section, dict) else None
            if not isinstance(version, int) or isinstance(version, bool):
                fails.append(f"FAIL|{path.name}|{index}|/schema_version|an integer schema_version is required")
                continue
            versions.setdefault(version, []).append(index)
            validator = validators.get(version)
            if validator is None:
                known = ", ".join(str(v) for v in sorted(validators))
                fails.append(f"FAIL|{path.name}|{index}|/schema_version|schema_version {version}: the router release reads {known}")
                continue
            errors = sorted(validator.iter_errors(section), key=lambda e: list(e.absolute_path))
            for error in errors:
                fails.append(f"FAIL|{path.name}|{index}|{pointer(error.absolute_path)}|{error.message}")
            if not errors:
                passes.append(f"PASS|{path.name}|{index}|v{version}")

    if len(versions) > 1:
        spread = "; ".join(f"v{v}: {', '.join(specs)}" for v, specs in sorted(versions.items()))
        fails.append(f"FAIL|||/schema_version|every section carries one schema_version, and the catalog mixes {spread}")

    print("=== PASS ===")
    print("\n".join(passes))
    print("=== FAIL ===")
    print("\n".join(fails))
    if fails:
        print(f"RESULT: FAIL ({len(fails)} finding(s))")
        return 1
    print(f"RESULT: PASS ({len(passes)} section(s))")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
