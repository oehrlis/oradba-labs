#!/bin/bash
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: q3_legacy_client.sh
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026.12.09
# Revision...: v0.1.0
# Purpose....: PQC evidence run, host side - a 19.33 client with the LEGACY
#              provider (second throwaway container pqc19cli) against the
#              19.33 server pqc19 with the next-generation provider. The server
#              sqlnet.ora block is set by tls_probe.sh beforehand; this script
#              only captures on the server side and connects from the client.
# Usage......: q3_legacy_client.sh LABEL [--help]
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
set -euo pipefail
[[ "${1:-}" == "" || "${1}" == "-h" || "${1}" == "--help" ]] && { echo "Usage: ${0##*/} LABEL"; exit 0; }
readonly LABEL="$1"
HERE="$(cd "$(dirname "$0")" && pwd)"
readonly HERE
docker exec pqc19cli bash -c 'cd $ORACLE_HOME && python3 bin/crypto_provider.py status'
docker exec -d pqc19 bash -c "tcpdump -i any -s 0 -U -w /tmp/pqc/${LABEL}.pcap 'tcp port 2484' > /dev/null 2>&1"
sleep 2
# shellcheck disable=SC2016  # $ is SQL / evaluated inside the container
docker exec pqc19cli bash -c 'pwd=$(cat /tmp/.pwd); printf "%s\n" "connect system/\"${pwd}\"@PQCPDB1" "set heading off feedback off" "select sys_context(q'"'"'[USERENV]'"'"', q'"'"'[NETWORK_PROTOCOL]'"'"') from dual;" exit | TNS_ADMIN=/tmp/client19 sqlplus -s -L /nolog' || true
sleep 2
docker exec pqc19 pkill -f "tcpdump -i any" || true
sleep 1
docker cp -q "pqc19:/tmp/pqc/${LABEL}.pcap" "${HERE}/pcap/${LABEL}.pcap"
python3 -I "${HERE}/tls_groups.py" "${HERE}/pcap/${LABEL}.pcap"
