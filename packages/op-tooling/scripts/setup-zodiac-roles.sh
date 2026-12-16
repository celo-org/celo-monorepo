#!/usr/bin/env bash
#
# Configures the Safe's Zodiac Roles v2 module so a keeper EOA can update SystemConfig.minBaseFee
# within a fixed range, and revoke its own access. The enabled steps go into one Safe tx
# (delegatecall to MultiSendCallOnly). After execution, the result is checked with eth_call.
#
# Steps (set to true; at least one):
#   INIT_ZODIAC       deploy the Roles proxy (owner = avatar = target = Safe), enable it as a
#                     Safe module, register MultiSend unwrappers on it
#   SET_FEE_ROLE      assign the role to the keeper, scope SystemConfig.setMinBaseFee
#   SELF_REVOKE_ROLE  scope Roles.assignRoles so the keeper can only remove itself
#                     (expects the keeper to hold the role)
#
# Keeper permissions after SET_FEE_ROLE + SELF_REVOKE_ROLE (role MIN_BASE_FEE_KEEPER):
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
# Signing:
#   - SIG unset, Safe threshold 1: executes with PK's pre-validated owner signature.
#   - SIG unset, threshold > 1: prints the Safe tx and safeTxHash, then exits. Owners sign the
#     hash; re-run with SIG = signatures concatenated in ascending signer address order, and the
#     same SALT_NONCE.
#
# Env vars:
#   L1_RPC_URL  (required) Ethereum Sepolia or Mainnet RPC endpoint
#   NETWORK     (required) havoc, chaos, sepolia (Celo Sepolia) or mainnet (Celo Mainnet)
#   PK          (to execute) private key that sends the Safe tx
#   SIG         (optional) Safe owner signatures
#   KEEPER      (mainnet only, required) keeper EOA
#   SALT_NONCE  Roles deployment salt nonce. With INIT_ZODIAC it defaults to the current time in
#               ms, like the Zodiac app; required when re-running with SIG. Without INIT_ZODIAC it
#               defaults to the network's existing deployment; required on mainnet.

set -euo pipefail

: "${L1_RPC_URL:?}" "${NETWORK:?}"

fail() { echo "ERROR: $1"; exit 1; }
enabled() { [ "${!1:-false}" = true ]; }
enabled INIT_ZODIAC || enabled SET_FEE_ROLE || enabled SELF_REVOKE_ROLE || {
    echo "Set at least one of INIT_ZODIAC, SET_FEE_ROLE, SELF_REVOKE_ROLE to true"
    exit 1
}

# Checksummed: pre-flight compares them to cast output as strings.
# DEPLOYED_SALT_NONCE: saltNonce of the network's existing Roles deployment.
case "$NETWORK" in
    havoc)
        SAFE=0x3Da8387E062A4B93EF08E84812b4bcbbBa7a0c3d
        SYSTEM_CONFIG=0xaFc6Fa968aEBf7B4030F4AcAE02DA34C3287BC78
        KEEPER=0x899a864C6bE2c573a98d8493961F4D4c0F7Dd0CC
        DEPLOYED_SALT_NONCE=1795431469695
        ;;
    chaos)
        SAFE=0x6F8DB5374003c9ffa7084d8b65c57655963766a9
        SYSTEM_CONFIG=0x6bAf5959Cc06a39793c338E6586f49473C731b4c
        KEEPER=0x865d05C8bB46E7AF16D6Dc99ddfb2e64BBec1345
        DEPLOYED_SALT_NONCE=1795518920698
        ;;
    sepolia)
        SAFE=0x769b480A8036873a2a5EB01FE39278e5Ab78Bb27
        SYSTEM_CONFIG=0x760a5F022C9940f4A074e0030be682F560d29818
        KEEPER=0x8Af6f11c501c082bD880B3ceC83e6bB249Fa32c9
        DEPLOYED_SALT_NONCE=1795524226038
        ;;
    mainnet)
        SAFE=0x9Eb44Da23433b5cAA1c87e35594D15FcEb08D34d # cLabs Safe, owner of SystemConfig
        SYSTEM_CONFIG=0x89E31965D844a309231B1f17759Ccaf1b7c09861
        KEEPER=${KEEPER:?KEEPER is required on mainnet}
        DEPLOYED_SALT_NONCE= # not deployed yet
        ;;
    *)
        echo "Usage: NETWORK=[havoc|chaos|sepolia|mainnet] $0"
        exit 1
        ;;
esac

# The salt nonce is part of the batch: signatures are only valid for the value that was signed.
if enabled INIT_ZODIAC; then
    [ -z "${SIG:-}" ] || [ -n "${SALT_NONCE:-}" ] ||
        fail "With SIG, set SALT_NONCE to the value that was signed"
    SALT_NONCE=${SALT_NONCE:-$(date +%s)000}
else
    SALT_NONCE=${SALT_NONCE:-$DEPLOYED_SALT_NONCE}
    [ -n "$SALT_NONCE" ] || fail "Set SALT_NONCE to the salt nonce of the existing Roles deployment"
fi

# Same addresses on Ethereum Sepolia and Mainnet.
MODULE_FACTORY=0x000000000000aDdB49795b0f9bA5BC298cDda236
ROLES_MASTERCOPY=0xF2964CE6161ce0e75964Fe7927cE114cb0B283D5
MULTISEND=0x38869bf66a61cF6bDB996A6aE40D5853Fd43B526
MULTISEND_CALL_ONLY=0x9641d764fc13c8B624c04430C7356C1C7C8102e2
MULTISEND_UNWRAPPER=0xB4Cd4bb764C089f20DA18700CE8bc5e49F369efD

ROLE_KEY=$(cast format-bytes32-string MIN_BASE_FEE_KEEPER)
MIN_FEE=20000000000   # 20 gwei
MAX_FEE=2000000000000 # 2000 gwei
ZERO=0x0000000000000000000000000000000000000000

# Roles proxy address: ModuleProxyFactory.deployModule uses CREATE2 with
# salt = keccak256(keccak256(initializer), saltNonce) and a minimal proxy to the mastercopy.
ROLES_SETUP=$(cast calldata "setUp(bytes)" \
    "$(cast abi-encode "f(address,address,address)" "$SAFE" "$SAFE" "$SAFE")")
ROLES_SALT=$(cast keccak \
    "$(cast concat-hex "$(cast keccak "$ROLES_SETUP")" "$(cast to-uint256 "$SALT_NONCE")")")
PROXY_CODE=0x602d8060093d393df3363d3d373d3d3d363d73${ROLES_MASTERCOPY#0x}5af43d82803e903d91602b57fd5bf3
CREATE2_HASH=$(cast keccak \
    "$(cast concat-hex 0xff "$MODULE_FACTORY" "$ROLES_SALT" "$(cast keccak "$PROXY_CODE")")")
ROLES=$(cast to-check-sum-address "0x${CREATE2_HASH:26}")

call() { cast call "$@" -r "$L1_RPC_URL"; }
expect() { [ "$1" = "$2" ] || fail "$3"; }
word() { cast abi-encode "f($1)" "$2"; }
set_fee() { cast calldata "setMinBaseFee(uint64)" "$1"; }
assign_roles() { cast calldata "assignRoles(address,bytes32[],bool[])" "$1" "[$ROLE_KEY]" "[$2]"; }

check_roles_module() {
    expect "$(call "$SAFE" "isModuleEnabled(address)(bool)" "$ROLES")" true "Roles is not a Safe module"
    expect "$(call "$ROLES" "owner()(address)")" "$SAFE" "Roles owner is not the Safe"
    expect "$(call "$ROLES" "avatar()(address)")" "$SAFE" "Roles avatar is not the Safe"
    expect "$(call "$ROLES" "target()(address)")" "$SAFE" "Roles target is not the Safe"
}

echo "Network:      $NETWORK"
echo "Safe:         $SAFE"
echo "Roles:        $ROLES (salt nonce $SALT_NONCE)"
echo "SystemConfig: $SYSTEM_CONFIG"
echo "Keeper:       $KEEPER"
echo "Steps:        INIT_ZODIAC=${INIT_ZODIAC:-false} SET_FEE_ROLE=${SET_FEE_ROLE:-false}" \
    "SELF_REVOKE_ROLE=${SELF_REVOKE_ROLE:-false}"

echo "--- Pre-flight"
EXPECTED_CHAIN_ID=$([ "$NETWORK" = mainnet ] && echo 1 || echo 11155111)
CHAIN_ID=$(cast chain-id -r "$L1_RPC_URL" 2>/dev/null) || fail "Cannot reach L1_RPC_URL"
expect "$CHAIN_ID" "$EXPECTED_CHAIN_ID" "L1_RPC_URL is chain $CHAIN_ID, expected $EXPECTED_CHAIN_ID"
expect "$(call "$SYSTEM_CONFIG" "owner()(address)")" "$SAFE" "SystemConfig owner is not the Safe"
if enabled INIT_ZODIAC; then
    expect "$(cast code "$ROLES" -r "$L1_RPC_URL")" 0x \
        "Roles already deployed at $ROLES, set another SALT_NONCE"
else
    check_roles_module
fi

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

CALLS=() # "<to> <calldata>"
add_call() {
    CALLS+=("$2 $3")
    echo "  $1"
}

echo "--- Batch"
if enabled INIT_ZODIAC; then
    add_call "deployModule Roles" "$MODULE_FACTORY" "$(cast calldata "deployModule(address,bytes,uint256)" \
        "$ROLES_MASTERCOPY" "$ROLES_SETUP" "$SALT_NONCE")"
    add_call "enableModule Roles" "$SAFE" "$(cast calldata "enableModule(address)" "$ROLES")"
    for multisend in "$MULTISEND" "$MULTISEND_CALL_ONLY"; do
        add_call "setTransactionUnwrapper $multisend" "$ROLES" \
            "$(cast calldata "setTransactionUnwrapper(address,bytes4,address)" \
            "$multisend" "$(cast sig "multiSend(bytes)")" "$MULTISEND_UNWRAPPER")"
    done
fi
if enabled SET_FEE_ROLE; then
    add_call "assignRoles keeper" "$ROLES" "$(assign_roles "$KEEPER" true)"
    add_call "scopeTarget SystemConfig" "$ROLES" \
        "$(cast calldata "$SCOPE_TARGET" "$ROLE_KEY" "$SYSTEM_CONFIG")"
    add_call "scopeFunction setMinBaseFee" "$ROLES" "$(cast calldata "$SCOPE_FUNCTION" "$ROLE_KEY" \
        "$SYSTEM_CONFIG" "$(cast sig "setMinBaseFee(uint64)")" "$FEE_CONDITIONS" "$NO_VALUE_NO_DELEGATECALL")"
fi
if enabled SELF_REVOKE_ROLE; then
    add_call "scopeTarget Roles" "$ROLES" "$(cast calldata "$SCOPE_TARGET" "$ROLE_KEY" "$ROLES")"
    add_call "scopeFunction assignRoles" "$ROLES" "$(cast calldata "$SCOPE_FUNCTION" "$ROLE_KEY" \
        "$ROLES" "$(cast sig "assignRoles(address,bytes32[],bool[])")" "$REVOKE_CONDITIONS" \
        "$NO_VALUE_NO_DELEGATECALL")"
fi

# multiSend packs each call as: operation (uint8, 0 = call), to (20 bytes), value (uint256),
# data length (uint256), data.
PACKED=0x
for entry in "${CALLS[@]}"; do
    to=${entry%% *}
    data=${entry#* 0x}
    PACKED+=$(printf '00%s%064x%064x%s' "${to#0x}" 0 $((${#data} / 2)) "$data")
done
TX_DATA=$(cast calldata "multiSend(bytes)" "$PACKED")
DELEGATECALL=1

NONCE=$(call "$SAFE" "nonce()(uint256)")
SAFE_TX_HASH_SIG="getTransactionHash(address,uint256,bytes,uint8,uint256,uint256,uint256,address,address,uint256)"
SAFE_TX_HASH=$(call "$SAFE" "$SAFE_TX_HASH_SIG(bytes32)" \
    "$MULTISEND_CALL_ONLY" 0 "$TX_DATA" "$DELEGATECALL" 0 0 0 "$ZERO" "$ZERO" "$NONCE")

echo "--- Safe tx (all other fields 0)"
echo "  to:         $MULTISEND_CALL_ONLY (MultiSendCallOnly)"
echo "  operation:  $DELEGATECALL (delegatecall)"
echo "  nonce:      $NONCE"
echo "  data:       $TX_DATA"
echo "  safeTxHash: $SAFE_TX_HASH"

THRESHOLD=$(call "$SAFE" "getThreshold()(uint256)")
if [ -z "${SIG:-}" ] && [ "$THRESHOLD" != 1 ]; then
    echo "Safe threshold is $THRESHOLD: collect signatures on safeTxHash, then re-run with SIG" \
        "and SALT_NONCE=$SALT_NONCE"
    exit 0
fi

: "${PK:?PK is required to send the Safe tx}"
if [ -z "${SIG:-}" ]; then
    OWNER=$(cast wallet address --private-key "$PK")
    expect "$(call "$SAFE" "isOwner(address)(bool)" "$OWNER")" true "$OWNER is not a Safe owner"
    # Pre-validated signature (r = owner, s = 0, v = 1): valid because msg.sender is the owner.
    SIG=0x000000000000000000000000${OWNER#0x}$(printf '%064d' 0)01
fi

echo "--- Execute"
STATUS=$(cast send "$SAFE" \
    "execTransaction(address,uint256,bytes,uint8,uint256,uint256,uint256,address,address,bytes)" \
    "$MULTISEND_CALL_ONLY" 0 "$TX_DATA" "$DELEGATECALL" 0 0 0 "$ZERO" "$ZERO" "$SIG" \
    --private-key "$PK" -r "$L1_RPC_URL" --json | jq -r '.status + " " + .transactionHash')
echo "  $STATUS"
expect "${STATUS% *}" 0x1 "Safe tx reverted"

# check <allowed|rejected> <target> <calldata> <label>: eth_call as the keeper.
check() {
    local result=rejected
    call "$ROLES" "execTransactionWithRole(address,uint256,bytes,uint8,bytes32,bool)(bool)" \
        "$2" 0 "$3" 0 "$ROLE_KEY" true --from "$KEEPER" >/dev/null 2>&1 && result=allowed
    echo "  $4: $result"
    expect "$result" "$1" "$4 should be $1"
}

echo "--- Post-checks"
if enabled INIT_ZODIAC; then
    check_roles_module
    echo "  Roles enabled, owner = avatar = target = Safe"
fi
if enabled SET_FEE_ROLE; then
    check allowed  "$SYSTEM_CONFIG" "$(set_fee $MIN_FEE)"         "setMinBaseFee(min)"
    check allowed  "$SYSTEM_CONFIG" "$(set_fee $MAX_FEE)"         "setMinBaseFee(max)"
    check rejected "$SYSTEM_CONFIG" "$(set_fee $((MIN_FEE - 1)))" "setMinBaseFee(min - 1)"
    check rejected "$SYSTEM_CONFIG" "$(set_fee $((MAX_FEE + 1)))" "setMinBaseFee(max + 1)"
fi
if enabled SELF_REVOKE_ROLE; then
    check allowed  "$ROLES" "$(assign_roles "$KEEPER" false)" "revoke own role"
    check rejected "$ROLES" "$(assign_roles "$KEEPER" true)"  "grant own role"
    check rejected "$ROLES" "$(assign_roles "$SAFE" false)"   "revoke other member"
fi
echo "Done"
