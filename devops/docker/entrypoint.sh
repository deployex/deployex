#!/bin/sh
# Starts DeployEx as the main process of the container, with logrotate run every few
# minutes next to it: a container has no cron to do it.
set -e

# The Erlang VM sizes its table of ports from the limit of open files, unless it is given
# +Q. DeployEx is, and the applications it starts usually are not: where the limit is about
# a billion, as in a Kubernetes pod on containerd, their VM asks for gigabytes when it
# boots and the container is killed for it. A limit that is already lower is kept
if [ "$(ulimit -n)" = "unlimited" ] || [ "$(ulimit -n)" -gt "${DEPLOYEX_MAX_OPEN_FILES:-65536}" ]; then
  ulimit -n "${DEPLOYEX_MAX_OPEN_FILES:-65536}"
fi

(
  while sleep "${LOGROTATE_INTERVAL_SECONDS:-300}"; do
    logrotate -s /var/lib/deployex/logrotate.status /opt/logrotate.conf || true
  done
) &

# Where DeployEx writes its own crash dump, next to the ones of its applications. Without a
# path the dump goes to the working directory, which is / here and not writable, and is
# lost. A value given to the container is kept
if [ -z "${ERL_CRASH_DUMP}" ]; then
  mkdir -p /var/lib/deployex/crash_dumps
  export ERL_CRASH_DUMP=/var/lib/deployex/crash_dumps/deployex.dump
fi

exec /opt/deployex/bin/deployex start
