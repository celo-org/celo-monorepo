# Optimism Utility Scripts

This directory contains Foundry scripts and shell utilities for managing Optimism dispute games and anchor state. These scripts interact with the Optimism repository and must be executed from the Optimism contracts-bedrock directory.

## Important Usage Note

**All Foundry scripts in this directory must be executed with root pointing to the Optimism repository contracts folder:**

```bash
forge script --root $PATH_TO_OP_REPO/packages/contracts-bedrock
```

## Scripts

### `CloseRecentGame.s.sol`

Closes the most recent eligible fault dispute game, which updates the anchor state in the registry. The script searches through recent games to find one that is resolved, finalized, and ready to be closed.

**Features:**

- Iterates through recent games in reverse chronological order (newest first)
- Validates game status (not in progress, resolved, finalized)
- Checks if game is already closed before attempting to close
- Configurable search limit via MAX environment variable
- Emits events for all execution paths
- Proper use of broadcast for state-changing operations

**Required Environment Variables:**

- `FACTORY` - Address of the DisputeGameFactory
- `REGISTRY` - Address of the AnchorStateRegistry

**Optional Environment Variables:**

- `MAX` - Maximum number of recent games to check (default: 50)

**Example Execution:**

```bash
FACTORY="0x..." REGISTRY="0x..." forge script CloseRecentGame.s.sol --root $PATH_TO_OP_REPO/packages/contracts-bedrock --broadcast --private-key $PK --rpc-url $RPC

# With custom max games to check
FACTORY="0x..." REGISTRY="0x..." MAX=100 forge script CloseRecentGame.s.sol --root $PATH_TO_OP_REPO/packages/contracts-bedrock --broadcast --private-key $PK --rpc-url $RPC
```

**Events Emitted:**

- `AnchorStateUpdated(address game, uint256 index, GameStatus status, Timestamp created)` - Game successfully closed
- `AnchorStateUpToDate()` - Most recent eligible game already closed
- `NoGamesFound()` - Factory has no games
- `NoEligibleGamesFound()` - No games in the checked range are eligible for closing

**Validation Checks:**

1. Game status is not IN_PROGRESS
2. Game has been resolved (resolvedAt != 0)
3. Game has been finalized by the registry
4. Game hasn't already been closed (bondDistributionMode == UNDECIDED)

### `close-recent-game.sh`

Shell wrapper script that simplifies execution of CloseRecentGame.s.sol by handling environment variable validation and forge command construction.

**Features:**

- Validates required environment variables before execution
- Automatically constructs --root path from OP_DIR
- Provides clear error messages for missing configuration
- Uses proper error handling with set -euo pipefail
- Executes forge script with broadcast enabled

**Required Environment Variables:**

- `L1_RPC_URL` - RPC URL for L1 network
- `OP_DIR` - Path to Optimism repository contracts directory
- `PK` - Private key for transaction signing
- `FACTORY` - Address of the DisputeGameFactory (passed to forge script)
- `REGISTRY` - Address of the AnchorStateRegistry (passed to forge script)

**Example Execution:**

```bash
export L1_RPC_URL="https://..."
export OP_DIR="/path/to/optimism"
export PK="0x..."
export FACTORY="0x..."
export REGISTRY="0x..."
./close-recent-game.sh
```

### `PruneGamesFromStorage.s.sol`

Maintenance script that removes games from the DisputeGameFactory storage to reduce storage costs and optimize factory performance. This is a critical operation that temporarily upgrades the factory to a pruning contract, removes games from the end of the array (higher indices), then restores the original implementation.

**Features:**

- Temporarily upgrades DisputeGameFactory to DisputeGameFactoryPrunner
- Prunes games from the end of the storage array (higher indices)
- Automatically restores original factory implementation
- Verifies oldest retained game after pruning
- Emits events for each pruned game via GamePruned event

**Required Environment Variables:**

- `FACTORY` - Address of the DisputeGameFactory proxy
- `PROXY_ADMIN` - Address of the ProxyAdmin contract
- `RETENTION_INDEX` - Index up to which games are retained (all games with index ≤ RETENTION_INDEX are kept, games with higher indices are removed)

**Example Execution:**

```bash
# Keep games 0-100, remove games 101+
FACTORY="0x..." PROXY_ADMIN="0x..." RETENTION_INDEX=100 forge script PruneGamesFromStorage.s.sol --root $PATH_TO_OP_REPO/packages/contracts-bedrock --broadcast --private-key $PK --rpc-url $RPC
```

**Process Flow:**

1. Store original factory implementation address
2. Deploy and upgrade to DisputeGameFactoryPrunner
3. Call pruneGames() to remove games from storage (from end of array)
4. Restore original factory implementation
5. Verify final game count and oldest retained game

**Safety Considerations:**

- This operation modifies critical factory storage - use with caution
- Requires ProxyAdmin privileges to upgrade factory
- Games are permanently removed from factory storage (though on-chain game contracts remain)
- Ensure RETENTION_INDEX is correct before execution
- Consider creating games backup before pruning

### `DisputeGameFactoryPrunner.sol`

Helper contract used by `PruneGamesFromStorage.s.sol` to remove games from DisputeGameFactory storage. This contract replicates the factory's storage layout to safely manipulate the internal game arrays and mappings.

**Features:**

- Matches DisputeGameFactory storage layout exactly (slots 103-104)
- Provides pruneGames() function to remove games from end of array
- Emits GamePruned event for each removed game
- Computes game UUIDs to properly clean up mapping storage

**Storage Layout:**

- `uint256[103] __gap` - Reserved slots 0-102 (matches factory layout)
- `mapping(Hash => GameId) _disputeGames` - Slot 103 (game UUID to ID mapping)
- `GameId[] _disputeGameList` - Slot 104 (array of all game IDs)

**Key Function:**

```solidity
function pruneGames(uint256 _desiredLength) external
```

Removes games from storage until `_disputeGameList.length == _desiredLength`.

**Event:**

```solidity
event GamePruned(
  uint256 indexed index,
  GameId indexed gameId,
  Hash indexed gameUUID,
  GameType gameType,
  address gameProxy
)
```

**Note:** This contract is only temporarily set as the factory implementation during the pruning operation and is immediately replaced with the original implementation afterwards.

### `ResetAnchorGame.s.sol`

Maintenance script that directly sets the anchor game in the AnchorStateRegistry by manipulating storage slot 3. This is a critical operation that temporarily upgrades the registry to StorageSetter, updates the anchorGame storage slot, then restores the original implementation.

**Features:**

- Temporarily upgrades AnchorStateRegistry to StorageSetter
- Directly sets storage slot 3 (anchorGame) to a new game address
- Automatically restores original registry implementation
- Verifies anchor game after restoration
- Emits AnchorGameReset event for tracking

**Required Environment Variables:**

- `REGISTRY` - Address of the AnchorStateRegistry proxy
- `PROXY_ADMIN` - Address of the ProxyAdmin contract
- `ANCHOR_GAME` - Address of the new anchor game to set

**Example Execution:**

```bash
REGISTRY="0x..." PROXY_ADMIN="0x..." ANCHOR_GAME="0x..." forge script ResetAnchorGame.s.sol --root $PATH_TO_OP_REPO/packages/contracts-bedrock --broadcast --private-key $PK --rpc-url $RPC
```

**Process Flow:**

1. Store original registry implementation address
2. Read current anchor game from slot 3
3. Deploy and upgrade to StorageSetter
4. Call setAddress() to set slot 3 to new anchor game
5. Restore original registry implementation
6. Verify anchor game via registry.anchorGame()
7. Emit AnchorGameReset event

**Storage Slot Modified:**

- **Slot 3**: `anchorGame` (IFaultDisputeGame) - The game whose claim is currently being used as the anchor state

**Event:**

```solidity
event AnchorGameReset(
  address indexed previousGame,
  address indexed newGame
)
```

**Safety Considerations:**

- This operation modifies critical registry storage - use with extreme caution
- Requires ProxyAdmin privileges to upgrade registry
- The anchor game address is used for proving withdrawals and disputes
- Ensure ANCHOR_GAME points to a valid, finalized fault dispute game
- Setting an invalid anchor game can break the withdrawal system
- Verify the game type and status before setting
- Consider impact on in-flight withdrawals

**Use Cases:**

- Emergency recovery when anchor state needs manual correction
- Testing anchor state behavior in non-production environments
- Fixing anchor state after disputed game resolution issues

### `SafeResetAnchorGame.s.sol`

Safe multisig version of `ResetAnchorGame.s.sol`. Overrides the `anchorGame` storage slot (slot 3) on the AnchorStateRegistry via a Gnosis Safe transaction. Uses the same StorageSetter + upgradeAndCall pattern as `SafeRetireASR.s.sol`.

**Features:**

- Deterministic CREATE2 deployment of StorageSetter (salt: `SafeResetAnchorGame`)
- Temporarily upgrades AnchorStateRegistry to StorageSetter via `upgradeAndCall`
- Sets storage slot 3 (`anchorGame`) to the new game address using `setAddress`
- Restores original ASR implementation in the same multicall
- `getTransactionHash()` for offline signing, `execTransaction()` for execution
- Post-execution verification reads `anchorGame()` and asserts match

**Required Environment Variables:**

- `ASR` - Address of the AnchorStateRegistry proxy
- `PROXY_ADMIN` - Address of the ProxyAdmin contract
- `SAFE` - Address of the Gnosis Safe to execute the transaction
- `SENDER` - Address of the sender in the Gnosis Safe
- `ANCHOR_GAME` - Address of the new anchor game to set
- `SIG` (optional) - Pre-collected signatures for the Safe transaction

**Example Execution:**

```bash
# Step 1: Get transaction hash for signing
ASR="0x..." PROXY_ADMIN="0x..." SAFE="0x..." SENDER="0x..." ANCHOR_GAME="0x..." \
  forge script SafeResetAnchorGame.s.sol:SafeResetAnchorGame \
  --sig "getTransactionHash()" \
  --root $OP_DIR/packages/contracts-bedrock --rpc-url $RPC

# Step 2: Execute with collected signatures
ASR="0x..." PROXY_ADMIN="0x..." SAFE="0x..." SENDER="0x..." ANCHOR_GAME="0x..." SIG="0x..." \
  forge script SafeResetAnchorGame.s.sol:SafeResetAnchorGame \
  --sig "execTransaction()" \
  --root $OP_DIR/packages/contracts-bedrock --broadcast --private-key $PK --rpc-url $RPC
```

**Storage Slot Modified:**

- **Slot 3**: `anchorGame` (IFaultDisputeGame) - The game whose claim is currently being used as the anchor state

### `MigrateOwnershipToSafe.s.sol`

Foundry script that migrates OP Stack L1 contract ownership from an EOA to a Gnosis Safe. Performs four operations in a single broadcast: transfers ProxyAdmin ownership, transfers SystemConfig ownership, transfers DisputeGameFactory ownership, and migrates the SuperchainConfig proxy admin from a separate ProxyAdmin to the main one.

**Features:**

- Transfers ProxyAdmin ownership (controls all proxy upgrades and AddressManager)
- Transfers SystemConfig ownership (controls L2 system configuration parameters)
- Transfers DisputeGameFactory ownership (controls game type registration and implementations)
- Migrates SuperchainConfig from a separate ProxyAdmin to the main one via changeProxyAdmin()
- Pre-flight checks verify current ownership and validate EIP-1967 admin slots before execution
- Skips already-migrated contracts to avoid redundant transactions
- Post-migration verification confirms all ownerships transferred correctly and all EIP-1967 admin slots are consistent
- Emits `OwnershipMigratedToSafe` event on completion

**Required Environment Variables:**

- `NEW_SAFE` - Address of the target Gnosis Safe
- `NETWORK` - Network identifier (currently only `chaos` is supported)

**Example Execution:**

```bash
NEW_SAFE="0x..." NETWORK=chaos forge script MigrateOwnershipToSafe.s.sol --root $PATH_TO_OP_REPO/packages/contracts-bedrock --broadcast --private-key $PK --rpc-url $RPC
```

**Process Flow:**

1. Load network config (proxy addresses, contract references)
2. Run pre-flight checks: verify current ownership, validate EIP-1967 admin slots
3. Execute migration in a single broadcast: ProxyAdmin, SystemConfig, DisputeGameFactory, SuperchainConfig
4. Run post-migration verification: confirm all ownerships and admin slots
5. Emit `OwnershipMigratedToSafe` event

**Event:**

```solidity
event OwnershipMigratedToSafe(
  address indexed proxyAdmin,
  address indexed previousOwner,
  address indexed newSafe
)
```

**Safety Considerations:**

- Irreversible once broadcast - verify `NEW_SAFE` is the correct Safe address before running
- Pre-flight aborts if SuperchainConfig has an unexpected admin (neither the known old ProxyAdmin nor the main one)
- AddressManager ownership is not transferred directly; it remains owned by ProxyAdmin, which is transferred to the Safe

### `migrate-ownership-to-safe.sh`

Shell wrapper that simplifies execution of `MigrateOwnershipToSafe.s.sol` by validating environment variables and constructing the forge command.

**Features:**

- Validates all required environment variables before execution
- Automatically constructs `--root` path from `OP_DIR`
- Provides clear error messages for missing configuration
- Uses proper error handling with `set -euo pipefail`
- Executes forge script with `--broadcast` enabled

**Required Environment Variables:**

- `L1_RPC_URL` - RPC URL for the L1 network
- `OP_DIR` - Path to the Optimism repository root
- `PK` - Private key of the current owner EOA
- `NETWORK` - Network identifier (passed to forge script)
- `NEW_SAFE` - Address of the target Gnosis Safe (passed to forge script)

**Example Execution:**

```bash
export L1_RPC_URL="https://..."
export OP_DIR="/path/to/optimism"
export PK="0x..."
export NETWORK=chaos
export NEW_SAFE="0x..."
./migrate-ownership-to-safe.sh
```

### `setup-zodiac-roles.sh`

Configures a Safe's Zodiac Roles v2 module so a keeper EOA can call `SystemConfig.setMinBaseFee(uint64)` within 60..6000 gwei (inclusive) and revoke its own role, and nothing else. Each run builds one Safe tx: a delegatecall to `MultiSendCallOnly` batching the enabled steps.

**Steps** (set to `true`; at least one):

| Flag | Calls in the batch |
| --- | --- |
| `INIT_ZODIAC` | `ModuleProxyFactory.deployModule` (Roles proxy, owner = avatar = target = Safe), `Safe.enableModule`, `Roles.setTransactionUnwrapper` for `MultiSend` and `MultiSendCallOnly` |
| `SET_FEE_ROLE` | `assignRoles` (grant the keeper the role), `scopeTarget` + `scopeFunction` on SystemConfig `setMinBaseFee` (conditions: `Calldata.Matches -> And -> [GreaterThan(min - 1), LessThan(max + 1)]`) |
| `SELF_REVOKE_ROLE` | `scopeTarget` + `scopeFunction` on Roles `assignRoles` (conditions: `module == keeper`, `roleKeys == [MIN_BASE_FEE_KEEPER]`, `memberOf == [false]`), so the keeper can only remove itself. Expects the keeper to hold the role |

All scopes allow no value and no delegatecall. With `SALT_NONCE=1795524226038`, the `INIT_ZODIAC` batch matches the Celo Sepolia Safe tx at nonce 19 byte for byte (pre-flight refuses to send it there, since that Roles module already exists).

**Process Flow:**

1. Pre-flight: SystemConfig is owned by the Safe. With `INIT_ZODIAC`, nothing is deployed at the Roles address yet; without it, Roles is enabled with owner, avatar and target set to the Safe
2. Build the batch and print the Safe tx (`to`, `operation`, `nonce`, `data`, `safeTxHash`)
3. Sign and execute:
   - `SIG` unset, Safe threshold 1: execute with `PK`'s pre-validated owner signature (`v = 1`)
   - `SIG` unset, threshold > 1: stop after printing. Owners sign `safeTxHash` (e.g. `cast wallet sign --no-hash`), then re-run with `SIG` (signatures concatenated in ascending signer address order) and any funded `PK`. On testnets with `INIT_ZODIAC`, also pass the same `SALT_NONCE`
4. Post-checks with `eth_call` as the keeper, per enabled step: Roles enabled and owned by the Safe; min and max fee allowed, min - 1 and max + 1 revert; self-revoke allowed, self-grant and revoking another member revert

The Roles address is the CREATE2 address from `ModuleProxyFactory.deployModule(mastercopy, setUp(Safe, Safe, Safe), SALT_NONCE)`, so it is known before deployment. Mainnet pins `SALT_NONCE` to `1797344279489` (a ms timestamp, as the Zodiac app uses) and refuses any other value, so every run targets the same Roles address. On testnets, where Roles already exists, `INIT_ZODIAC` defaults `SALT_NONCE` to the current time in milliseconds; the script prints it, reuse it for every later run against that Roles module.

**Configuration:**

| Parameter | `havoc` | `chaos` | `sepolia` (Celo Sepolia) | `mainnet` (Celo Mainnet) |
| --- | --- | --- | --- | --- |
| L1 | Ethereum Sepolia | Ethereum Sepolia | Ethereum Sepolia | Ethereum Mainnet |
| Safe | `0x3Da8387E062A4B93EF08E84812b4bcbbBa7a0c3d` | `0x6F8DB5374003c9ffa7084d8b65c57655963766a9` | `0x769b480A8036873a2a5EB01FE39278e5Ab78Bb27` | `0x9Eb44Da23433b5cAA1c87e35594D15FcEb08D34d` (cLabs, 6-of-8) |
| Roles module | `0xD33a8755B4E57fb67da6c30A5f9034146E2cbEDD` | `0x9A25668C97B68cD19541F7fA7073B56f834dC8fF` | `0xad1058cafa8FEE9E21558f9728fBF8F5da4Ed334` | `0x01d5E9Aa424a69eF624acd371Cd0Cf0dD12f98f9` (not deployed yet) |
| Salt nonce | `1795431469695` | `1795518920698` | `1795524226038` | `1797344279489` |
| SystemConfig | `0xaFc6Fa968aEBf7B4030F4AcAE02DA34C3287BC78` | `0x6bAf5959Cc06a39793c338E6586f49473C731b4c` | `0x760a5F022C9940f4A074e0030be682F560d29818` | `0x89E31965D844a309231B1f17759Ccaf1b7c09861` |
| Keeper | `0x899a864C6bE2c573a98d8493961F4D4c0F7Dd0CC` | `0x865d05C8bB46E7AF16D6Dc99ddfb2e64BBec1345` | `0x625f0Ad8Aee5D567E34D42787934Da7B8517A6Fc` | `0xc3f5cDd4E8413b0535b55B8457Ae9A8B7AafA488` |
| Role key | `MIN_BASE_FEE_KEEPER` (bytes32 string) | same | same | same |

Shared Zodiac and Safe contracts, same on Ethereum Sepolia and Mainnet: ModuleProxyFactory `0x000000000000aDdB49795b0f9bA5BC298cDda236`, Roles mastercopy `0xF2964CE6161ce0e75964Fe7927cE114cb0B283D5`, MultiSend `0x38869bf66a61cF6bDB996A6aE40D5853Fd43B526`, MultiSendCallOnly `0x9641d764fc13c8B624c04430C7356C1C7C8102e2`, MultiSendUnwrapper `0xB4Cd4bb764C089f20DA18700CE8bc5e49F369efD`.

**Environment Variables:**

- `L1_RPC_URL` (required) - RPC URL for the L1 network
- `NETWORK` (required) - Network identifier (`havoc`, `chaos`, `sepolia` or `mainnet`)
- `INIT_ZODIAC`, `SET_FEE_ROLE`, `SELF_REVOKE_ROLE` - Steps to include (`true`)
- `PK` - Private key that sends the Safe tx (a Safe owner when `SIG` is unset)
- `SIG` (optional) - Safe owner signatures on `safeTxHash`
- `SALT_NONCE` - Roles salt nonce. Defaults to the network's value (table above). On testnets with `INIT_ZODIAC`: defaults to the current time in ms, required when re-running with `SIG`

**Example Execution:**

```bash
# Celo Sepolia: add self-revoke to the existing setup (threshold 1)
NETWORK=sepolia SELF_REVOKE_ROLE=true L1_RPC_URL="https://..." PK="0x..." ./setup-zodiac-roles.sh

# Mainnet: print the Safe tx and safeTxHash for signing
NETWORK=mainnet INIT_ZODIAC=true SET_FEE_ROLE=true SELF_REVOKE_ROLE=true \
  L1_RPC_URL="https://..." ./setup-zodiac-roles.sh

# Mainnet: execute with collected signatures
NETWORK=mainnet INIT_ZODIAC=true SET_FEE_ROLE=true SELF_REVOKE_ROLE=true \
  SIG="0x..." L1_RPC_URL="https://..." PK="0x..." ./setup-zodiac-roles.sh
```

On a mainnet fork, `../fork/mock-mainnet.sh` makes the cLabs Safe a 2-of-2 of `MOCKED_SIGNER_1` and `MOCKED_SIGNER_2`; sign `safeTxHash` with both keys and pass them as `SIG`.

**Mainnet Signing Ceremony:**

The mainnet signatures were collected with CeloSuperchainOps (`dynamic-fee-zodiac`: same `data`, refund receiver `0x95FFAC468e37DdeEF407FfEf18f0cC9E86D8f13B`, safeTxHash `0x79cc436082b18191918ef65cc07a2dc67c9277360344c0eab1f5186ce1bc276e` at nonce 36). They don't match the refund-free hash printed here, so execute with `../exec/exec-upgrade.sh mainnet dynamic-fee-zodiac`.

1. Each signer runs the print command above on their own RPC and checks that `safeTxHash` and `data` match the coordinator's, and that the output shows Roles `0x01d5E9Aa424a69eF624acd371Cd0Cf0dD12f98f9`, keeper `0xc3f5cDd4E8413b0535b55B8457Ae9A8B7AafA488` and 9 batch calls. The Safe UI decodes the same `to`/`data`/`operation`/`nonce` for a second look.
2. `safeTxHash` includes the Safe nonce read at print time. If any other cLabs Safe tx executes first, every collected signature becomes invalid: re-run the print step right before signing, and queue nothing else at that nonce.
3. Sign `safeTxHash`:
   - Software key: `cast wallet sign --no-hash --private-key "$KEY" "$SAFE_TX_HASH"`
   - Hardware wallet: sign the same tx through the Safe UI (EIP-712), or `cast wallet sign --ledger "$SAFE_TX_HASH"` (eth_sign) and add 4 to the last byte (`v`), which tells the Safe it is an eth_sign signature
4. Concatenate the signatures in ascending signer address order into `SIG` and execute. A bad or missing signature makes `cast send` fail with the Safe's `GS0xx` error, and nothing is sent.
5. Before the keeper acts, fund it with ETH for gas. `set-min-base-fee.sh` does not support `mainnet` yet; until then, call `execTransactionWithRole` on Roles directly, as in the revoke command below.

The keeper then sets the fee with `set-min-base-fee.sh` (`havoc`, `chaos` and `sepolia` only). To give up the role, the keeper runs (`$ROLES` from the table above):

```bash
ROLE_KEY=$(cast format-bytes32-string MIN_BASE_FEE_KEEPER)
KEEPER=$(cast wallet address --private-key "$PK")
cast send "$ROLES" "execTransactionWithRole(address,uint256,bytes,uint8,bytes32,bool)" \
  "$ROLES" 0 "$(cast calldata "assignRoles(address,bytes32[],bool[])" "$KEEPER" "[$ROLE_KEY]" "[false]")" \
  0 "$ROLE_KEY" true --private-key "$PK" -r "$L1_RPC_URL"
```

Only the Safe can grant the role again, by re-running this script with `SET_FEE_ROLE=true`.

### `set-min-base-fee.sh`

Sets `SystemConfig.minBaseFee` as the keeper, by calling `execTransactionWithRole` on the Roles module with role `MIN_BASE_FEE_KEEPER`. Only values in 60..6000 gwei pass; the role rejects anything else.

**Process Flow:**

1. Read the current `minBaseFee`; exit if it already equals the new value
2. Simulate the call with `eth_call` as the keeper; exit on revert (value out of range, or `PK` is not the keeper)
3. Send the transaction (skipped with `DRY_RUN=1`) and check that `minBaseFee()` now equals the new value

**Required Environment Variables:**

- `L1_RPC_URL` - RPC URL for the L1 network
- `PK` - Private key of the network's keeper (see the `setup-zodiac-roles.sh` table), funded with ETH for gas (~101k gas)
- `NETWORK` - Network identifier (`havoc`, `chaos` or `sepolia`)
- `MIN_BASE_FEE_WEI` - New minimum base fee in wei

**Optional Environment Variables:**

- `DRY_RUN` - Set to `1` to simulate only

**Example Execution:**

```bash
# 25 gwei
NETWORK=havoc L1_RPC_URL="https://..." PK="0x..." MIN_BASE_FEE_WEI=25000000000 ./set-min-base-fee.sh

# Simulate only
NETWORK=chaos L1_RPC_URL="https://..." PK="0x..." MIN_BASE_FEE_WEI=25000000000 DRY_RUN=1 ./set-min-base-fee.sh
```

### `SafePruneGamesFromStorage.s.sol`

Safe multisig version of `PruneGamesFromStorage.s.sol`. Prunes games from DisputeGameFactory storage via a Gnosis Safe transaction. Uses the same temporary upgrade pattern as the non-Safe version: deploys DisputeGameFactoryPrunner via deterministic CREATE2, upgrades the factory via `upgradeAndCall`, prunes, then restores the original implementation. Includes a MAX_PRUNE=500 limit per execution.

**Features:**

- Deterministic CREATE2 deployment of DisputeGameFactoryPrunner
- Temporarily upgrades DisputeGameFactory to DisputeGameFactoryPrunner via `upgradeAndCall`
- Prunes games from the end of the storage array (higher indices)
- Restores original factory implementation in the same multicall
- MAX_PRUNE=500 limit per execution
- `getTransactionHash()` for offline signing, `execTransaction()` for execution
- Post-execution verification confirms game count matches `retentionIndex + 1` and logs the retained game at the retention index

**Required Environment Variables:**

- `FACTORY` - Address of the DisputeGameFactory proxy
- `PROXY_ADMIN` - Address of the ProxyAdmin contract
- `SAFE` - Address of the Gnosis Safe to execute the transaction
- `SENDER` - Address of the sender in the Gnosis Safe
- `RETENTION_INDEX` - Index up to which games are retained

**Optional Environment Variables:**

- `SIG` - Pre-collected signatures for the Safe transaction

**Example Execution:**

```bash
# Step 1: Get transaction hash
FACTORY="0x..." PROXY_ADMIN="0x..." SAFE="0x..." SENDER="0x..." RETENTION_INDEX=100 \
  forge script SafePruneGamesFromStorage.s.sol:SafePruneGamesFromStorage \
  --sig "getTransactionHash()" \
  --root $OP_DIR/packages/contracts-bedrock --rpc-url $RPC

# Step 2: Execute
FACTORY="0x..." PROXY_ADMIN="0x..." SAFE="0x..." SENDER="0x..." RETENTION_INDEX=100 SIG="0x..." \
  forge script SafePruneGamesFromStorage.s.sol:SafePruneGamesFromStorage \
  --sig "execTransaction()" \
  --root $OP_DIR/packages/contracts-bedrock --broadcast --private-key $PK --rpc-url $RPC
```

### `SafeRetireASR.s.sol`

Retires the AnchorStateRegistry via a Gnosis Safe transaction by setting a `retirementTimestamp` in storage slot 6. Uses StorageSetter deployed via deterministic CREATE2 (salt: `SafeRetireASR`). Slot 6 is packed: `respectedGameType` (uint32, offset 0) and `retirementTimestamp` (uint64, offset 4). The script preserves the existing `respectedGameType` while writing the new timestamp.

**Features:**

- Deterministic CREATE2 deployment of StorageSetter (salt: `SafeRetireASR`)
- Temporarily upgrades AnchorStateRegistry to StorageSetter via `upgradeAndCall`
- Writes packed slot 6 preserving `respectedGameType` while setting `retirementTimestamp`
- Restores original ASR implementation in the same multicall
- `getTransactionHash()` for offline signing, `execTransaction()` for execution
- Post-execution verification confirms `retirementTimestamp` and `respectedGameType` are correct

**Required Environment Variables:**

- `ASR` - Address of the AnchorStateRegistry proxy
- `PROXY_ADMIN` - Address of the ProxyAdmin contract
- `SAFE` - Address of the Gnosis Safe to execute the transaction
- `SENDER` - Address of the sender in the Gnosis Safe

**Optional Environment Variables:**

- `SIG` - Pre-collected signatures for the Safe transaction
- `RETIREMENT_TIMESTAMP` - Timestamp to set as the retirement time (defaults to `block.timestamp - 30 days`)

**Storage Slot Modified:**

- **Slot 6**: packed (`respectedGameType` uint32 at offset 0, `retirementTimestamp` uint64 at offset 4)

**Example Execution:**

```bash
# Step 1: Get transaction hash
ASR="0x..." PROXY_ADMIN="0x..." SAFE="0x..." SENDER="0x..." \
  forge script SafeRetireASR.s.sol:SafeRetireASR \
  --sig "getTransactionHash()" \
  --root $OP_DIR/packages/contracts-bedrock --rpc-url $RPC

# Step 2: Execute
ASR="0x..." PROXY_ADMIN="0x..." SAFE="0x..." SENDER="0x..." SIG="0x..." \
  forge script SafeRetireASR.s.sol:SafeRetireASR \
  --sig "execTransaction()" \
  --root $OP_DIR/packages/contracts-bedrock --broadcast --private-key $PK --rpc-url $RPC

# With explicit retirement timestamp
ASR="0x..." PROXY_ADMIN="0x..." SAFE="0x..." SENDER="0x..." RETIREMENT_TIMESTAMP=1700000000 SIG="0x..." \
  forge script SafeRetireASR.s.sol:SafeRetireASR \
  --sig "execTransaction()" \
  --root $OP_DIR/packages/contracts-bedrock --broadcast --private-key $PK --rpc-url $RPC
```

### `SafeSystemConfigOwner.s.sol`

Transfers SystemConfig ownership via a Gnosis Safe transaction. Calls `transferOwnership()` on the SystemConfig contract through the Safe using a standard `Operation.Call` (not multicall or delegatecall).

**Features:**

- Calls `transferOwnership()` on SystemConfig through the Safe
- Uses `Operation.Call` (single call, not multicall)
- `getTransactionHash()` for offline signing, `execTransaction()` for execution
- Pre-execution check verifies the Safe is the current SystemConfig owner
- Post-execution verification confirms the new owner matches `NEW_OWNER`

**Required Environment Variables:**

- `SYSTEM_CONFIG` - Address of the SystemConfig proxy
- `SAFE` - Address of the Gnosis Safe to execute the transaction
- `SENDER` - Address of the sender in the Gnosis Safe
- `NEW_OWNER` - Address of the new SystemConfig owner

**Optional Environment Variables:**

- `SIG` - Pre-collected signatures for the Safe transaction

**Example Execution:**

```bash
# Step 1: Get transaction hash
SYSTEM_CONFIG="0x..." SAFE="0x..." SENDER="0x..." NEW_OWNER="0x..." \
  forge script SafeSystemConfigOwner.s.sol:SafeSystemConfigOwner \
  --sig "getTransactionHash()" \
  --root $OP_DIR/packages/contracts-bedrock --rpc-url $RPC

# Step 2: Execute
SYSTEM_CONFIG="0x..." SAFE="0x..." SENDER="0x..." NEW_OWNER="0x..." SIG="0x..." \
  forge script SafeSystemConfigOwner.s.sol:SafeSystemConfigOwner \
  --sig "execTransaction()" \
  --root $OP_DIR/packages/contracts-bedrock --broadcast --private-key $PK --rpc-url $RPC
```

## Notes

- **Critical**: All Foundry scripts must be executed from the Optimism contracts-bedrock directory using `--root` flag
- The `CloseRecentGame.s.sol` script stops after finding and closing the first eligible game
- Games must pass all validation checks before being closed
- The `PruneGamesFromStorage.s.sol` script is a destructive operation - games are permanently removed from factory storage
- Pruning games does not affect the deployed game contracts themselves, only the factory's internal tracking
- Always verify the RETENTION_INDEX value before pruning to avoid removing games that should be retained
- Consider the gas cost implications of pruning large numbers of games in a single transaction
- The `ResetAnchorGame.s.sol` script is a **highly sensitive operation** that directly modifies anchor state
- Only use `ResetAnchorGame.s.sol` in emergency situations or testing environments
- Setting an incorrect anchor game can break withdrawals and dispute resolution
- Both `PruneGamesFromStorage.s.sol` and `ResetAnchorGame.s.sol` use the temporary upgrade pattern for safety
