#!/usr/bin/env bash
#
# Grants a keeper the right to call SystemConfig.setMinBaseFee(uint64), bounded to
# [MIN_BASE_FEE_WEI, MAX_BASE_FEE_WEI], through the Safe's Zodiac Roles v2 module.
# Sends 3 Safe txs signed by one Safe owner (threshold 1), then checks the bounds
# with eth_call as the keeper.
#
# Prerequisites:
#   - Roles proxy deployed and enabled as a Safe module (owner = avatar = target = Safe)
#   - SystemConfig owned by the Safe
#
# Required env vars (set externally):
#   L1_RPC_URL  - L1 (Sepolia) RPC endpoint
#   PK          - Private key of a Safe owner (threshold 1)
#   NETWORK     - Network identifier (havoc, chaos or sepolia)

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
SET_MIN_BASE_FEE_SELECTOR=0x7616f0e8 # setMinBaseFee(uint64)
MIN_BASE_FEE_WEI=20000000000         # 20 gwei, inclusive
MAX_BASE_FEE_WEI=2000000000000        # 2000 gwei, inclusive
ZERO=0x0000000000000000000000000000000000000000

echo "=== Setup Zodiac Roles ==="
echo ""
echo "Checking environment variables..."
check_env_var "L1_RPC_URL"
check_env_var "PK"
check_env_var "NETWORK"

# Addresses must be checksummed: pre-flight compares them to cast output as strings.
case "$NETWORK" in
  havoc)
    SAFE=0x3Da8387E062A4B93EF08E84812b4bcbbBa7a0c3d
    ROLES=0xD33a8755B4E57fb67da6c30A5f9034146E2cbEDD
    SYSTEM_CONFIG=0xaFc6Fa968aEBf7B4030F4AcAE02DA34C3287BC78
    KEEPER=0x899a864C6bE2c573a98d8493961F4D4c0F7Dd0CC
    ;;
  chaos)
    SAFE=0x6F8DB5374003c9ffa7084d8b65c57655963766a9
    ROLES=0x9A25668C97B68cD19541F7fA7073B56f834dC8fF
    SYSTEM_CONFIG=0x6bAf5959Cc06a39793c338E6586f49473C731b4c
    KEEPER=0x865d05C8bB46E7AF16D6Dc99ddfb2e64BBec1345
    ;;
  sepolia)
    SAFE=0x769b480A8036873a2a5EB01FE39278e5Ab78Bb27
    ROLES=0xad1058cafa8FEE9E21558f9728fBF8F5da4Ed334
    SYSTEM_CONFIG=0x760a5F022C9940f4A074e0030be682F560d29818
    KEEPER=0x8Af6f11c501c082bD880B3ceC83e6bB249Fa32c9
    ;;
  *)
    echo "Usage: NETWORK=[havoc|chaos|sepolia] $0"
    exit 1
    ;;
esac

OWNER=$(cast wallet address --private-key "$PK")

echo "  Network:      $NETWORK"
echo "  Safe:         $SAFE"
echo "  Roles:        $ROLES"
echo "  SystemConfig: $SYSTEM_CONFIG"
echo "  Keeper:       $KEEPER"
echo "  Range:        $MIN_BASE_FEE_WEI..$MAX_BASE_FEE_WEI wei"
echo "  Sender:       $OWNER"
echo ""

echo "--- Pre-flight checks"
[ "$(cast call "$SAFE" "getThreshold()(uint256)" -r "$L1_RPC_URL")" = "1" ] || fail "Safe threshold is not 1"
[ "$(cast call "$SAFE" "isOwner(address)(bool)" "$OWNER" -r "$L1_RPC_URL")" = "true" ] || fail "$OWNER is not a Safe owner"
[ "$(cast call "$SAFE" "isModuleEnabled(address)(bool)" "$ROLES" -r "$L1_RPC_URL")" = "true" ] || fail "Roles is not a Safe module"
[ "$(cast call "$ROLES" "owner()(address)" -r "$L1_RPC_URL")" = "$SAFE" ] || fail "Roles owner is not the Safe"
[ "$(cast call "$ROLES" "avatar()(address)" -r "$L1_RPC_URL")" = "$SAFE" ] || fail "Roles avatar is not the Safe"
[ "$(cast call "$SYSTEM_CONFIG" "owner()(address)" -r "$L1_RPC_URL")" = "$SAFE" ] || fail "SystemConfig owner is not the Safe"
echo "  OK"

# Pre-validated signature (r = owner, s = 0, v = 1): accepted because msg.sender is the owner.
SIG="0x000000000000000000000000${OWNER#0x}000000000000000000000000000000000000000000000000000000000000000001"

safe_exec() {
    local label=$1 calldata=$2 result
    echo "--- $label"
    result=$(cast send "$SAFE" \
        "execTransaction(address,uint256,bytes,uint8,uint256,uint256,uint256,address,address,bytes)" \
        "$ROLES" 0 "$calldata" 0 0 0 0 "$ZERO" "$ZERO" "$SIG" \
        --private-key "$PK" -r "$L1_RPC_URL" --json | jq -r '"\(.status) \(.transactionHash)"')
    echo "  status=${result% *} tx=${result#* }"
    [ "${result% *}" = "0x1" ] || fail "$label reverted"
}

# Calldata.Matches -> None.And -> [Static.GreaterThan(min - 1), Static.LessThan(max + 1)]
# ParameterType: None 0, Static 1, Calldata 5. Operator: And 1, Matches 5, GreaterThan 17, LessThan 18.
LOWER=$(cast abi-encode "f(uint256)" $((MIN_BASE_FEE_WEI - 1)))
UPPER=$(cast abi-encode "f(uint256)" $((MAX_BASE_FEE_WEI + 1)))
CONDITIONS="[(0,5,5,0x),(0,0,1,0x),(1,1,17,$LOWER),(1,1,18,$UPPER)]"

safe_exec "assignRoles" "$(cast calldata "assignRoles(address,bytes32[],bool[])" "$KEEPER" "[$ROLE_KEY]" "[true]")"
safe_exec "scopeTarget" "$(cast calldata "scopeTarget(bytes32,address)" "$ROLE_KEY" "$SYSTEM_CONFIG")"
# ExecutionOptions 0: no value, no delegatecall.
safe_exec "scopeFunction" "$(cast calldata "scopeFunction(bytes32,address,bytes4,(uint8,uint8,uint8,bytes)[],uint8)" \
    "$ROLE_KEY" "$SYSTEM_CONFIG" "$SET_MIN_BASE_FEE_SELECTOR" "$CONDITIONS" 0)"

echo "--- Post-checks (eth_call as keeper)"
keeper_can_set() {
    cast call "$ROLES" "execTransactionWithRole(address,uint256,bytes,uint8,bytes32,bool)(bool)" \
        "$SYSTEM_CONFIG" 0 "$(cast calldata "setMinBaseFee(uint64)" "$1")" 0 "$ROLE_KEY" true \
        --from "$KEEPER" -r "$L1_RPC_URL" >/dev/null 2>&1
}
for fee in "$MIN_BASE_FEE_WEI" "$MAX_BASE_FEE_WEI"; do
    keeper_can_set "$fee" || fail "keeper cannot set $fee wei"
    echo "  $fee wei: allowed"
done
for fee in $((MIN_BASE_FEE_WEI - 1)) $((MAX_BASE_FEE_WEI + 1)); do
    ! keeper_can_set "$fee" || fail "keeper can set out-of-range $fee wei"
    echo "  $fee wei: rejected"
done
echo ""
echo "Keeper $KEEPER can set minBaseFee in [$MIN_BASE_FEE_WEI, $MAX_BASE_FEE_WEI] wei"
