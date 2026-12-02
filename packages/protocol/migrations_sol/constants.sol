pragma solidity >=0.8.7 <0.9.0;

import { Vm } from "forge-std-8/Vm.sol";

import { TestConstants } from "@test-sol/constants.sol";

contract MigrationsConstants is TestConstants {
  // List of contracts that are expected to be in Registry.sol
  string[] contractsInRegistry = [
    "Accounts",
    "CeloUnreleasedTreasury",
    "CeloToken",
    "Election",
    "EpochRewards",
    "EpochManager",
    "Escrow",
    "FederatedAttestations",
    "FeeCurrencyDirectory",
    "FeeHandler",
    "Freezer",
    "Governance",
    "GovernanceSlasher",
    "LockedGold", // TODO: eventually has to be renamed to LockedCelo
    "OdisPayments",
    "PriceFeedOracleAdapter",
    "Registry",
    "ScoreManager",
    "SortedOracles",
    "Validators",
    "MentoFeeHandlerSeller",
    "UniswapFeeHandlerSeller"
  ];

  // Mento contracts deployed by the migration but not part of the core
  // contractsInRegistry set (kept around mainly for StableToken compatibility).
  string[] mentoContractsInRegistry = [
    "Reserve",
    "StableToken",
    "StableTokenEUR",
    "StableTokenBRL"
  ];

  /**
   * @notice Resolves a contract's forge artifact path.
   * @dev Implementations compile with Solidity 0.8 into out (the default profile). The
   * proxies, their factory and the vendored Mento contracts are Solidity 0.5 and are
   * built by the solc05 profile into out-solc-0.5. Resolving by what actually exists on
   * disk replaces the hand-maintained per-contract version list this contract used to
   * carry.
   */
  function getContractArtifactPath(string memory contractName) public returns (string memory) {
    Vm vm_ = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    string memory suffix = string.concat(contractName, ".sol/", contractName, ".json");
    string memory path08 = string.concat("out/", suffix);
    if (vm_.isFile(path08)) {
      return path08;
    }
    return string.concat("out-solc-0.5/", suffix);
  }
}
