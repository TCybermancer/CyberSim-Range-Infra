# Image manifests

One JSON manifest and one SHA-256 file are committed for every published OVA.
Do not put OVA binaries in Git.

Required manifest fields:

- artifact filename and SHA-256
- operating-system name/version
- VM hardware version, CPU, RAM, and disk defaults
- source ISO path and checksum
- image-builder tooling and versions
- build timestamp and Git commit
- validation results
- intended deployment role(s)
