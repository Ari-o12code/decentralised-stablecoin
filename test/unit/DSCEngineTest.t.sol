// SPDX-License-Identifier: MIT
pragma solidity ^0.8.18;

import {Test} from "forge-std/Test.sol";
import {DeployDSC} from "../../script/DeployDSC.s.sol";
import {DSCEngine} from "../../src/DSCEngine.sol";
import {DecentralizedStableCoin} from "../../src/DecentralizedStableCoin.sol";
import {HelperConfig} from "../../script/HelperConfig.s.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/ERC20Mock.sol";
import {MockV3Aggregator} from "../mocks/MockV3Aggregator.sol";
import {OracleLib} from "../../src/libraries/OracleLib.sol";

contract DSCEngineTest is Test {
    DeployDSC deployer;
    DSCEngine dscEngine;
    DecentralizedStableCoin dsc;
    HelperConfig config;
    address ethUsdPriceFeed;
    address btcUsdPriceFeed;
    address weth;

    address public USER = makeAddr("user");
    address public LIQUIDATOR = makeAddr("liquidator");
    uint256 public constant AMOUNT_COLLATERAL = 10 ether;
    uint256 public constant STARTING_ERC20_BALANCE = 10 ether;
    uint256 public constant LIQUIDATOR_COLLATERAL = 100 ether;

    // With 10 ETH at $2000 = $20,000 collateral. Adjusted at 50% = $10,000.
    // $100 DSC minted gives a health factor of 100e18 — well within threshold.
    uint256 public constant AMOUNT_DSC_TO_MINT = 100e18;

    // $18/ETH: 10 ETH = $180 collateral, adjusted = $90.
    // Health factor = $90 / $100 = 0.9 — below MIN_HEALTH_FACTOR, making USER liquidatable.
    int256 public constant CRASHED_ETH_PRICE = 18e8;

    // OracleLib reverts after 3 hours of no update. This warps past that window.
    uint256 public constant STALE_PRICE_DELAY = 3 hours + 1 seconds;

    function setUp() public {
        deployer = new DeployDSC();
        (dsc, dscEngine, config) = deployer.run();
        (ethUsdPriceFeed, btcUsdPriceFeed, weth,,) = config.activeNetworkConfig();

        ERC20Mock(weth).mint(USER, STARTING_ERC20_BALANCE);
        ERC20Mock(weth).mint(LIQUIDATOR, LIQUIDATOR_COLLATERAL);
    }

    ////////////////////////
    // Constructor Tests ///
    ////////////////////////
    address[] public tokenAddresses;
    address[] public priceFeedAddresses;

    function testRevertsIfTokenLengthDoesNotMatchPriceFeedLength() public {
        tokenAddresses.push(weth);
        priceFeedAddresses.push(ethUsdPriceFeed);
        priceFeedAddresses.push(btcUsdPriceFeed);

        vm.expectRevert(DSCEngine.DSCEngine__TokenAddressAndPriceFeedAddressMustBeSameLength.selector);
        new DSCEngine(tokenAddresses, priceFeedAddresses, address(dsc));
    }

    ///////////////////////
    // Price Feed Tests ///
    ///////////////////////

    function testGetUsdValue() public {
        uint256 ethAmount = 15e18;
        uint256 expectedUsdValue = 30000e18;
        uint256 actualUsdValue = dscEngine.getUsdValue(weth, ethAmount);

        assertEq(expectedUsdValue, actualUsdValue);
    }

    function testGetTokenAmountFromUsd() public {
        uint256 usdAmount = 30000e18;
        uint256 expectedWethAmount = 15e18;
        uint256 actualWethAmount = dscEngine.getTokenAmountFromUsd(weth, usdAmount);

        assertEq(expectedWethAmount, actualWethAmount);
    }

    ///////////////////////
    // OracleLib Tests  ///
    ///////////////////////

    function testRevertsOnStalePriceWhenGettingUsdValue() public {
        // Warp past the 3-hour staleness window without updating the feed.
        // staleCheckLatestRoundData should revert with OracleLib__StalePrice.
        vm.warp(block.timestamp + STALE_PRICE_DELAY);
        vm.roll(block.number + 1);

        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        dscEngine.getUsdValue(weth, AMOUNT_COLLATERAL);
    }

    function testRevertsOnStalePriceWhenGettingTokenAmountFromUsd() public {
        vm.warp(block.timestamp + STALE_PRICE_DELAY);
        vm.roll(block.number + 1);

        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        dscEngine.getTokenAmountFromUsd(weth, 100e18);
    }

    function testRevertsOnStalePriceWhenMintingDsc() public depositedCollateral {
        // Collateral is deposited while price is fresh.
        // Once the feed goes stale, minting should revert because
        // mintDsc calls _revertIfHealthFactorIsBroken, which calls getUsdValue.
        vm.warp(block.timestamp + STALE_PRICE_DELAY);
        vm.roll(block.number + 1);

        vm.startPrank(USER);
        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        dscEngine.mintDsc(AMOUNT_DSC_TO_MINT);
        vm.stopPrank();
    }

    function testPriceIsValidAfterFeedUpdate() public {
        // Warp into stale territory, then update the feed.
        // The contract should accept the fresh price and not revert.
        vm.warp(block.timestamp + STALE_PRICE_DELAY);
        vm.roll(block.number + 1);

        MockV3Aggregator(ethUsdPriceFeed).updateAnswer(2000e8);

        // Should not revert after the feed is refreshed.
        uint256 usdValue = dscEngine.getUsdValue(weth, 1 ether);
        assertEq(usdValue, 2000e18);
    }

    //////////////////////////////
    // depositCollateral Tests ///
    //////////////////////////////

    function testRevertsIfCollateralZero() public {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dscEngine), AMOUNT_COLLATERAL);

        vm.expectRevert(DSCEngine.DSCEngine__MustBeAboveZero.selector);
        dscEngine.depositCollateral(weth, 0);
        vm.stopPrank();
    }

    function testRevertsWithUnapprovedCollateral() public {
        ERC20Mock ranToken = new ERC20Mock("RAN", "RAN", USER, AMOUNT_COLLATERAL);
        vm.startPrank(USER);

        vm.expectRevert(DSCEngine.DSCEngine__NotAllowedToken.selector);
        dscEngine.depositCollateral(address(ranToken), AMOUNT_COLLATERAL);
        vm.stopPrank();
    }

    modifier depositedCollateral() {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dscEngine), AMOUNT_COLLATERAL);
        dscEngine.depositCollateral(weth, AMOUNT_COLLATERAL);
        vm.stopPrank();
        _;
    }

    modifier depositedCollateralAndMintedDsc() {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dscEngine), AMOUNT_COLLATERAL);
        dscEngine.depositCollateralAndMintDsc(weth, AMOUNT_COLLATERAL, AMOUNT_DSC_TO_MINT);
        vm.stopPrank();
        _;
    }

    // Arms LIQUIDATOR with collateral and DSC, and crashes the ETH price so USER is liquidatable.
    modifier liquidationSetUp() {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dscEngine), AMOUNT_COLLATERAL);
        dscEngine.depositCollateralAndMintDsc(weth, AMOUNT_COLLATERAL, AMOUNT_DSC_TO_MINT);
        vm.stopPrank();

        MockV3Aggregator(ethUsdPriceFeed).updateAnswer(CRASHED_ETH_PRICE);

        vm.startPrank(LIQUIDATOR);
        ERC20Mock(weth).approve(address(dscEngine), LIQUIDATOR_COLLATERAL);
        dscEngine.depositCollateralAndMintDsc(weth, LIQUIDATOR_COLLATERAL, AMOUNT_DSC_TO_MINT);
        dsc.approve(address(dscEngine), AMOUNT_DSC_TO_MINT);
        vm.stopPrank();
        _;
    }

    function testCanDepositCollateralAndGetAccountInfo() public depositedCollateral {
        (uint256 totalDscMinted, uint256 collateralValueInUsd) = dscEngine.getAccountInformation(USER);
        uint256 expectedTotalDscMinted = 0;
        uint256 expectedDepositAmount = dscEngine.getTokenAmountFromUsd(weth, collateralValueInUsd);

        assertEq(totalDscMinted, expectedTotalDscMinted);
        assertEq(AMOUNT_COLLATERAL, expectedDepositAmount);
    }

    ////////////////////////////////////
    // calculateHealthFactor Tests  ////
    ////////////////////////////////////

    function testCalculateHealthFactorReturnsMaxWhenNoDscMinted() public {
        uint256 healthFactor = dscEngine.calculateHealthFactor(0, 1000e18);
        assertEq(healthFactor, type(uint256).max);
    }

    function testCalculateHealthFactorReturnsMaxWithZeroCollateralAndZeroDebt() public {
        uint256 healthFactor = dscEngine.calculateHealthFactor(0, 0);
        assertEq(healthFactor, type(uint256).max);
    }

    function testCalculateHealthFactorIsCorrectAtExactThreshold() public {
        // $20,000 collateral, $10,000 DSC. Adjusted = $10,000. HF = exactly 1e18.
        uint256 healthFactor = dscEngine.calculateHealthFactor(10000e18, 20000e18);
        assertEq(healthFactor, 1e18);
    }

    function testCalculateHealthFactorIsAboveOneWhenOvercollateralized() public {
        // $20,000 collateral, $100 DSC. Adjusted = $10,000. HF = 100e18.
        uint256 healthFactor = dscEngine.calculateHealthFactor(100e18, 20000e18);
        assertEq(healthFactor, 100e18);
    }

    function testCalculateHealthFactorIsBelowOneWhenUndercollateralized() public {
        // $180 collateral, $100 DSC. Adjusted = $90. HF = 0.9e18.
        uint256 healthFactor = dscEngine.calculateHealthFactor(100e18, 180e18);
        assertLt(healthFactor, 1e18);
    }

    function testCalculateHealthFactorMatchesGetHealthFactor() public depositedCollateralAndMintedDsc {
        (uint256 totalDscMinted, uint256 collateralValueInUsd) = dscEngine.getAccountInformation(USER);

        uint256 fromPureFormula = dscEngine.calculateHealthFactor(totalDscMinted, collateralValueInUsd);
        uint256 fromStatefulGetter = dscEngine.getHealthFactor(USER);

        assertEq(fromPureFormula, fromStatefulGetter);
    }

    //////////////////////
    // mintDsc Tests  ////
    //////////////////////

    function testRevertsIfMintAmountIsZero() public depositedCollateral {
        vm.startPrank(USER);
        vm.expectRevert(DSCEngine.DSCEngine__MustBeAboveZero.selector);
        dscEngine.mintDsc(0);
        vm.stopPrank();
    }

    function testRevertsIfMintBreaksHealthFactor() public depositedCollateral {
        uint256 amountThatBreaksHF = 10001e18;
        uint256 collateralValue = dscEngine.getAccountCollateralValue(USER);
        uint256 expectedHealthFactor = dscEngine.calculateHealthFactor(amountThatBreaksHF, collateralValue);

        vm.startPrank(USER);
        vm.expectRevert(abi.encodeWithSelector(DSCEngine.DSCEngine__BreaksHealthFactor.selector, expectedHealthFactor));
        dscEngine.mintDsc(amountThatBreaksHF);
        vm.stopPrank();
    }

    function testCanMintDsc() public depositedCollateral {
        vm.startPrank(USER);
        dscEngine.mintDsc(AMOUNT_DSC_TO_MINT);
        vm.stopPrank();

        (uint256 totalDscMinted,) = dscEngine.getAccountInformation(USER);
        assertEq(totalDscMinted, AMOUNT_DSC_TO_MINT);
    }

    function testMintDscUpdatesDscBalance() public depositedCollateralAndMintedDsc {
        uint256 userDscBalance = dsc.balanceOf(USER);
        assertEq(userDscBalance, AMOUNT_DSC_TO_MINT);
    }

    ////////////////////////////////
    // redeemCollateral Tests  /////
    ////////////////////////////////

    function testRevertsIfRedeemAmountIsZero() public depositedCollateral {
        vm.startPrank(USER);
        vm.expectRevert(DSCEngine.DSCEngine__MustBeAboveZero.selector);
        dscEngine.redeemCollateral(weth, 0);
        vm.stopPrank();
    }

    function testRevertsIfRedeemBreaksHealthFactor() public depositedCollateralAndMintedDsc {
        uint256 expectedHealthFactor = 0;

        vm.startPrank(USER);
        vm.expectRevert(abi.encodeWithSelector(DSCEngine.DSCEngine__BreaksHealthFactor.selector, expectedHealthFactor));
        dscEngine.redeemCollateral(weth, AMOUNT_COLLATERAL);
        vm.stopPrank();
    }

    function testRedeemCollateralTransfersTokensBack() public depositedCollateral {
        uint256 startingBalance = ERC20Mock(weth).balanceOf(USER);

        vm.startPrank(USER);
        dscEngine.redeemCollateral(weth, AMOUNT_COLLATERAL);
        vm.stopPrank();

        uint256 endingBalance = ERC20Mock(weth).balanceOf(USER);
        assertEq(endingBalance, startingBalance + AMOUNT_COLLATERAL);
    }

    function testRedeemCollateralEmitsEvent() public depositedCollateral {
        vm.startPrank(USER);
        vm.expectEmit(true, true, true, true, address(dscEngine));
        emit DSCEngine.CollateralRedeemed(USER, USER, weth, AMOUNT_COLLATERAL);
        dscEngine.redeemCollateral(weth, AMOUNT_COLLATERAL);
        vm.stopPrank();
    }

    function testRedeemCollateralUpdatesCollateralBalance() public depositedCollateral {
        vm.startPrank(USER);
        dscEngine.redeemCollateral(weth, AMOUNT_COLLATERAL);
        vm.stopPrank();

        // Uses getCollateralBalanceOfUser for a direct token-level assertion
        // rather than going through the USD conversion in getAccountInformation.
        uint256 remainingCollateral = dscEngine.getCollateralBalanceOfUser(USER, weth);
        assertEq(remainingCollateral, 0);
    }

    function testCanRedeemCollateral() public depositedCollateral {
        vm.startPrank(USER);
        dscEngine.redeemCollateral(weth, AMOUNT_COLLATERAL);
        vm.stopPrank();
    }

    ////////////////////////////////////////
    // redeemCollateralForDsc Tests  ///////
    ////////////////////////////////////////

    function testCanRedeemCollateralForDsc() public depositedCollateralAndMintedDsc {
        vm.startPrank(USER);
        dsc.approve(address(dscEngine), AMOUNT_DSC_TO_MINT);
        dscEngine.redeemCollateralForDsc(weth, AMOUNT_COLLATERAL, AMOUNT_DSC_TO_MINT);
        vm.stopPrank();

        (uint256 totalDscMinted,) = dscEngine.getAccountInformation(USER);
        assertEq(totalDscMinted, 0);
    }

    function testRedeemCollateralForDscBurnsDscAndReturnsCollateral() public depositedCollateralAndMintedDsc {
        uint256 startingWethBalance = ERC20Mock(weth).balanceOf(USER);

        vm.startPrank(USER);
        dsc.approve(address(dscEngine), AMOUNT_DSC_TO_MINT);
        dscEngine.redeemCollateralForDsc(weth, AMOUNT_COLLATERAL, AMOUNT_DSC_TO_MINT);
        vm.stopPrank();

        assertEq(dsc.balanceOf(USER), 0);
        assertEq(ERC20Mock(weth).balanceOf(USER), startingWethBalance + AMOUNT_COLLATERAL);
    }

    function testRevertsRedeemCollateralForDscIfCollateralAmountIsZero() public depositedCollateralAndMintedDsc {
        vm.startPrank(USER);
        dsc.approve(address(dscEngine), AMOUNT_DSC_TO_MINT);

        vm.expectRevert(DSCEngine.DSCEngine__MustBeAboveZero.selector);
        dscEngine.redeemCollateralForDsc(weth, 0, AMOUNT_DSC_TO_MINT);
        vm.stopPrank();
    }

    function testRevertsRedeemCollateralForDscIfBurnAmountIsZero() public depositedCollateralAndMintedDsc {
        vm.startPrank(USER);
        dsc.approve(address(dscEngine), AMOUNT_DSC_TO_MINT);

        vm.expectRevert(DSCEngine.DSCEngine__MustBeAboveZero.selector);
        dscEngine.redeemCollateralForDsc(weth, AMOUNT_COLLATERAL, 0);
        vm.stopPrank();
    }

    ////////////////////////
    // burnDsc Tests  //////
    ////////////////////////

    function testRevertsIfBurnAmountIsZero() public depositedCollateralAndMintedDsc {
        vm.startPrank(USER);
        vm.expectRevert(DSCEngine.DSCEngine__MustBeAboveZero.selector);
        dscEngine.burnDsc(0);
        vm.stopPrank();
    }

    function testCanBurnDsc() public depositedCollateralAndMintedDsc {
        vm.startPrank(USER);
        dsc.approve(address(dscEngine), AMOUNT_DSC_TO_MINT);
        dscEngine.burnDsc(AMOUNT_DSC_TO_MINT);
        vm.stopPrank();

        (uint256 totalDscMinted,) = dscEngine.getAccountInformation(USER);
        assertEq(totalDscMinted, 0);
    }

    function testBurnDscReducesUserDscBalance() public depositedCollateralAndMintedDsc {
        vm.startPrank(USER);
        dsc.approve(address(dscEngine), AMOUNT_DSC_TO_MINT);
        dscEngine.burnDsc(AMOUNT_DSC_TO_MINT);
        vm.stopPrank();

        assertEq(dsc.balanceOf(USER), 0);
    }

    function testCanBurnPartialDsc() public depositedCollateralAndMintedDsc {
        uint256 burnAmount = AMOUNT_DSC_TO_MINT / 2;

        vm.startPrank(USER);
        dsc.approve(address(dscEngine), burnAmount);
        dscEngine.burnDsc(burnAmount);
        vm.stopPrank();

        (uint256 totalDscMinted,) = dscEngine.getAccountInformation(USER);
        assertEq(totalDscMinted, AMOUNT_DSC_TO_MINT - burnAmount);
    }

    //////////////////////////
    // getHealthFactor Tests //
    //////////////////////////

    function testGetHealthFactorReturnsMaxWhenNoDscMinted() public depositedCollateral {
        uint256 healthFactor = dscEngine.getHealthFactor(USER);
        assertEq(healthFactor, type(uint256).max);
    }

    function testGetHealthFactorReturnsCorrectValue() public depositedCollateralAndMintedDsc {
        // 10 ETH * $2000 = $20,000. Adjusted = $10,000. $100 DSC. HF = 100e18.
        uint256 actualHealthFactor = dscEngine.getHealthFactor(USER);
        assertEq(actualHealthFactor, 100e18);
    }

    function testHealthFactorDropsBelowOneWhenUndercollateralized() public depositedCollateralAndMintedDsc {
        MockV3Aggregator(ethUsdPriceFeed).updateAnswer(CRASHED_ETH_PRICE);

        uint256 healthFactor = dscEngine.getHealthFactor(USER);
        assertLt(healthFactor, 1e18);
    }

    ///////////////////////////
    // Getter Function Tests ///
    ///////////////////////////

    function testGetCollateralBalanceOfUser() public depositedCollateral {
        uint256 balance = dscEngine.getCollateralBalanceOfUser(USER, weth);
        assertEq(balance, AMOUNT_COLLATERAL);
    }

    function testGetCollateralBalanceOfUserIsZeroBeforeDeposit() public {
        uint256 balance = dscEngine.getCollateralBalanceOfUser(USER, weth);
        assertEq(balance, 0);
    }

    function testGetCollateralTokensReturnsWeth() public {
        address[] memory tokens = dscEngine.getCollateralTokens();
        // weth is the first token registered in HelperConfig for the local network
        assertEq(tokens[0], weth);
    }

    function testGetCollateralTokenPriceFeed() public {
        address priceFeed = dscEngine.getCollateralTokenPriceFeed(weth);
        assertEq(priceFeed, ethUsdPriceFeed);
    }

    function testGetDscReturnsCorrectAddress() public {
        address dscAddress = dscEngine.getDsc();
        assertEq(dscAddress, address(dsc));
    }

    function testGetPrecision() public {
        assertEq(dscEngine.getPrecision(), 1e18);
    }

    function testGetAdditionalFeedPrecision() public {
        assertEq(dscEngine.getAdditionalFeedPrecision(), 1e10);
    }

    function testGetLiquidationThreshold() public {
        assertEq(dscEngine.getLiquidationThreshold(), 50);
    }

    function testGetLiquidationBonus() public {
        assertEq(dscEngine.getLiquidationBonus(), 10);
    }

    function testGetLiquidationPrecision() public {
        assertEq(dscEngine.getLiquidationPrecision(), 100);
    }

    function testGetMinHealthFactor() public {
        assertEq(dscEngine.getMinHealthFactor(), 1e18);
    }

    ////////////////////////
    // liquidate Tests  ////
    ////////////////////////

    function testRevertsIfDebtToCoverIsZero() public depositedCollateralAndMintedDsc {
        vm.startPrank(LIQUIDATOR);
        vm.expectRevert(DSCEngine.DSCEngine__MustBeAboveZero.selector);
        dscEngine.liquidate(weth, USER, 0);
        vm.stopPrank();
    }

    function testRevertsLiquidateIfHealthFactorIsOk() public depositedCollateralAndMintedDsc {
        vm.startPrank(LIQUIDATOR);
        vm.expectRevert(DSCEngine.DSCEngine__HealthFactorOk.selector);
        dscEngine.liquidate(weth, USER, AMOUNT_DSC_TO_MINT);
        vm.stopPrank();
    }

    function testLiquidationClearsUserDebt() public liquidationSetUp {
        vm.startPrank(LIQUIDATOR);
        dscEngine.liquidate(weth, USER, AMOUNT_DSC_TO_MINT);
        vm.stopPrank();

        (uint256 totalDscMinted,) = dscEngine.getAccountInformation(USER);
        assertEq(totalDscMinted, 0);
    }

    function testLiquidationReducesUserCollateralBalance() public liquidationSetUp {
        uint256 collateralBefore = dscEngine.getCollateralBalanceOfUser(USER, weth);

        vm.startPrank(LIQUIDATOR);
        dscEngine.liquidate(weth, USER, AMOUNT_DSC_TO_MINT);
        vm.stopPrank();

        uint256 collateralAfter = dscEngine.getCollateralBalanceOfUser(USER, weth);
        assertLt(collateralAfter, collateralBefore);
    }

    function testLiquidatorReceivesBonusCollateral() public liquidationSetUp {
        uint256 liquidatorStartingWethBalance = ERC20Mock(weth).balanceOf(LIQUIDATOR);

        vm.startPrank(LIQUIDATOR);
        dscEngine.liquidate(weth, USER, AMOUNT_DSC_TO_MINT);
        vm.stopPrank();

        uint256 tokenAmountFromDebt = dscEngine.getTokenAmountFromUsd(weth, AMOUNT_DSC_TO_MINT);
        uint256 expectedBonus = tokenAmountFromDebt / 10;
        uint256 expectedTotalReceived = tokenAmountFromDebt + expectedBonus;

        uint256 liquidatorEndingWethBalance = ERC20Mock(weth).balanceOf(LIQUIDATOR);
        assertEq(liquidatorEndingWethBalance, liquidatorStartingWethBalance + expectedTotalReceived);
    }

    function testLiquidationImprovesUserHealthFactor() public liquidationSetUp {
        uint256 healthFactorBefore = dscEngine.getHealthFactor(USER);

        vm.startPrank(LIQUIDATOR);
        dscEngine.liquidate(weth, USER, AMOUNT_DSC_TO_MINT);
        vm.stopPrank();

        uint256 healthFactorAfter = dscEngine.getHealthFactor(USER);
        assertGt(healthFactorAfter, healthFactorBefore);
    }
}
