#!/usr/bin/env python3
"""check_required_checks.py — every check main's ruleset requires is one a workflow reports on every
pull request, and one that can't pass by being skipped (MAG-6101).

    check_required_checks.py <ruleset.json> <workflows-dir>

ruleset.json is .github/rulesets/main.json: what a lava-specs admin applies to main (README,
"Required on main"). GitHub enforces the ruleset it holds, not this file, so this keeps the file in
step with the workflows it names. For each required check:

  - it names GitHub Actions (integration_id 15368). A check without one is satisfied by a commit
    status of that name, which anyone who can write to the repository can set;
  - exactly one job, in a workflow that runs on pull_request, reports that name. A job's name is
    expanded over its matrix when the matrix is literal lists, or include entries alone. A name
    built from a matrix the workflow computes (the validator's per-release jobs) changes with each
    release, so a ruleset can't require it: require the job that aggregates them. With no job reporting it, every PR waits
    for it forever;
  - the workflow runs on every pull request to main: no paths or paths-ignore filter, a branches
    filter that takes main (read in order, as GitHub does: a later !main leaves it out), and types
    (when listed) that include opened, synchronize and reopened.
    A PR the filter leaves out, or a push to one, never gets the check and waits for it;
  - the job can't be skipped, since GitHub counts a skipped required check as passed. A job with
    needs is skipped when one of them fails unless its `if:` is always() or !cancelled(), and any
    other `if:` skips it when false: a required job's `if:` is one of those two, and a job with
    needs has one.

Prints PASS|<check>|<workflow file>:<job id> or FAIL|<check>|<reason>, one line per check.
Exit: 0 PASS · 1 FAIL · 2 usage or unreadable input.
"""
import fnmatch
import itertools
import json
import re
import sys
from pathlib import Path

try:
    import yaml
except ImportError:
    print("check_required_checks.py needs the PyYAML package (pip install pyyaml)", file=sys.stderr)
    sys.exit(2)

GITHUB_ACTIONS = 15368
PR_TYPES = {"opened", "synchronize", "reopened"}
NOT_SKIPPED = {"always()", "!cancelled()"}
EXPR = re.compile(r"\$\{\{\s*(.*?)\s*\}\}")


class Unreadable(Exception):
    pass


class WorkflowLoader(yaml.SafeLoader):
    """Reads a workflow's booleans as GitHub does: its parser (actions/runner, YamlObjectReader) takes
    YAML 1.2's core schema, where only true and false (as true, True or TRUE) are booleans. PyYAML
    reads YAML 1.1, where yes, no, on and off are too; GitHub keeps those as strings ("yes")."""


WorkflowLoader.yaml_implicit_resolvers = {
    first: [(tag, regexp) for tag, regexp in resolvers if tag != "tag:yaml.org,2002:bool"]
    for first, resolvers in yaml.SafeLoader.yaml_implicit_resolvers.items()
}
WorkflowLoader.add_implicit_resolver(
    "tag:yaml.org,2002:bool", re.compile(r"^(?:true|True|TRUE|false|False|FALSE)$"), list("tTfF"))


def load(path, parse):
    try:
        return parse(Path(path).read_text())
    except (OSError, ValueError, yaml.YAMLError) as e:
        raise Unreadable(f"{path}: {e}") from e


def pull_request_trigger(wf):
    """The workflow's pull_request trigger as a dict ({} when it takes the defaults), or None."""
    on = wf.get("on", wf.get(True))  # "on" with WorkflowLoader; a YAML 1.1 reader makes it True
    if on == "pull_request" or (isinstance(on, list) and "pull_request" in on):
        return {}
    if isinstance(on, dict) and "pull_request" in on:
        return on["pull_request"] or {}
    return None


def matches_main(patterns):
    """Whether a branches list matches main as GitHub reads one: in order, the last pattern that
    matches decides, and a pattern starting with ! excludes what it matches (['**', '!main'] leaves
    main out)."""
    matched = False
    for pattern in patterns:
        negated = str(pattern).startswith("!")
        if fnmatch.fnmatchcase("main", str(pattern)[1:] if negated else str(pattern)):
            matched = not negated
    return matched


def trigger_problem(pr):
    """Why the trigger misses some pull requests to main, or None."""
    for key in ("paths", "paths-ignore"):
        if key in pr:
            return f"its pull_request trigger has a {key} filter: a PR the filter leaves out never gets the check"
    branches = pr.get("branches")
    if branches is not None and not matches_main(branches):
        return "its pull_request trigger's branches filter leaves out main"
    if matches_main(pr.get("branches-ignore") or []):
        return "its pull_request trigger's branches-ignore filter leaves out main"
    types = pr.get("types")
    if types is not None and not PR_TYPES <= set(types):
        missing = ", ".join(sorted(PR_TYPES - set(types)))
        return f"its pull_request trigger leaves out {missing}: those events never get the check"
    return None


def matrix_value(value):
    """A matrix value as GitHub writes it in a check's name (actions/runner, BooleanExpressionData and
    NumberExpressionData): true and false in lower case, and a number in .NET's G15 format, so 3.0 is 3."""
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, float):
        return format(value, ".15G")
    return str(value)


def literal_matrix(matrix, keys):
    """Each combination of the matrix's values for keys, as dicts; None when the guard can't list
    them: a value from an expression, or include or exclude beside lists, which it doesn't expand.
    A matrix of include entries alone runs one job per entry, so its entries are the combinations."""
    if not isinstance(matrix, dict) or "exclude" in matrix:
        return None
    if "include" in matrix:
        entries = matrix["include"]
        if set(matrix) != {"include"} or not isinstance(entries, list) or not entries:
            return None
        if not all(isinstance(e, dict) and all(isinstance(e.get(k), (str, int, float)) for k in keys) for e in entries):
            return None
        return [{k: matrix_value(e[k]) for k in keys} for e in entries]
    values = [matrix.get(k) for k in keys]
    if not all(isinstance(v, list) and v and all(isinstance(x, (str, int, float)) for x in v) for v in values):
        return None
    return [dict(zip(keys, (matrix_value(x) for x in combo))) for combo in itertools.product(*values)]


def check_names(job_id, job):
    """(names, None): the names the job's check runs carry. (None, pattern): the names come from
    something computed, and pattern matches any of them."""
    name = job.get("name")
    matrix = (job.get("strategy") or {}).get("matrix")
    exprs = [] if name is None else [m.group(1) for m in EXPR.finditer(name)]
    if not exprs:
        # A matrix job whose name carries no expression, named or not, gets the matrix's values added:
        # GitHub names its checks "<name or job id> (<value>, <value>)", never the bare name.
        base = job_id if name is None else name
        if matrix is None:
            return [base], None
        keys = [k for k in matrix if k not in ("include", "exclude")] if isinstance(matrix, dict) else []
        if not keys and isinstance(matrix, dict) and isinstance(matrix.get("include"), list):
            # An include-only matrix: its keys are the entries' own, which must be the same in each.
            # GitHub names each entry from its own values, so entries whose keys differ get names of
            # different lengths; the guard doesn't list those, and fails the check that needs them.
            entry_keys = [list(e) if isinstance(e, dict) else None for e in matrix["include"]]
            if entry_keys and all(k == entry_keys[0] for k in entry_keys):
                keys = entry_keys[0]
        combos = literal_matrix(matrix, keys) if keys else None
        if combos is None:
            return None, re.compile(rf"^{re.escape(base)} \(.+\)$")
        return [f"{base} ({', '.join(c[k] for k in keys)})" for c in combos], None

    pattern = re.compile("^" + ".+".join(re.escape(p) for p in EXPR.split(name)[::2]) + "$")
    if not all(e.startswith("matrix.") for e in exprs):
        return None, pattern
    keys = list(dict.fromkeys(e[len("matrix."):] for e in exprs))
    combos = literal_matrix(matrix, keys)
    if combos is None:
        return None, pattern
    return [EXPR.sub(lambda m, c=c: c[m.group(1)[len("matrix."):]], name) for c in combos], None


def skip_problem(job):
    """Why the job can be skipped on a pull request, or None."""
    cond = job.get("if")
    if cond is not None:
        bare = "".join(EXPR.sub(lambda m: m.group(1), str(cond)).split())
        if bare not in NOT_SKIPPED:
            return f"its `if: {cond}` skips it when false, and a skipped required check passes"
        return None
    if job.get("needs"):
        return "it has needs and no `if: always()` or `if: !cancelled()`: a failed need skips it, and a skipped required check passes"
    return None


def main(argv):
    if len(argv) != 3:
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    ruleset_path, workflows = argv[1], Path(argv[2])
    try:
        ruleset = load(ruleset_path, json.loads)
        jobs = []  # (file, job id, job, trigger problem)
        files = sorted(list(workflows.glob("*.yml")) + list(workflows.glob("*.yaml")))
        if not files:
            raise Unreadable(f"{workflows}: no workflow files")
        for f in files:
            wf = load(f, lambda text: yaml.load(text, Loader=WorkflowLoader))
            if not isinstance(wf, dict):
                raise Unreadable(f"{f}: not a workflow")
            pr = pull_request_trigger(wf)
            if pr is None:
                continue
            for job_id, job in (wf.get("jobs") or {}).items():
                jobs.append((f.name, job_id, job, trigger_problem(pr)))
    except Unreadable as e:
        print(f"check_required_checks.py: {e}", file=sys.stderr)
        return 2

    required = [c for r in ruleset.get("rules", []) if r.get("type") == "required_status_checks"
                for c in (r.get("parameters") or {}).get("required_status_checks", [])]
    if not required:
        print(f"FAIL|(ruleset)|{ruleset_path} requires no status check")
        return 1

    failed = False
    for check in required:
        context = check.get("context", "")
        reporters, computed = [], []
        for f, job_id, job, problem in jobs:
            names, pattern = check_names(job_id, job)
            if names is not None and context in names:
                reporters.append((f, job_id, job, problem))
            elif names is None and pattern.match(context):
                computed.append(f"{f}:{job_id}")
        reason = None
        if check.get("integration_id") != GITHUB_ACTIONS:
            reason = f"it doesn't name GitHub Actions (integration_id {GITHUB_ACTIONS}): a commit status of that name, which anyone with write access can set, would pass it"
        elif not reporters and computed:
            reason = (f"only {', '.join(computed)} could report it, and its name comes from a matrix this guard can't list "
                      "(values from an expression, include or exclude beside lists, or include entries whose keys differ): "
                      "require a check whose name doesn't change, or write the matrix as lists, or as include entries alone "
                      "with the same keys in each")
        elif not reporters:
            reason = "no job in a workflow that runs on pull_request reports it: every PR would wait for it"
        elif len(reporters) > 1:
            reason = "more than one job reports it: " + ", ".join(f"{f}:{j}" for f, j, _, _ in reporters)
        else:
            f, job_id, job, problem = reporters[0]
            problem = problem or skip_problem(job)
            if problem:
                reason = f"{f}:{job_id}: {problem}"
        if reason:
            failed = True
            print(f"FAIL|{context}|{reason}")
        else:
            print(f"PASS|{context}|{reporters[0][0]}:{reporters[0][1]}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
