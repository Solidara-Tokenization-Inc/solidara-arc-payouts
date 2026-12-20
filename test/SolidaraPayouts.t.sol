// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SolidaraRwaToken, IBalanceHook} from "../src/SolidaraRwaToken.sol";
import {SolidaraPayouts} from "../src/SolidaraPayouts.sol";

contract MockUSDC is ERC20 {
    constructor() ERC20("USDC", "USDC") {}
    function decimals() public pure override returns (uint8) { return 6; }
    function mint(address to, uint256 a) external { _mint(to, a); }
}

contract FalseUSDC is ERC20 {
    bool public fail;
    constructor() ERC20("USDC", "USDC") {}
    function decimals() public pure override returns (uint8) { return 6; }
    function mint(address to, uint256 a) external { _mint(to, a); }
    function setFail(bool f) external { fail = f; }
    function transfer(address to, uint256 v) public override returns (bool) { if (fail) return false; return super.transfer(to, v); }
}

contract SolidaraPayoutsTest is Test {
    MockUSDC usdc;
    SolidaraRwaToken tok;
    SolidaraPayouts pay;
    address issuer = makeAddr("issuer");
    address treasury = makeAddr("treasury");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");
    uint256 constant ONE = 1e18;

    function setUp() public {
        usdc = new MockUSDC();
        tok = new SolidaraRwaToken("Solidara Harbor Street", "SHS", issuer, issuer);
        pay = new SolidaraPayouts(tok, IERC20(address(usdc)), issuer, issuer);
        vm.startPrank(issuer);
        tok.setPayouts(pay);
        for (uint256 i; i < 4; ++i) tok.setVerified([alice, bob, carol, treasury][i], true);
        usdc.mint(issuer, 1_000_000e6);
        usdc.approve(address(pay), type(uint256).max);
        vm.stopPrank();
    }

    function _mint(address to, uint256 a) internal { vm.prank(issuer); tok.mint(to, a); }
    function _deposit(uint256 a) internal { vm.prank(issuer); pay.deposit(a, "round"); }

    function test_ProRataByBalanceAtDeposit() public {
        _mint(alice, 300 * ONE); _mint(bob, 100 * ONE);
        _deposit(400e6);
        assertEq(pay.claimable(alice), 300e6);
        assertEq(pay.claimable(bob), 100e6);
        vm.prank(alice); assertEq(pay.claim(), 300e6);
        assertEq(usdc.balanceOf(alice), 300e6);
        assertEq(pay.claimable(alice), 0);
    }

    function test_TransferAfterDepositKeepsEarnedShare() public {
        _mint(alice, 100 * ONE); _mint(bob, 100 * ONE);
        _deposit(200e6);
        vm.prank(alice); tok.transfer(bob, 100 * ONE);
        _deposit(200e6);
        assertEq(pay.claimable(alice), 100e6, "alice keeps round 1, nothing from round 2");
        assertEq(pay.claimable(bob), 300e6);
    }

    function test_ExcludedTreasuryEarnsNothingAndOthersGetItAll() public {
        _mint(treasury, 900 * ONE); _mint(alice, 100 * ONE);
        vm.prank(issuer); pay.setExcluded(treasury, true);
        _deposit(50e6);
        assertEq(pay.claimable(alice), 50e6);
        assertEq(pay.claimable(treasury), 0);
    }

    function test_FrozenHolderCannotClaimButShareStaysReserved() public {
        _mint(alice, 100 * ONE); _mint(bob, 100 * ONE);
        _deposit(100e6);
        vm.prank(issuer); tok.setFrozen(bob, true);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(SolidaraPayouts.HolderFrozen.selector, bob));
        pay.claim();
        assertEq(pay.claimable(bob), 50e6, "still owed");
        vm.prank(issuer); tok.setFrozen(bob, false);
        vm.prank(bob); assertEq(pay.claim(), 50e6);
    }

    function test_UnverifiedHolderCannotClaim() public {
        _mint(alice, 100 * ONE);
        _deposit(10e6);
        vm.prank(issuer); tok.setVerified(alice, false);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(SolidaraPayouts.HolderNotVerified.selector, alice));
        pay.claim();
    }

    function test_TokenRefusesUnverifiedReceiverAndFrozenSender() public {
        address eve = makeAddr("eve");
        _mint(alice, 100 * ONE);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(SolidaraRwaToken.NotVerified.selector, eve));
        tok.transfer(eve, 1);
        vm.prank(issuer); tok.setFrozen(alice, true);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(SolidaraRwaToken.Frozen.selector, alice));
        tok.transfer(bob, 1);
    }

    function test_RecoveryMovesUnpaidPayoutsToNewWallet() public {
        _mint(alice, 100 * ONE); _mint(bob, 100 * ONE);
        _deposit(100e6);
        vm.startPrank(issuer);
        tok.setVerified(carol, true); // alice lost her wallet; carol is her new one
        tok.recover(alice, carol);
        vm.stopPrank();
        assertEq(tok.balanceOf(carol), 100 * ONE);
        assertEq(pay.claimable(alice), 0);
        assertEq(pay.claimable(carol), 50e6);
        vm.prank(carol); assertEq(pay.claim(), 50e6);
    }

    function test_PushSkipsIneligibleAndPaysTheRest() public {
        _mint(alice, 100 * ONE); _mint(bob, 100 * ONE); _mint(carol, 100 * ONE);
        _deposit(300e6);
        vm.prank(issuer); tok.setFrozen(bob, true);
        address[] memory list = new address[](3);
        list[0] = alice; list[1] = bob; list[2] = carol;
        vm.prank(issuer); uint256 total = pay.push(list);
        assertEq(total, 200e6);
        assertEq(usdc.balanceOf(alice), 100e6);
        assertEq(usdc.balanceOf(bob), 0);
        assertEq(pay.claimable(bob), 100e6);
    }

    function test_OnlyTokenCanCallHookAndOnlyManagerDeposits() public {
        vm.expectRevert(SolidaraPayouts.OnlyToken.selector);
        pay.onBalanceChange(alice, 0, bob, 0, 1, IBalanceHook.Kind.Transfer);
        _mint(alice, 100 * ONE);
        vm.prank(alice);
        vm.expectRevert();
        pay.deposit(1e6, "x");
    }

    function test_DustSupplyRefused() public {
        _mint(alice, ONE / 2);
        vm.prank(issuer);
        vm.expectRevert(SolidaraPayouts.NothingEligible.selector);
        pay.deposit(1e6, "x");
    }

    function test_SetPayoutsOnlyBeforeMinting() public {
        _mint(alice, ONE);
        vm.prank(issuer);
        vm.expectRevert(bytes("set before minting"));
        tok.setPayouts(pay);
    }

    /// Random walk: mints, transfers, freezes, deposits and claims in any order. Money is never created:
    /// paid + still claimable ≤ deposited, the pool always covers what is owed, and rounding loses under 1 unit per holder per round.
    function testFuzz_ConservationRandomWalk(uint256 seed) public {
        address[3] memory hs = [alice, bob, carol];
        _mint(alice, 100 * ONE);
        for (uint256 step; step < 60; ++step) {
            seed = uint256(keccak256(abi.encode(seed, step)));
            uint256 op = seed % 6;
            address a = hs[(seed >> 8) % 3];
            address b = hs[(seed >> 16) % 3];
            uint256 amt = ((seed >> 24) % 50 + 1) * ONE;
            if (op == 0) { if (!tok.isFrozen(a)) _mint(a, amt); }
            else if (op == 1) { if (!tok.isFrozen(a) && !tok.isFrozen(b) && tok.balanceOf(a) >= amt) { vm.prank(a); tok.transfer(b, amt); } }
            else if (op == 2) { bool f = !tok.isFrozen(a); vm.prank(issuer); tok.setFrozen(a, f); }
            else if (op == 3) _deposit(((seed >> 40) % 1000 + 1) * 1e5);
            else if (op == 4) { if (!tok.isFrozen(a) && pay.claimable(a) > 0) { vm.prank(a); pay.claim(); } }
            else { if (tok.balanceOf(a) >= ONE) { vm.prank(issuer); tok.burn(a, ONE); } }
        }
        uint256 owed = pay.claimable(alice) + pay.claimable(bob) + pay.claimable(carol);
        assertLe(pay.totalPaid() + owed, pay.totalDeposited(), "never pays more than deposited");
        assertGe(pay.pool(), owed, "pool covers everything owed");
        assertLe(pay.totalDeposited() - pay.totalPaid() - owed, 3 * (pay.rounds() + 1), "rounding dust is tiny");
        assertEq(usdc.balanceOf(address(pay)), pay.pool());
    }

    function test_UnhookedModuleRefusesEveryMoneyPath() public {
        SolidaraRwaToken t2 = new SolidaraRwaToken("X", "X", issuer, issuer);
        SolidaraPayouts p2 = new SolidaraPayouts(t2, IERC20(address(usdc)), issuer, issuer);
        vm.startPrank(issuer);
        t2.setVerified(alice, true);
        t2.mint(alice, 100 * ONE); // minted without the hook: this module saw nothing
        vm.expectRevert(SolidaraPayouts.NotHooked.selector);
        p2.deposit(1e6, "x");
        vm.expectRevert(SolidaraPayouts.NotHooked.selector);
        p2.push(new address[](0));
        vm.stopPrank();
        vm.prank(alice);
        vm.expectRevert(SolidaraPayouts.NotHooked.selector);
        p2.claim();
    }

    function test_RecoveryCarriesTheFreezeAndRefusesFrozenOrSameWallet() public {
        _mint(alice, 100 * ONE); _mint(bob, 100 * ONE);
        _deposit(100e6);
        vm.startPrank(issuer);
        tok.setFrozen(alice, true);
        tok.setVerified(carol, true);
        tok.recover(alice, carol);
        assertTrue(tok.isFrozen(carol), "freeze follows the tokens");
        vm.expectRevert(SolidaraRwaToken.SameWallet.selector);
        tok.recover(bob, bob);
        tok.setFrozen(carol, true);
        vm.expectRevert(abi.encodeWithSelector(SolidaraRwaToken.Frozen.selector, carol));
        tok.recover(bob, carol);
        vm.stopPrank();
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(SolidaraPayouts.HolderFrozen.selector, carol));
        pay.claim();
        assertEq(pay.claimable(carol), 50e6, "still reserved");
    }

    function test_MintToFrozenWalletRefused() public {
        vm.startPrank(issuer);
        tok.setFrozen(alice, true);
        vm.expectRevert(abi.encodeWithSelector(SolidaraRwaToken.Frozen.selector, alice));
        tok.mint(alice, ONE);
        vm.stopPrank();
    }

    function test_OverspendGivesTheTokensOwnError() public {
        _mint(alice, ONE);
        vm.prank(alice);
        vm.expectRevert();
        tok.transfer(bob, 2 * ONE);
        assertEq(tok.balanceOf(alice), ONE);
    }

    function test_ReincludedHolderEarnsOnlyFromThen() public {
        _mint(treasury, 100 * ONE); _mint(alice, 100 * ONE);
        vm.prank(issuer); pay.setExcluded(treasury, true);
        _deposit(100e6);
        vm.prank(issuer); pay.setExcluded(treasury, false);
        _deposit(100e6);
        assertEq(pay.claimable(treasury), 50e6);
        assertEq(pay.claimable(alice), 150e6);
    }

    function test_PushRollsBackWhenUsdcTransferFails() public {
        FalseUSDC f = new FalseUSDC();
        SolidaraRwaToken t2 = new SolidaraRwaToken("X", "X", issuer, issuer);
        SolidaraPayouts p2 = new SolidaraPayouts(t2, IERC20(address(f)), issuer, issuer);
        vm.startPrank(issuer);
        t2.setPayouts(p2);
        t2.setVerified(alice, true);
        t2.mint(alice, 100 * ONE);
        f.mint(issuer, 10e6); f.approve(address(p2), type(uint256).max);
        p2.deposit(10e6, "x");
        f.setFail(true);
        address[] memory l = new address[](2); l[0] = alice; l[1] = alice;
        assertEq(p2.push(l), 0);
        vm.stopPrank();
        assertEq(p2.claimable(alice), 10e6, "share kept after a failed transfer");
        assertEq(p2.pool(), 10e6);
        assertEq(p2.totalPaid(), 0);
    }

    function testFuzz_HugeSupplyDoesNotOverflow(uint96 whole) public {
        uint256 supply = (uint256(whole) % 1e12 + 1) * ONE;
        _mint(alice, supply);
        _deposit(1_000_000e6);
        vm.prank(alice); tok.transfer(bob, supply / 2);
        assertLe(pay.claimable(alice) + pay.claimable(bob), 1_000_000e6);
    }
}
