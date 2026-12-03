// SPDX-License-Identifier: UNLICENSED
pragma solidity >=0.8.7 <0.9.0;

import "celo-foundry-8/Test.sol";
import "@celo-contracts-8/common/PriceFeedOracleAdapter.sol";
import "@celo-contracts-8/common/interfaces/adapters/IChainlinkPriceFeed.sol";
import { IProxy } from "@celo-contracts/common/interfaces/IProxy.sol";

contract MockAggregator is IChainlinkPriceFeed {
  uint8 public decimals;
  int256 public answer;
  uint256 public updatedAt;

  constructor(uint8 _decimals, int256 _answer) {
    decimals = _decimals;
    set(_answer, block.timestamp);
  }

  function set(int256 _answer, uint256 _updatedAt) public {
    answer = _answer;
    updatedAt = _updatedAt;
  }

  function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
    return (1, answer, updatedAt, updatedAt, 1);
  }
}

contract PriceFeedOracleAdapterBase is Test {
  PriceFeedOracleAdapter adapter;
  MockAggregator celoUsd;
  MockAggregator eurUsd;
  address token = address(0x1234);
  address nonOwner;

  event FeedsSet(address indexed token, PriceFeedOracleAdapter.Feed[] feeds);

  function setUp() public virtual {
    vm.warp(1_800_000_000);
    nonOwner = actor("nonOwner");
    adapter = new PriceFeedOracleAdapter(true);
    adapter.initialize();
    celoUsd = new MockAggregator(8, 6_000_000); // 0.06 USD per CELO
    eurUsd = new MockAggregator(8, 120_000_000); // 1.20 USD per EUR
  }

  function feed(
    MockAggregator aggregator,
    bool invert
  ) internal pure returns (PriceFeedOracleAdapter.Feed memory) {
    return
      PriceFeedOracleAdapter.Feed({ aggregator: address(aggregator), invert: invert, decimals: 0 });
  }

  function one(
    PriceFeedOracleAdapter.Feed memory a
  ) internal pure returns (PriceFeedOracleAdapter.Feed[] memory feeds) {
    feeds = new PriceFeedOracleAdapter.Feed[](1);
    feeds[0] = a;
  }

  function two(
    PriceFeedOracleAdapter.Feed memory a,
    PriceFeedOracleAdapter.Feed memory b
  ) internal pure returns (PriceFeedOracleAdapter.Feed[] memory feeds) {
    feeds = new PriceFeedOracleAdapter.Feed[](2);
    feeds[0] = a;
    feeds[1] = b;
  }
}

contract PriceFeedOracleAdapterTest_initialize is PriceFeedOracleAdapterBase {
  function test_ShouldSetOwnerToInitializer() public {
    assertEq(adapter.owner(), address(this));
    assertTrue(adapter.initialized());
  }

  function test_Reverts_WhenInitializedTwice() public {
    vm.expectRevert("contract already initialized");
    adapter.initialize();
  }

  function test_Reverts_WhenInitializingImplementation() public {
    PriceFeedOracleAdapter implementation = new PriceFeedOracleAdapter(false);
    vm.expectRevert("contract already initialized");
    implementation.initialize();
  }

  function test_ShouldReturnVersionNumber() public {
    (uint256 storageVersion, uint256 major, uint256 minor, uint256 patch) = adapter
      .getVersionNumber();
    assertEq(storageVersion, 1);
    assertEq(major, 1);
    assertEq(minor, 0);
    assertEq(patch, 0);
  }
}

// PriceFeedOracleAdapterProxy is a Solidity 0.5 contract built by the solc05 profile into
// out-solc-0.5, so run `FOUNDRY_PROFILE=solc05 forge build` before this test.
contract PriceFeedOracleAdapterTest_behindProxy is PriceFeedOracleAdapterBase {
  address proxyOwner;
  PriceFeedOracleAdapter implementation;
  PriceFeedOracleAdapter proxied;

  function setUp() public override {
    super.setUp();
    proxyOwner = actor("proxyOwner");
    implementation = new PriceFeedOracleAdapter(false);

    bytes memory proxyInitCode = vm.getCode(
      "out-solc-0.5/PriceFeedOracleAdapterProxy.sol/PriceFeedOracleAdapterProxy.json"
    );
    address proxyAddress;
    vm.prank(proxyOwner);
    assembly {
      proxyAddress := create(0, add(proxyInitCode, 0x20), mload(proxyInitCode))
    }
    require(proxyAddress != address(0), "proxy deployment failed");

    vm.prank(proxyOwner);
    IProxy(proxyAddress)._setAndInitializeImplementation(
      address(implementation),
      abi.encodeWithSelector(PriceFeedOracleAdapter.initialize.selector)
    );
    proxied = PriceFeedOracleAdapter(proxyAddress);
  }

  function test_ShouldInitializeThroughProxy() public {
    assertEq(IProxy(address(proxied))._getImplementation(), address(implementation));
    assertEq(proxied.owner(), proxyOwner);
    assertTrue(proxied.initialized());
  }

  function test_Reverts_WhenInitializedAgainThroughProxy() public {
    vm.expectRevert("contract already initialized");
    proxied.initialize();
  }

  function test_ShouldKeepFeedsInProxyStorage() public {
    vm.prank(proxyOwner);
    proxied.setFeeds(token, one(feed(celoUsd, false)));

    (uint256 numerator, uint256 denominator) = proxied.getExchangeRate(token);
    assertEq(numerator, 0.06e24);
    assertEq(denominator, 1e24);
    assertEq(implementation.getFeeds(token).length, 0);
  }

  function test_ShouldKeepStateAcrossUpgrade() public {
    vm.prank(proxyOwner);
    proxied.setFeeds(token, one(feed(celoUsd, false)));

    PriceFeedOracleAdapter newImplementation = new PriceFeedOracleAdapter(false);
    vm.prank(proxyOwner);
    (bool success, ) = address(proxied).call(
      abi.encodeWithSignature("_setImplementation(address)", address(newImplementation))
    );
    assertTrue(success);
    assertEq(IProxy(address(proxied))._getImplementation(), address(newImplementation));

    assertEq(proxied.owner(), proxyOwner);
    assertEq(proxied.getFeeds(token).length, 1);
    (uint256 numerator, ) = proxied.getExchangeRate(token);
    assertEq(numerator, 0.06e24);
  }
}

contract PriceFeedOracleAdapterTest_setFeeds is PriceFeedOracleAdapterBase {
  function test_ShouldStoreFeeds() public {
    adapter.setFeeds(token, two(feed(celoUsd, false), feed(eurUsd, true)));

    PriceFeedOracleAdapter.Feed[] memory stored = adapter.getFeeds(token);
    assertEq(stored.length, 2);
    assertEq(stored[0].aggregator, address(celoUsd));
    assertEq(stored[0].invert, false);
    assertEq(stored[1].aggregator, address(eurUsd));
    assertEq(stored[1].invert, true);
  }

  function test_ShouldStoreAggregatorDecimals_IgnoringPassedValue() public {
    PriceFeedOracleAdapter.Feed[] memory feeds = one(feed(celoUsd, false));
    feeds[0].decimals = 30;
    adapter.setFeeds(token, feeds);

    assertEq(adapter.getFeeds(token)[0].decimals, 8);
    (uint256 numerator, ) = adapter.getExchangeRate(token);
    assertEq(numerator, 0.06e24);
  }

  function test_ShouldEmitFeedsSet() public {
    PriceFeedOracleAdapter.Feed[] memory feeds = one(feed(celoUsd, false));
    PriceFeedOracleAdapter.Feed[] memory stored = one(feed(celoUsd, false));
    stored[0].decimals = 8;
    vm.expectEmit(true, true, true, true);
    emit FeedsSet(token, stored);
    adapter.setFeeds(token, feeds);
  }

  function test_ShouldReplaceExistingFeeds() public {
    adapter.setFeeds(token, two(feed(celoUsd, false), feed(eurUsd, true)));
    adapter.setFeeds(token, one(feed(celoUsd, false)));

    assertEq(adapter.getFeeds(token).length, 1);
  }

  function test_ShouldRemoveToken_WhenFeedsEmpty() public {
    adapter.setFeeds(token, one(feed(celoUsd, false)));
    adapter.setFeeds(token, new PriceFeedOracleAdapter.Feed[](0));

    assertEq(adapter.getFeeds(token).length, 0);
    vm.expectRevert(
      abi.encodeWithSelector(PriceFeedOracleAdapter.TokenNotConfigured.selector, token)
    );
    adapter.getExchangeRate(token);
  }

  function test_Reverts_WhenCalledByNonOwner() public {
    vm.prank(nonOwner);
    vm.expectRevert("Ownable: caller is not the owner");
    adapter.setFeeds(token, one(feed(celoUsd, false)));
  }

  function test_Reverts_WhenTooManyFeeds() public {
    PriceFeedOracleAdapter.Feed[] memory feeds = new PriceFeedOracleAdapter.Feed[](5);
    for (uint256 i = 0; i < feeds.length; i++) {
      feeds[i] = feed(celoUsd, false);
    }
    vm.expectRevert(PriceFeedOracleAdapter.TooManyFeeds.selector);
    adapter.setFeeds(token, feeds);
  }

  function test_Reverts_WhenAggregatorIsZero() public {
    PriceFeedOracleAdapter.Feed[] memory feeds = one(feed(celoUsd, false));
    feeds[0].aggregator = address(0);
    vm.expectRevert(PriceFeedOracleAdapter.ZeroAggregator.selector);
    adapter.setFeeds(token, feeds);
  }

  function test_Reverts_WhenFeedDoesNotYieldRate() public {
    celoUsd.set(0, block.timestamp);
    vm.expectRevert(PriceFeedOracleAdapter.ZeroRate.selector);
    adapter.setFeeds(token, one(feed(celoUsd, false)));
  }

  function test_Reverts_WhenAggregatorIsNotAContract() public {
    PriceFeedOracleAdapter.Feed[] memory feeds = one(feed(celoUsd, false));
    feeds[0].aggregator = address(0xdead);
    vm.expectRevert();
    adapter.setFeeds(token, feeds);
  }
}

contract PriceFeedOracleAdapterTest_getExchangeRate is PriceFeedOracleAdapterBase {
  function test_ShouldReturnTokenPerCelo_WhenSingleFeed() public {
    adapter.setFeeds(token, one(feed(celoUsd, false)));

    (uint256 numerator, uint256 denominator) = adapter.getExchangeRate(token);
    assertEq(numerator, 0.06e24);
    assertEq(denominator, 1e24);
  }

  function test_ShouldNotCallDecimals_WhenReadingRate() public {
    adapter.setFeeds(token, one(feed(celoUsd, false)));
    vm.mockCallRevert(address(celoUsd), abi.encodeWithSignature("decimals()"), "");

    (uint256 numerator, ) = adapter.getExchangeRate(token);
    assertEq(numerator, 0.06e24);
  }

  function test_ShouldComposeInvertedFeed() public {
    // 0.06 USD per CELO / 1.20 USD per EUR = 0.05 EUR per CELO
    adapter.setFeeds(token, two(feed(celoUsd, false), feed(eurUsd, true)));

    (uint256 numerator, uint256 denominator) = adapter.getExchangeRate(token);
    assertEq(numerator, 0.05e24);
    assertEq(denominator, 1e24);
  }

  function test_ShouldHandleFeedsWithDifferentDecimals() public {
    MockAggregator usdJpy = new MockAggregator(18, 150e18); // 150 JPY per USD
    adapter.setFeeds(token, two(feed(celoUsd, false), feed(usdJpy, false)));

    (uint256 numerator, uint256 denominator) = adapter.getExchangeRate(token);
    assertEq(numerator, 9e24);
    assertEq(denominator, 1e24);
  }

  function test_ShouldServeLatestPrice_WhenFeedStoppedUpdating() public {
    adapter.setFeeds(token, one(feed(celoUsd, false)));
    vm.warp(block.timestamp + 365 days);

    (uint256 numerator, ) = adapter.getExchangeRate(token);
    assertEq(numerator, 0.06e24);
  }

  function test_ShouldComposeMaxFeeds() public {
    // 0.06 * 1.2 / 1.2 * 1.2 = 0.072
    PriceFeedOracleAdapter.Feed[] memory feeds = new PriceFeedOracleAdapter.Feed[](4);
    feeds[0] = feed(celoUsd, false);
    feeds[1] = feed(eurUsd, false);
    feeds[2] = feed(eurUsd, true);
    feeds[3] = feed(eurUsd, false);
    adapter.setFeeds(token, feeds);

    (uint256 numerator, ) = adapter.getExchangeRate(token);
    assertEq(numerator, 0.072e24);
  }

  function test_ShouldNotOverflow_WhenManyHighDecimalFeeds() public {
    MockAggregator half = new MockAggregator(18, 0.5e18);
    PriceFeedOracleAdapter.Feed[] memory feeds = new PriceFeedOracleAdapter.Feed[](4);
    for (uint256 i = 0; i < feeds.length; i++) {
      feeds[i] = feed(half, false);
    }
    adapter.setFeeds(token, feeds);

    (uint256 numerator, ) = adapter.getExchangeRate(token);
    assertEq(numerator, 0.0625e24);
  }

  function test_Reverts_WhenTokenNotConfigured() public {
    vm.expectRevert(
      abi.encodeWithSelector(PriceFeedOracleAdapter.TokenNotConfigured.selector, token)
    );
    adapter.getExchangeRate(token);
  }

  function test_ShouldReturnZeroRate_WhenPriceIsNegative() public {
    adapter.setFeeds(token, one(feed(celoUsd, false)));
    celoUsd.set(-1, block.timestamp);

    (uint256 numerator, uint256 denominator) = adapter.getExchangeRate(token);
    assertEq(numerator, 0);
    assertEq(denominator, 1e24);
  }

  function test_ShouldReturnZeroRate_WhenInvertedPriceIsZero() public {
    adapter.setFeeds(token, two(feed(celoUsd, false), feed(eurUsd, true)));
    eurUsd.set(0, block.timestamp);

    (uint256 numerator, uint256 denominator) = adapter.getExchangeRate(token);
    assertEq(numerator, 0);
    assertEq(denominator, 1e24);
  }

  function test_ShouldReturnZeroRate_WhenRateRoundsToZero() public {
    MockAggregator huge = new MockAggregator(0, 1);
    adapter.setFeeds(token, two(feed(celoUsd, false), feed(huge, true)));
    celoUsd.set(1, block.timestamp);
    huge.set(1e30, block.timestamp);

    (uint256 numerator, uint256 denominator) = adapter.getExchangeRate(token);
    assertEq(numerator, 0);
    assertEq(denominator, 1e24);
  }

  function test_Reverts_WhenSettingFeedsThatRoundToZero() public {
    MockAggregator huge = new MockAggregator(0, 1e30);
    celoUsd.set(1, block.timestamp);

    vm.expectRevert(PriceFeedOracleAdapter.ZeroRate.selector);
    adapter.setFeeds(token, two(feed(celoUsd, false), feed(huge, true)));
  }

  function testFuzz_ShouldMatchDirectDivision(uint64 celoPrice, uint64 quotePrice) public {
    vm.assume(celoPrice > 0 && quotePrice > 0);
    celoUsd.set(int256(uint256(celoPrice)), block.timestamp);
    eurUsd.set(int256(uint256(quotePrice)), block.timestamp);
    uint256 expected = (uint256(celoPrice) * 1e24) / uint256(quotePrice);
    vm.assume(expected > 0);

    adapter.setFeeds(token, two(feed(celoUsd, false), feed(eurUsd, true)));
    (uint256 numerator, uint256 denominator) = adapter.getExchangeRate(token);
    assertEq(numerator, expected);
    assertEq(denominator, 1e24);
  }
}
