#!/usr/bin/env bash
set -euo pipefail

dnf -y update
dnf -y install \
  bash-completion \
  bind-utils \
  ca-certificates \
  chrony \
  curl \
  firewalld \
  jq \
  lsof \
  open-vm-tools \
  policycoreutils-python-utils \
  python3 \
  rsync \
  tar \
  unzip \
  vim-minimal \
  wget

systemctl enable chronyd firewalld sshd vmtoolsd

# Prevent the temporary installer media from remaining attached/mounted in
# clones. Packer removes the virtual CD device after the build.
sed -i '\|/dev/cdrom|d; \|/dev/sr0|d' /etc/fstab

dnf clean all
