#!/usr/bin/env bash
#
# Sets up the Safe's Zodiac Roles v2 module so a keeper EOA can set SystemConfig.minBaseFee
# and revoke its own role. Enabled steps go into one Safe tx (delegatecall to MultiSendCallOnly),
# then the result is checked with eth_call as the keeper.
#
# Steps (set to true):
#   INIT_ZODIAC       deploy Roles (owner = avatar = target = Safe), enable it, add MultiSend unwrappers
#   SET_FEE_ROLE      give the keeper role MIN_BASE_FEE_KEEPER, scope setMinBaseFee
#   SELF_REVOKE_ROLE  scope assignRoles so the keeper can only remove itself
#
# Keeper permissions (no ETH value, no delegatecall, anything else rejected):
#   SystemConfig.setMinBaseFee(uint64)            60 gwei <= fee <= 6000 gwei
#   Roles.assignRoles(address,bytes32[],bool[])   only (keeper, [MIN_BASE_FEE_KEEPER], [false])
# Scopes are only added; earlier grants on the role stay.
#
# Signing: with Safe threshold 1, PK executes as owner. Otherwise the script prints safeTxHash
# and exits; owners sign it, then re-run with SIG (signatures in ascending signer order).
#
# Env: L1_RPC_URL, NETWORK (havoc|chaos|sepolia|mainnet), PK (to execute), SIG,
#      SALT_NONCE (default: the network's; testnet INIT_ZODIAC uses the current time in ms)

set -euo pipefail

# --- networks -----------------------------------------------------------------

: "${L1_RPC_URL:?}" "${NETWORK:?}"

# Checksummed: pre-flight compares them to cast output as strings.
case "$NETWORK" in
    havoc)
        L1_CHAIN_ID=11155111
        SAFE=0x3Da8387E062A4B93EF08E84812b4bcbbBa7a0c3d
        SYSTEM_CONFIG=0xaFc6Fa968aEBf7B4030F4AcAE02DA34C3287BC78
        KEEPER=0x899a864C6bE2c573a98d8493961F4D4c0F7Dd0CC
        ROLES_SALT_NONCE=1795431469695
        ;;
    chaos)
        L1_CHAIN_ID=11155111
        SAFE=0x6F8DB5374003c9ffa7084d8b65c57655963766a9
        SYSTEM_CONFIG=0x6bAf5959Cc06a39793c338E6586f49473C731b4c
        KEEPER=0x865d05C8bB46E7AF16D6Dc99ddfb2e64BBec1345
        ROLES_SALT_NONCE=1795518920698
        ;;
    sepolia)
        L1_CHAIN_ID=11155111
        SAFE=0x769b480A8036873a2a5EB01FE39278e5Ab78Bb27
        SYSTEM_CONFIG=0x760a5F022C9940f4A074e0030be682F560d29818
        KEEPER=0x625f0Ad8Aee5D567E34D42787934Da7B8517A6Fc
        ROLES_SALT_NONCE=1795524226038
        ;;
    mainnet)
        L1_CHAIN_ID=1
        SAFE=0x9Eb44Da23433b5cAA1c87e35594D15FcEb08D34d # cLabs Safe
        SYSTEM_CONFIG=0x89E31965D844a309231B1f17759Ccaf1b7c09861
        KEEPER=0xc3f5cDd4E8413b0535b55B8457Ae9A8B7AafA488
        ROLES_SALT_NONCE=1797344279489
        ;;
    *)
        echo "Usage: NETWORK=[havoc|chaos|sepolia|mainnet] $0"
        exit 1
        ;;
esac

# --- constants ----------------------------------------------------------------

# Same on Ethereum Sepolia and Mainnet.
MODULE_FACTORY=0x000000000000aDdB49795b0f9bA5BC298cDda236
ROLES_MASTERCOPY=0xF2964CE6161ce0e75964Fe7927cE114cb0B283D5
MULTISEND=0x38869bf66a61cF6bDB996A6aE40D5853Fd43B526
MULTISEND_CALL_ONLY=0x9641d764fc13c8B624c04430C7356C1C7C8102e2
MULTISEND_UNWRAPPER=0xB4Cd4bb764C089f20DA18700CE8bc5e49F369efD

ROLE_KEY=$(cast format-bytes32-string MIN_BASE_FEE_KEEPER)
MIN_FEE=60000000000   # 60 gwei
MAX_FEE=6000000000000 # 6000 gwei

ZERO=0x0000000000000000000000000000000000000000
DELEGATECALL=1
NO_VALUE_NO_DELEGATECALL=0

SET_MIN_BASE_FEE="setMinBaseFee(uint64)"
ASSIGN_ROLES="assignRoles(address,bytes32[],bool[])"
EXEC_WITH_ROLE="execTransactionWithRole(address,uint256,bytes,uint8,bytes32,bool)"
EXEC_TX="execTransaction(address,uint256,bytes,uint8,uint256,uint256,uint256,address,address,bytes)"
GET_TX_HASH="getTransactionHash(address,uint256,bytes,uint8,uint256,uint256,uint256,address,address,uint256)"

# --- helpers ------------------------------------------------------------------

fail() { echo "ERROR: $1"; exit 1; }
enabled() { [ "${!1:-false}" = true ]; }
call() { cast call "$@" -r "$L1_RPC_URL"; }
expect() { [ "$1" = "$2" ] || fail "$3"; }
word() { cast abi-encode "f($1)" "$2"; }

set_fee() { cast calldata "$SET_MIN_BASE_FEE" "$1"; }
assign_roles() { cast calldata "$ASSIGN_ROLES" "$1" "[$ROLE_KEY]" "[$2]"; }
scope_target() { cast calldata "scopeTarget(bytes32,address)" "$ROLE_KEY" "$1"; }
scope_function() {
    cast calldata "scopeFunction(bytes32,address,bytes4,(uint8,uint8,uint8,bytes)[],uint8)" \
        "$ROLE_KEY" "$1" "$(cast sig "$2")" "$3" "$NO_VALUE_NO_DELEGATECALL"
}
set_unwrapper() {
    cast calldata "setTransactionUnwrapper(address,bytes4,address)" \
        "$1" "$(cast sig "multiSend(bytes)")" "$MULTISEND_UNWRAPPER"
}

# add_call <label> <to> <calldata>: appends a multiSend entry to BATCH:
# operation (1 byte, 0 = call), to (20), value (32), data length (32), data.
add_call() {
    local data=${3#0x}
    BATCH+=$(printf '00%s%064x%064x%s' "${2#0x}" 0 $((${#data} / 2)) "$data")
    echo "  $1"
}

check_roles_module() {
    expect "$(call "$SAFE" "isModuleEnabled(address)(bool)" "$ROLES")" true "Roles is not a Safe module"
    expect "$(call "$ROLES" "owner()(address)")" "$SAFE" "Roles owner is not the Safe"
    expect "$(call "$ROLES" "avatar()(address)")" "$SAFE" "Roles avatar is not the Safe"
    expect "$(call "$ROLES" "target()(address)")" "$SAFE" "Roles target is not the Safe"
}

# check <allowed|rejected> <target> <calldata> <label>: eth_call as the keeper.
check() {
    local result=rejected
    call "$ROLES" "$EXEC_WITH_ROLE(bool)" "$2" 0 "$3" 0 "$ROLE_KEY" true --from "$KEEPER" \
        >/dev/null 2>&1 && result=allowed
    echo "  $4: $result"
    expect "$result" "$1" "$4 should be $1"
}

# --- steps and roles address --------------------------------------------------

STEPS=""
for step in INIT_ZODIAC SET_FEE_ROLE SELF_REVOKE_ROLE; do
    if enabled "$step"; then STEPS+=" $step"; fi
done
[ -n "$STEPS" ] || fail "Set at least one of INIT_ZODIAC, SET_FEE_ROLE, SELF_REVOKE_ROLE to true"

# Testnets already have Roles, so a new deployment needs a fresh salt nonce.
# The salt nonce is in the signed batch, so a re-run with SIG must reuse it.
if enabled INIT_ZODIAC && [ "$NETWORK" != mainnet ]; then
    [ -z "${SIG:-}" ] || [ -n "${SALT_NONCE:-}" ] || fail "With SIG, set SALT_NONCE to the signed value"
    SALT_NONCE=${SALT_NONCE:-$(date +%s)000}
fi
SALT_NONCE=${SALT_NONCE:-$ROLES_SALT_NONCE}
if [ "$NETWORK" = mainnet ]; then
    expect "$SALT_NONCE" "$ROLES_SALT_NONCE" "SALT_NONCE is pinned to $ROLES_SALT_NONCE on mainnet"
fi

# As deployed by ModuleProxyFactory.deployModule: CREATE2 of a minimal proxy with
# salt = keccak256(keccak256(initializer), saltNonce).
ROLES_SETUP=$(cast calldata "setUp(bytes)" \
    "$(cast abi-encode "f(address,address,address)" "$SAFE" "$SAFE" "$SAFE")")
ROLES_SALT=$(cast keccak \
    "$(cast concat-hex "$(cast keccak "$ROLES_SETUP")" "$(cast to-uint256 "$SALT_NONCE")")")
PROXY_CODE=0x602d8060093d393df3363d3d373d3d3d363d73${ROLES_MASTERCOPY#0x}5af43d82803e903d91602b57fd5bf3
# Computed by hand: `cast compute-address --salt` output differs across cast versions.
CREATE2_HASH=$(cast keccak \
    "$(cast concat-hex 0xff "$MODULE_FACTORY" "$ROLES_SALT" "$(cast keccak "$PROXY_CODE")")")
ROLES=$(cast to-check-sum-address "0x${CREATE2_HASH:26}")

# --- permissions --------------------------------------------------------------

# Condition tuple: (parent, paramType, operator, compValue).
#   paramType: None 0, Static 1, Array 4, Calldata 5
#   operator:  And 1, Matches 5, EqualTo 16, GreaterThan 17, LessThan 18

# setMinBaseFee: Matches -> And -> [fee > MIN_FEE - 1, fee < MAX_FEE + 1]
FEE_ABOVE_MIN="(1,1,17,$(word uint256 $((MIN_FEE - 1))))"
FEE_BELOW_MAX="(1,1,18,$(word uint256 $((MAX_FEE + 1))))"
FEE_CONDITIONS="[(0,5,5,0x),(0,0,1,0x),$FEE_ABOVE_MIN,$FEE_BELOW_MAX]"

# assignRoles: Matches -> [module == KEEPER, roleKeys Matches [ROLE_KEY], memberOf Matches [false]].
# Array.Matches with one child allows exactly one element.
IS_KEEPER="(0,1,16,$(word address "$KEEPER"))"
IS_ROLE_KEY="(2,1,16,$ROLE_KEY)"
IS_FALSE="(3,1,16,$(word bool false))"
REVOKE_CONDITIONS="[(0,5,5,0x),$IS_KEEPER,(0,4,5,0x),(0,4,5,0x),$IS_ROLE_KEY,$IS_FALSE]"

# --- pre-flight ---------------------------------------------------------------

echo "Network:      $NETWORK"
echo "Safe:         $SAFE"
echo "Roles:        $ROLES (salt nonce $SALT_NONCE)"
echo "SystemConfig: $SYSTEM_CONFIG"
echo "Keeper:       $KEEPER"
echo "Steps:       $STEPS"

echo "--- Pre-flight"
CHAIN_ID=$(cast chain-id -r "$L1_RPC_URL" 2>/dev/null) || fail "Cannot reach L1_RPC_URL"
expect "$CHAIN_ID" "$L1_CHAIN_ID" "L1_RPC_URL is chain $CHAIN_ID, expected $L1_CHAIN_ID"
expect "$(call "$SYSTEM_CONFIG" "owner()(address)")" "$SAFE" "SystemConfig owner is not the Safe"
if enabled INIT_ZODIAC; then
    expect "$(cast code "$ROLES" -r "$L1_RPC_URL")" 0x "Roles already deployed at $ROLES"
else
    check_roles_module
fi

# --- batch --------------------------------------------------------------------

echo "--- Batch"
BATCH=0x
if enabled INIT_ZODIAC; then
    DEPLOY_ROLES=$(cast calldata "deployModule(address,bytes,uint256)" \
        "$ROLES_MASTERCOPY" "$ROLES_SETUP" "$SALT_NONCE")
    add_call "deployModule Roles" "$MODULE_FACTORY" "$DEPLOY_ROLES"
    add_call "enableModule Roles" "$SAFE" "$(cast calldata "enableModule(address)" "$ROLES")"
    add_call "setTransactionUnwrapper MultiSend" "$ROLES" "$(set_unwrapper "$MULTISEND")"
    add_call "setTransactionUnwrapper MultiSendCallOnly" "$ROLES" "$(set_unwrapper "$MULTISEND_CALL_ONLY")"
fi
if enabled SET_FEE_ROLE; then
    add_call "assignRoles keeper" "$ROLES" "$(assign_roles "$KEEPER" true)"
    add_call "scopeTarget SystemConfig" "$ROLES" "$(scope_target "$SYSTEM_CONFIG")"
    add_call "scopeFunction setMinBaseFee" "$ROLES" \
        "$(scope_function "$SYSTEM_CONFIG" "$SET_MIN_BASE_FEE" "$FEE_CONDITIONS")"
fi
if enabled SELF_REVOKE_ROLE; then
    add_call "scopeTarget Roles" "$ROLES" "$(scope_target "$ROLES")"
    add_call "scopeFunction assignRoles" "$ROLES" \
        "$(scope_function "$ROLES" "$ASSIGN_ROLES" "$REVOKE_CONDITIONS")"
fi

# --- safe tx ------------------------------------------------------------------

TX_DATA=$(cast calldata "multiSend(bytes)" "$BATCH")
SAFE_TX=("$MULTISEND_CALL_ONLY" 0 "$TX_DATA" "$DELEGATECALL" 0 0 0 "$ZERO" "$ZERO")
NONCE=$(call "$SAFE" "nonce()(uint256)")
SAFE_TX_HASH=$(call "$SAFE" "$GET_TX_HASH(bytes32)" "${SAFE_TX[@]}" "$NONCE")

echo "--- Safe tx (all other fields 0)"
echo "  to:         $MULTISEND_CALL_ONLY (MultiSendCallOnly)"
echo "  operation:  $DELEGATECALL (delegatecall)"
echo "  nonce:      $NONCE"
echo "  data:       $TX_DATA"
echo "  safeTxHash: $SAFE_TX_HASH"

# --- sign and execute ---------------------------------------------------------

THRESHOLD=$(call "$SAFE" "getThreshold()(uint256)")
if [ -z "${SIG:-}" ] && [ "$THRESHOLD" != 1 ]; then
    echo "Safe threshold is $THRESHOLD: sign safeTxHash, then re-run with SIG and SALT_NONCE=$SALT_NONCE"
    exit 0
fi

: "${PK:?PK is required to send the Safe tx}"
if [ -z "${SIG:-}" ]; then
    OWNER=$(cast wallet address --private-key "$PK")
    expect "$(call "$SAFE" "isOwner(address)(bool)" "$OWNER")" true "$OWNER is not a Safe owner"
    # Pre-validated signature (r = owner, s = 0, v = 1): valid because the owner sends the tx.
    SIG=0x000000000000000000000000${OWNER#0x}$(printf '%064d' 0)01
fi

echo "--- Execute"
RECEIPT=$(cast send "$SAFE" "$EXEC_TX" "${SAFE_TX[@]}" "$SIG" \
    --private-key "$PK" -r "$L1_RPC_URL" --json) || fail "cast send failed: $RECEIPT"
RESULT=$(jq -r '.status + " " + .transactionHash' <<<"$RECEIPT")
echo "  $RESULT"
expect "${RESULT% *}" 0x1 "Safe tx reverted"

# --- post-checks --------------------------------------------------------------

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
