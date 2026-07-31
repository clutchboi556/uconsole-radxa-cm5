#!/bin/sh
# CPU efficiency extras (2026-07-21): teo idle governor + a uclamp-capped
# 'background' cgroup for bulk work (via `runbg`). Idempotent; boot + re-run safe.
echo teo > /sys/devices/system/cpu/cpuidle/current_governor 2>/dev/null || true
if [ -f /sys/fs/cgroup/cgroup.subtree_control ]; then
  grep -qw cpu /sys/fs/cgroup/cgroup.subtree_control 2>/dev/null || \
      echo +cpu > /sys/fs/cgroup/cgroup.subtree_control 2>/dev/null || true
  mkdir -p /sys/fs/cgroup/background 2>/dev/null
  # 40% util ceiling ~= the A55 cluster's full capacity -> bg tasks use the
  # efficient little cores fully but never spin up the A76 big cores.
  echo 40 > /sys/fs/cgroup/background/cpu.uclamp.max 2>/dev/null || true
fi
