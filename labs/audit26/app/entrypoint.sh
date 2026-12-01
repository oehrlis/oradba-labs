#!/bin/sh
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: entrypoint.sh
# Author.....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
# Date.......: 2026.07.04
# Purpose....: Container entrypoint - drops privileges to appuser and runs
#              the simulation script.
#
#              Hostname is set statically in docker-compose.yml per service
#              (hostname: field). Dynamic hostname changes via hostname(1)
#              require CAP_SYS_ADMIN (sethostname syscall) which is not in
#              Docker's default capability set.
#
#              K8s hostname simulation: three separate services (app-k8s-1/2/3)
#              with fixed K8s-style hostnames matching the trigger pattern
#              (-[a-z0-9]{8,10}-[a-z0-9]{5}$):
#                app-k8s-1: odb-svc-a1b2c3d4e5-f6g7h
#                app-k8s-2: odb-svc-b2c3d4e5f6-g7h8i
#                app-k8s-3: odb-svc-c3d4e5f6g7-h8i9j
#
# License...: Apache License Version 2.0, January 2004 as shown
#             at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------

exec su-exec appuser "$@"
# EOF -------------------------------------------------------------------------
