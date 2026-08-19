# Tests

Three kinds of check, in increasing order of how much live infrastructure
they need:

| Path | Needs live infra? | What it checks |
|---|---|---|
| `tests/unit/` | No | Pure-Python logic in `scripts/vmware_guestexec.py` |
| `tests/check_var_drift.py` | No | `{{ var }}` references vs. what's actually documented/defined |
| `tests/smoke/*.smoke.yml` | Yes | Real AD/DNS/VMware state, staged to match how far the build has gotten |
| `tests/run_idempotency_check.ps1` | Yes | Re-running a playbook against already-built state changes nothing |

## Unit tests (no infra required)

```
pip install -r requirements-dev.txt
pytest
```

Covers `scripts/vmware_guestexec.py`'s `find_vm`/`run`/`main` -- polling,
timeout, `--no-wait`, exit-code mapping, and the credentials-never-in-argv
property the script's own docstring claims. pyVim/pyVmomi are stubbed
(see `tests/conftest.py`), so this runs without a real pyvmomi install or
any ESXi connectivity.

## Variable drift check (no infra required)

```
python tests/check_var_drift.py
```

Scans every playbook, `roles/**/tasks/*.yml`, and `inventory.ini.example`
for `{{ var }}` references, and flags any base variable name that isn't
covered by `group_vars/all/vars.yml.example`, `vault.yml.example`, a
`vars:`/`vars_prompt:`/`register:`/`set_fact:` in the same file, or a
short built-in-Ansible-magic-var ignore-list. It's a heuristic regex/YAML
scan, not a real Jinja parser -- treat findings as leads, not certainties.

The checked-in examples include every variable currently referenced by
the inventory and playbooks. Keep this check in the offline validation
loop so a newly-added variable cannot silently drift out of the example
configuration.

## Smoke playbooks (need live infra)

One file per build stage, numbered to match the order you'd actually run
things in. Each is read-only (assertions only, `changed_when: false`
where relevant) except where a task genuinely needs to register facts to
check them. Run whichever stage matches how far you've gotten:

```
ansible-playbook -i inventory.ini tests/smoke/00_template_prep.smoke.yml
ansible-playbook -i inventory.ini tests/smoke/10_dc_provision.smoke.yml -e "dc_hostname=DC01 oob_port_group=Tools inband_port_group=Vlan20"
ansible-playbook -i inventory.ini tests/smoke/20_forest_and_dns.smoke.yml -e "domain_name=lab.local dns_forwarder_ip=192.168.200.1 dc_reverse_zone_name=20.20.10.in-addr.arpa"
ansible-playbook -i inventory.ini tests/smoke/30_enterprise_structure.smoke.yml -e "domain_name=lab.local"
ansible-playbook -i inventory.ini tests/smoke/40_domain_join.smoke.yml -e "target_user=jsmith domain_name=lab.local" --limit mkt-wks01
ansible-playbook -i inventory.ini tests/smoke/50_mail_server.smoke.yml
ansible-playbook -i inventory.ini tests/smoke/60_file_server.smoke.yml
```

**`00_template_prep.smoke.yml` checks an important invariant before the
first DC build:** `roles/dc_template_prep` marks `source_vm_name` itself
as a template in place; it does not rename it. Therefore
`dc_template_name` must match `source_vm_name`. The example configuration
does so, and the smoke test fails fast if a local configuration drifts.

Later stages (`20_forest_and_dns.smoke.yml` in particular) need
`domain_name`/`dns_forwarder_ip`/`dc_reverse_zone_name` re-supplied via
`-e` because `build_domain_controller.yml` only takes them as
`vars_prompt` answers for that one run and never persists them anywhere
(not to inventory, not to a fact file). Worth fixing upstream at some
point -- e.g. stamping them onto the DC's inventory entry the first time
`dc_provision` registers it -- so smoke tests (and future re-runs) stop
needing them retyped by hand.

## Idempotency check (needs live infra)

```powershell
./tests/run_idempotency_check.ps1 -Playbook build_enterprise_structure.yml -ExtraArgs '-e domain_name=lab.local --ask-vault-pass'
```

Runs the playbook twice and fails if the second run's `PLAY RECAP` shows
any `changed` count above zero. Validates the "safe to re-run" claims in
`roles/dc_enterprise_structure`'s and `roles/dc_dns_config`'s header
comments instead of just trusting the comment. Works for any playbook,
not just those two -- point it at whichever one you want to check.

## What's still not covered here

- `add_linux_user.yml` has no smoke test yet -- it's the one playbook
  with no ESXi/AD dependency, so it's also the cheapest candidate for a
  containerized Molecule scenario instead of a live-infra smoke test.
  Not built yet.
- The Kerberoasting validation loop `DEVELOPER_NOTES.md` describes
  (red-team tool requests a TGS for `svc_sql`/`svc_web`, DC logs a 4769
  with RC4 ticket encryption) is inherently a manual/red-team exercise,
  not something to automate here.
