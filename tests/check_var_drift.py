#!/usr/bin/env python3
"""Heuristic check for Jinja variable drift between what roles/playbooks
reference via {{ }} and what's actually documented as a required
variable (group_vars/all/vars.yml.example, vault.yml.example) or defined
locally (vars:, vars_prompt:, register:, set_fact:).

NOT a full Jinja parser -- string literals are stripped and only the
segment before the first top-level `|` is tokenized. That covers every
pattern actually used in this repo's playbooks/roles as of writing, but
is still a heuristic: treat its output as a lead to investigate, not a
certified result.

Usage:
    python tests/check_var_drift.py

Exit code 1 if anything looks undefined, 0 otherwise -- safe to wire
into CI once .github/workflows exists.
"""
import re
import sys
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parents[1]

# Ansible/Jinja names that are always "defined" without appearing in
# vars.yml.example, vault.yml.example, vars:, vars_prompt:, register:, or
# set_fact: -- magic variables Ansible provides for free.
BUILTIN_IGNORE = {
    "item", "hostvars", "groups", "group_names", "inventory_hostname",
    "playbook_dir", "role_path", "omit", "lookup", "ansible_host",
    "ansible_facts", "ansible_version", "true", "false", "none",
    # Jinja inline-conditional/boolean keywords (e.g. "{{ 4 if item.weak
    # else 24 }}") -- these look like bare identifiers to IDENT_RE but
    # aren't variables.
    "if", "else", "elif", "and", "or", "not", "in", "is",
}

JINJA_EXPR_RE = re.compile(r"\{\{(.+?)\}\}", re.S)
QUOTED_RE = re.compile(r"'[^']*'|\"[^\"]*\"")
IDENT_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


def extract_referenced_vars(text):
    """Return {varname: always_has_default} for every {{ }} expression's
    base identifier(s). always_has_default is True only if EVERY
    occurrence of that name in `text` was guarded by a `| default(...)`
    filter somewhere in the same expression -- those are legitimately
    optional overrides, not missing required variables."""
    found = {}
    for m in JINJA_EXPR_RE.finditer(text):
        expr = QUOTED_RE.sub("", m.group(1))
        has_default = "default(" in expr
        first_segment = expr.split("|", 1)[0]
        for tok in IDENT_RE.finditer(first_segment):
            name = tok.group(0)
            start = tok.start()
            if start > 0 and first_segment[start - 1] == ".":
                continue  # attribute access (foo.bar), not a base var
            found[name] = found.get(name, True) and has_default
    return found


def walk_strings(node):
    if isinstance(node, str):
        yield node
    elif isinstance(node, dict):
        for v in node.values():
            yield from walk_strings(v)
    elif isinstance(node, list):
        for v in node:
            yield from walk_strings(v)


def collect_local_defs(node, defs):
    """Recursively collect vars:, vars_prompt:, register:, set_fact: names
    from a parsed playbook/role-tasks structure."""
    if isinstance(node, dict):
        if isinstance(node.get("vars"), dict):
            defs.update(node["vars"].keys())
        if isinstance(node.get("vars_prompt"), list):
            for vp in node["vars_prompt"]:
                if isinstance(vp, dict) and "name" in vp:
                    defs.add(vp["name"])
        if isinstance(node.get("register"), str):
            defs.add(node["register"])
        for sf_key in ("set_fact", "ansible.builtin.set_fact"):
            if isinstance(node.get(sf_key), dict):
                defs.update(node[sf_key].keys())
        for v in node.values():
            collect_local_defs(v, defs)
    elif isinstance(node, list):
        for v in node:
            collect_local_defs(v, defs)


def load_yaml_keys(path):
    if not path.exists():
        return set()
    data = yaml.safe_load(path.read_text()) or {}
    return set(data.keys()) if isinstance(data, dict) else set()


def main():
    yaml_files = sorted(
        list(REPO_ROOT.glob("*.yml")) + list(REPO_ROOT.glob("roles/**/tasks/*.yml"))
    )

    defined = set(BUILTIN_IGNORE)
    defined |= load_yaml_keys(REPO_ROOT / "group_vars" / "all" / "vars.yml.example")
    defined |= load_yaml_keys(REPO_ROOT / "group_vars" / "all" / "vault.yml.example")

    referenced = {}  # varname -> {"files": set(...), "always_has_default": bool}

    def record(name, has_default, file_str):
        entry = referenced.setdefault(name, {"files": set(), "always_has_default": True})
        entry["files"].add(file_str)
        entry["always_has_default"] = entry["always_has_default"] and has_default

    for f in yaml_files:
        try:
            data = yaml.safe_load(f.read_text())
        except yaml.YAMLError as exc:
            print(f"WARN: could not parse {f.relative_to(REPO_ROOT)}: {exc}", file=sys.stderr)
            continue
        if data is None:
            continue
        collect_local_defs(data, defined)
        rel = str(f.relative_to(REPO_ROOT))
        for s in walk_strings(data):
            for name, has_default in extract_referenced_vars(s).items():
                record(name, has_default, rel)

    # inventory.ini.example isn't YAML -- scan its raw text the same way.
    inventory_example = REPO_ROOT / "inventory.ini.example"
    if inventory_example.exists():
        rel = str(inventory_example.relative_to(REPO_ROOT))
        for name, has_default in extract_referenced_vars(inventory_example.read_text()).items():
            record(name, has_default, rel)

    undefined = {name: info for name, info in referenced.items() if name not in defined}
    required_drift = {n: i for n, i in undefined.items() if not i["always_has_default"]}
    optional_undocumented = {n: i for n, i in undefined.items() if i["always_has_default"]}

    print(
        f"Scanned {len(yaml_files) + 1} file(s). "
        f"{len(defined)} names considered defined, {len(referenced)} distinct names referenced.\n"
    )

    if optional_undocumented:
        print("Optional overrides (always guarded by | default(...), not required -- informational only):\n")
        for name, info in sorted(optional_undocumented.items()):
            print(f"  {name}  ({', '.join(sorted(info['files']))})")
        print()

    if not required_drift:
        print(
            "No required-variable drift found: every {{ var }} base name without a "
            "default resolves to vars.yml.example, vault.yml.example, a "
            "vars:/vars_prompt:/register:/set_fact:, or the builtin ignore-list."
        )
        return 0

    print("POTENTIAL DRIFT -- referenced via {{ }} with no default, but never defined anywhere this script checked:\n")
    for name, info in sorted(required_drift.items()):
        print(f"  {name}")
        for f in sorted(info["files"]):
            print(f"      referenced in {f}")
    print(
        "\nThis is a heuristic Jinja scan, not a full parser -- false positives are "
        "possible (e.g. a var set dynamically via include_vars, or a shape this "
        "script's set_fact/register detection doesn't recognize). Review each one "
        "before assuming it's a real bug."
    )
    return 1


if __name__ == "__main__":
    sys.exit(main())
