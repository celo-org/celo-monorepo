#!/usr/bin/env bash
#
# Sets SystemConfig.minBaseFee as the keeper, through the Safe's Zodiac Roles
# module (role MIN_BASE_FEE_KEEPER, see setup-zodiac-roles.sh). The role only
# allows setMinBaseFee within 20..2000 gwei; anything else reverts.
#
# Required env vars (set externally):
#   L1_RPC_URL        - L1 (Sepolia) RPC endpoint
#   PK                - Private key of the keeper
#   NETWORK           - Network identifier (havoc, chaos or sepolia)
#   MIN_BASE_FEE_WEI  - New minimum base fee in wei (e.g. 25000000000 for 25 gwei)
#
# Optional env vars:
#   DRY_RUN=1         - Simulate only, send nothing

set -euo pipefail

check_env_var() {
    local var_name=$1
    local var_value=${!var_name:-}

    if [ -z "$var_value" ]; then
        echo "ERROR: $var_name is not set"
        echo "Please export $var_name before running this script"
        exit 1
    fi
}

fail() {
    echo "ERROR: $1"
    exit 1
}

ROLE_KEY=$(cast format-bytes32-string MIN_BASE_FEE_KEEPER)

echo "=== Set Min Base Fee via Zodiac Roles ==="
echo ""
echo "Checking environment variables..."
check_env_var "L1_RPC_URL"
check_env_var "PK"
check_env_var "NETWORK"
check_env_var "MIN_BASE_FEE_WEI"

case "$NETWORK" in
  havoc)
    ROLES=0xD33a8755B4E57fb67da6c30A5f9034146E2cbEDD
    SYSTEM_CONFIG=0xaFc6Fa968aEBf7B4030F4AcAE02DA34C3287BC78
    ;;
  chaos)
    ROLES=0x9A25668C97B68cD19541F7fA7073B56f834dC8fF
    SYSTEM_CONFIG=0x6bAf5959Cc06a39793c338E6586f49473C731b4c
    ;;
  sepolia)
    ROLES=0xad1058cafa8FEE9E21558f9728fBF8F5da4Ed334
    SYSTEM_CONFIG=0x760a5F022C9940f4A074e0030be682F560d29818
    ;;
  *)
    echo "Usage: NETWORK=[havoc|chaos|sepolia] $0"
    exit 1
    ;;
esac

KEEPER=$(cast wallet address --private-key "$PK")
CURRENT=$(cast call "$SYSTEM_CONFIG" "minBaseFee()(uint64)" -r "$L1_RPC_URL" | cut -d' ' -f1)

echo "  Network:      $NETWORK"
echo "  Roles:        $ROLES"
echo "  SystemConfig: $SYSTEM_CONFIG"
echo "  Keeper:       $KEEPER"
echo "  Current:      $CURRENT wei ($(cast from-wei "$CURRENT" gwei) gwei)"
echo "  New:          $MIN_BASE_FEE_WEI wei ($(cast from-wei "$MIN_BASE_FEE_WEI" gwei) gwei)"
echo ""

[ "$CURRENT" = "$MIN_BASE_FEE_WEI" ] && echo "minBaseFee already set, nothing to do" && exit 0

CALLDATA=$(cast calldata "setMinBaseFee(uint64)" "$MIN_BASE_FEE_WEI")
EXEC_SIG="execTransactionWithRole(address,uint256,bytes,uint8,bytes32,bool)"

echo "--- Simulate"
if ! SIM=$(cast call "$ROLES" "$EXEC_SIG(bool)" "$SYSTEM_CONFIG" 0 "$CALLDATA" 0 "$ROLE_KEY" true \
    --from "$KEEPER" -r "$L1_RPC_URL" 2>&1); then
    echo "$SIM"
    fail "simulation reverted: value outside 20..2000 gwei or $KEEPER is not the keeper"
fi
echo "  OK"

[ "${DRY_RUN:-}" = "1" ] && echo "DRY_RUN=1, not sending" && exit 0

echo "--- Send"
RECEIPT=$(cast send "$ROLES" "$EXEC_SIG" "$SYSTEM_CONFIG" 0 "$CALLDATA" 0 "$ROLE_KEY" true \
    --private-key "$PK" -r "$L1_RPC_URL" --json) || fail "cast send failed: $RECEIPT"
RESULT=$(jq -r '"\(.status) \(.transactionHash)"' <<<"$RECEIPT")
echo "  status=${RESULT% *} tx=${RESULT#* }"
[ "${RESULT% *}" = "0x1" ] || fail "transaction reverted"

UPDATED=$(cast call "$SYSTEM_CONFIG" "minBaseFee()(uint64)" -r "$L1_RPC_URL" | cut -d' ' -f1)
[ "$UPDATED" = "$MIN_BASE_FEE_WEI" ] || fail "minBaseFee is $UPDATED, expected $MIN_BASE_FEE_WEI"
echo ""
echo "minBaseFee set to $UPDATED wei"
