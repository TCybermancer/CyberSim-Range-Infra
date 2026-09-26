# PAO OT/ICS plant (GRFICSv3 on VLAN 23)

A small, monitored Operational Technology (OT) cell added to the PAO range: a
simulated chemical plant (Fortiphyd GRFICSv3) with a real software PLC, running
on PAO's empty, already-sensed VLAN 23, with ICS-aware Snort detection.

Deployed by `deploy_ot_range.yml` (roles `ot_grfics` + `ot_sensor_feed`).

---

## 1. What the machines are

The plant is deliberately split across three small VMs so that the traffic
between its parts crosses the virtual switch, where the range sensor can see it.
Everything runs as Docker containers attached to VLAN 23 via **macvlan** (each
container gets its own MAC and IP directly on the VLAN, as if it were a physical
device on that wire).

| VM | Zone | Containers | Purpose |
|----|------|-----------|---------|
| `PAO-OT-SIM-01` | process | **simulation**, **EWS**, **HMI** | the plant itself |
| `PAO-OT-PLC-01` | process | **plc** (OpenPLC) | the controller |
| `PAO-OT-DMZ-01` | IT/DMZ | **router**, **kali**, **caldera** | attacker + zone boundary |

### The containers, one by one

- **simulation** — the physics. A program models a chemical process (feeds,
  a reactor, a separator, a purge, a product stream, an analyzer). It exposes
  six **field devices** as Modbus servers (`.10`–`.15`), each standing in for a
  sensor/actuator: tank levels, valve positions, flow, etc. The 3D web view on
  port 80 is a picture of this model.
- **plc** (OpenPLC) — the brain. Every scan cycle it **reads** the field-device
  sensor values over Modbus, runs its control logic (ladder/structured-text),
  and **writes** back actuator commands (open a valve, run a pump). This is the
  loop that keeps the process stable. It listens on `.2:502` and also serves a
  web programming interface on `:8080`.
- **EWS** (engineering workstation) — where an engineer sits to write and upload
  PLC programs. In the real world this box is the classic route an attacker uses
  to reach the PLC.
- **HMI** (ScadaLTS) — the operator screens. It reads the PLC's values and shows
  gauges/trends; an operator can also issue commands from it. Idle until you
  import a project into it.
- **router** — a small firewall/router that connects the two zones (see below)
  and runs DNS for the plant.
- **kali / caldera** — the offensive side. Kali is a hands-on attacker box;
  Caldera is MITRE's automated adversary-emulation server. Both live in the DMZ
  and are your launch point for exercises (as is your own C2).

### How the control loop actually works (the important bit)

```
   simulation (physics)              plc (OpenPLC)                 HMI / EWS
   field I/O .10-.15  <--- Modbus read sensors ---  .2   <-- read values -- .140/.5
        ^                                            |
        |------------- Modbus write actuators -------|
```

The PLC continuously polls the six field devices (`read holding registers`),
decides what to do, and writes actuator commands back. That read/write chatter
on TCP **port 502 (Modbus)** is the heartbeat of the plant. Tamper with those
values — or write your own — and you can drive the simulated process to an
unsafe state. That is exactly what the detection below is built to catch.

---

## 2. The network (why two subnets on one VLAN)

VLAN 23 is one `/24`, split into two halves so the process zone and the IT/DMZ
zone stay separated by a **router** — a real Purdue-model boundary and a
monitored pivot point.

| Zone | Subnet | Gateway | Who lives there |
|------|--------|---------|-----------------|
| ICS / process | `10.20.23.0/25` | `.1` | PLC `.2`, EWS `.5`, sim `.45`, field I/O `.10`–`.15` |
| IT / DMZ | `10.20.23.128/25` | `.129` | router `.126/.254`, kali `.130`, caldera `.131`, HMI `.140` |

The router holds both gateway addresses (`.1` and `.129`) and forwards between
the halves. An attacker in the DMZ (`.130`) must go **through** the router to
reach the PLC or field devices — and that crossing is on VLAN 23, in full view
of the sensor.

**macvlan note:** Docker reserves each network's gateway IP, so the router can't
be *assigned* `.1`/`.129` directly. It takes ordinary addresses (`.126`/`.254`)
and adds the gateways as secondary aliases at start-up (`gwalias.sh`). The port
group on ESXi must allow **promiscuous mode, forged transmits, and MAC changes**
or macvlan traffic is dropped.

---

## 3. Detection

`PAO-MON-01` already mirrors VLAN 23 into a passive Snort feed
(`snort-vlan23`). The `ot_sensor_feed` role adds, via a reversible systemd
drop-in:

- **ICS protocol inspectors** — Snort's Modbus/DNP3/S7comm parsers, so OT
  traffic is decoded instead of treated as generic TCP.
- **Role-scoped rules** (`sid 1002301`–`1002320`) built from an allow-list:
  only the PLC may write to field devices; only HMI/EWS may write to the PLC;
  any Modbus from an unexpected host, and recon functions (report-slave-ID,
  read-device-ID, diagnostics), raise alerts. Alerts flow to Wazuh.

Normal plant chatter produces **zero** alerts; an attacker touching the plant
lights up immediately.

### Try it

From the Kali box, a read-only Modbus scan of the PLC and a field device:

```bash
docker exec kali nmap -Pn -n -p502 --script modbus-discover 10.20.23.2 10.20.23.10
```

Then watch `snort-vlan23` alerts reach Wazuh — you'll see
`CYBERSIM-OT Modbus report slave ID (recon)` and the allow-list rule fire.

---

## 4. How the deployment stays faithful without vendoring GRFICS

GRFICS bakes `192.168.95.x` / `192.168.90.x` into several image files (the
simulation's field-device bindings, the PLC's slave list, the Kali/EWS static
routes). Rather than copy that upstream code into this repo, `ot_grfics`
**extracts those files at deploy time and rewrites the addresses** onto the
range subnet (`grfics_addr_map` in `roles/ot_grfics/defaults/main.yml`), then
bind-mounts them so they survive container recreation. Re-point the whole plant
at a different VLAN by overriding the `ot_*` subnet/address variables.

---

## 5. Operating notes

- **Web UIs** (from a host that can route to the mgmt NIC): simulation `:80`,
  OpenPLC `:8080` (openplc/openplc), EWS `:6080`, HMI `:6081` (admin/admin),
  Kali `:6088` (kali/kali), Caldera `:8888` (red/fortiphyd-red).
- **Storage:** Docker 29 keeps images under containerd; the role relocates
  `/var/lib/containerd` onto the dedicated Docker disk or the small root fills.
- **Power-on:** these VMs use a full memory reservation (ESXi swap constraint);
  memory-included snapshots fail — use disk-only (`-m=false`).
- **Reset:** `docker compose down && docker compose up -d` in `/opt/grfics` on
  each host rebuilds the stack from the rendered templates.
