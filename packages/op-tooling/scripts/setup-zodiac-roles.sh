#!/usr/bin/env bash
#
# Sets up the Safe's Zodiac Roles v2 module so a keeper EOA can update SystemConfig.minBaseFee
# within a fixed range, and revoke its own access. Sends 5 Safe txs, then checks the result
# with eth_call as the keeper.
#
# Keeper permissions after setup (role MIN_BASE_FEE_KEEPER, keeper is its only member):
#
#   Target        Function                                Conditions
#   ------------  --------------------------------------  ---------------------------------------
#   SystemConfig  setMinBaseFee(uint64)                   20 gwei <= fee <= 2000 gwei
#   Roles         assignRoles(address,bytes32[],bool[])   module == keeper,
#                                                         roleKeys == [MIN_BASE_FEE_KEEPER],
#                                                         memberOf == [false]
#
#   Both: no ETH value, no delegatecall. Calls run as the Safe through the Roles module.
#   Anything else is rejected: other functions or contracts, fees outside the range,
#   granting the role, or changing other members. Only the Safe can re-grant the role.
#   This script only adds scopes; permissions from earlier setups are not removed.
#
# Prerequisites:
#   - Roles proxy enabled as a Safe module, with owner = avatar = target = Safe
#   - SystemConfig owned by the Safe
#
# Required env vars:
#   L1_RPC_URL - L1 (Sepolia) RPC endpoint
#   PK         - Private key of a Safe owner (Safe threshold must be 1)
#   NETWORK    - havoc, chaos or sepolia

set -euo pipefail

: "${L1_RPC_URL:?}" "${PK:?}" "${NETWORK:?}"

# Checksummed: pre-flight compares them to cast output as strings.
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

ROLE_KEY=$(cast format-bytes32-string MIN_BASE_FEE_KEEPER)
MIN_FEE=20000000000   # 20 gwei
MAX_FEE=2000000000000 # 2000 gwei
OWNER=$(cast wallet address --private-key "$PK")
ZERO=0x0000000000000000000000000000000000000000

fail() { echo "ERROR: $1"; exit 1; }
call() { cast call "$@" -r "$L1_RPC_URL"; }
expect() { [ "$1" = "$2" ] || fail "$3"; }
word() { cast abi-encode "f($1)" "$2"; }
set_fee() { cast calldata "setMinBaseFee(uint64)" "$1"; }
assign_roles() { cast calldata "assignRoles(address,bytes32[],bool[])" "$1" "[$ROLE_KEY]" "[$2]"; }

echo "Network:      $NETWORK"
echo "Safe:         $SAFE"
echo "Roles:        $ROLES"
echo "SystemConfig: $SYSTEM_CONFIG"
echo "Keeper:       $KEEPER"
echo "Sender:       $OWNER"

echo "--- Pre-flight"
expect "$(call "$SAFE" "getThreshold()(uint256)")" 1 "Safe threshold is not 1"
expect "$(call "$SAFE" "isOwner(address)(bool)" "$OWNER")" true "$OWNER is not a Safe owner"
expect "$(call "$SAFE" "isModuleEnabled(address)(bool)" "$ROLES")" true "Roles is not a Safe module"
expect "$(call "$ROLES" "owner()(address)")" "$SAFE" "Roles owner is not the Safe"
expect "$(call "$ROLES" "avatar()(address)")" "$SAFE" "Roles avatar is not the Safe"
expect "$(call "$ROLES" "target()(address)")" "$SAFE" "Roles target is not the Safe"
expect "$(call "$SYSTEM_CONFIG" "owner()(address)")" "$SAFE" "SystemConfig owner is not the Safe"

# Pre-validated signature (r = owner, s = 0, v = 1): valid because msg.sender is the owner.
SIG=0x000000000000000000000000${OWNER#0x}$(printf '%064d' 0)01

# safe_exec <label> <calldata>: Safe calls the Roles module.
safe_exec() {
    local status
    status=$(cast send "$SAFE" \
        "execTransaction(address,uint256,bytes,uint8,uint256,uint256,uint256,address,address,bytes)" \
        "$ROLES" 0 "$2" 0 0 0 0 "$ZERO" "$ZERO" "$SIG" \
        --private-key "$PK" -r "$L1_RPC_URL" --json | jq -r '.status + " " + .transactionHash')
    echo "  $1: $status"
    expect "${status% *}" 0x1 "$1 reverted"
}

# Condition tuple: (parent, paramType, operator, compValue).
#   paramType: None 0, Static 1, Array 4, Calldata 5
#   operator:  And 1, Matches 5, EqualTo 16, GreaterThan 17, LessThan 18
# Bounds are exclusive, hence min - 1 and max + 1.
FEE_CONDITIONS="[(0,5,5,0x),(0,0,1,0x),\
(1,1,17,$(word uint256 $((MIN_FEE - 1)))),\
(1,1,18,$(word uint256 $((MAX_FEE + 1))))]"
# Array.Matches with one child requires exactly one element: [ROLE_KEY] and [false].
REVOKE_CONDITIONS="[(0,5,5,0x),(0,1,16,$(word address "$KEEPER")),(0,4,5,0x),(0,4,5,0x),\
(2,1,16,$ROLE_KEY),\
(3,1,16,$(word bool false))]"

SCOPE_TARGET="scopeTarget(bytes32,address)"
SCOPE_FUNCTION="scopeFunction(bytes32,address,bytes4,(uint8,uint8,uint8,bytes)[],uint8)"
NO_VALUE_NO_DELEGATECALL=0

echo "--- Safe txs"
safe_exec "assignRoles" "$(assign_roles "$KEEPER" true)"
safe_exec "scopeTarget SystemConfig" "$(cast calldata "$SCOPE_TARGET" "$ROLE_KEY" "$SYSTEM_CONFIG")"
safe_exec "scopeFunction setMinBaseFee" "$(cast calldata "$SCOPE_FUNCTION" "$ROLE_KEY" "$SYSTEM_CONFIG" \
    "$(cast sig "setMinBaseFee(uint64)")" "$FEE_CONDITIONS" "$NO_VALUE_NO_DELEGATECALL")"
safe_exec "scopeTarget Roles" "$(cast calldata "$SCOPE_TARGET" "$ROLE_KEY" "$ROLES")"
safe_exec "scopeFunction assignRoles" "$(cast calldata "$SCOPE_FUNCTION" "$ROLE_KEY" "$ROLES" \
    "$(cast sig "assignRoles(address,bytes32[],bool[])")" "$REVOKE_CONDITIONS" "$NO_VALUE_NO_DELEGATECALL")"

# check <allowed|rejected> <target> <calldata> <label>: eth_call as the keeper.
check() {
    local result=rejected
    call "$ROLES" "execTransactionWithRole(address,uint256,bytes,uint8,bytes32,bool)(bool)" \
        "$2" 0 "$3" 0 "$ROLE_KEY" true --from "$KEEPER" >/dev/null 2>&1 && result=allowed
    echo "  $4: $result"
    expect "$result" "$1" "$4 should be $1"
}

echo "--- Post-checks"
check allowed  "$SYSTEM_CONFIG" "$(set_fee $MIN_FEE)"             "setMinBaseFee(min)"
check allowed  "$SYSTEM_CONFIG" "$(set_fee $MAX_FEE)"             "setMinBaseFee(max)"
check rejected "$SYSTEM_CONFIG" "$(set_fee $((MIN_FEE - 1)))"     "setMinBaseFee(min - 1)"
check rejected "$SYSTEM_CONFIG" "$(set_fee $((MAX_FEE + 1)))"     "setMinBaseFee(max + 1)"
check allowed  "$ROLES"         "$(assign_roles "$KEEPER" false)" "revoke own role"
check rejected "$ROLES"         "$(assign_roles "$KEEPER" true)"  "grant own role"
check rejected "$ROLES"         "$(assign_roles "$SAFE" false)"   "revoke other member"

echo "Done: keeper $KEEPER can set minBaseFee in [$MIN_FEE, $MAX_FEE] wei and revoke its own role"
