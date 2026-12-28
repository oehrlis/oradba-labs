#!/usr/bin/env bash
# oradba-labs - verify lab tde26: health, connections, connect strings.
# Generic checks: common/scripts/lab_verify.sh (profile copy: no restore point); expected accounts as PDB:ACCOUNT,...
set -euo pipefail
export VERIFY_PROFILE=copy
exec "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../common/scripts/lab_verify.sh" tde26 TDEPDB1:LAB_ADMIN,LAB_USER,TDE_DEMO
