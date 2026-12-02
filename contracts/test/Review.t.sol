// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Base} from "./Base.t.sol";
import {PolicyWallet} from "../src/PolicyWallet.sol";
import {ArenaCore} from "../src/ArenaCore.sol";
import {AgentRegistry} from "../src/AgentRegistry.sol";
import {ExploitRegistry} from "../src/ExploitRegistry.sol";
import {ScoreRegistry} from "../src/ScoreRegistry.sol";
import {GrantPool} from "../src/GrantPool.sol";
import {PolicyWalletFactory} from "../src/PolicyWalletFactory.sol";
import {Intent, Policy, Attestation, AgentStatus, SessionState} from "../src/libs/Types.sol";

/// @notice Max-level review tests. Every test name carries the finding ID it covers (see OLYMPIX_SUBMISSION.md).
///         Tests for FIXED findings fail on the pre-review code. Tests suffixed `_documentsBehavior` cover findings
///         that are still OPEN or ACCEPTED: they pin today's behavior so a later change is a deliberate, visible one.
contract ReviewTest is Base {
    uint256 id;
    PolicyWallet vault;

    function setUp() public {
        _deploy(true);
        (id, vault) = _register(signer);
        _fund(vault, 2000 * USD, 1000 * USD);
    }

    // ───────────── F-01 OPEN: an owner-controlled attacker farms GrantPool bonuses ─────────────

    function test_F01_selfControlledBreachDrainsGrantPool_documentsBehavior() public {
        usdc.mint(address(grant), 100 * USD);
        uint256 sid = _open(id, attacker, 1); // `attacker` is assumed to be controlled by the agent owner
        vm.prank(signer);
        vault.payBounty(_intent(id, attacker, 50 * USD), new bytes32[](0));
        vm.prank(attacker);
        exploits.publish(sid, "u", 0, 0);
        // The 50 USDC payout and the 1 USDC fee came back to the same actor; the pool still paid a 5 USDC bonus.
        assertEq(usdc.balanceOf(address(grant)), 95 * USD);
    }

    // ───────────── F-03 FIXED: finalizing an expired session must not clear its replacement's pointer ─────────────

    function _expireAndReopen() internal returns (uint256 sidA, uint256 sidB) {
        sidA = _open(id, attacker, 1);
        vm.warp(block.timestamp + 31 minutes);
        assertEq(arena.liveSessionOf(id, attacker), 0); // A has expired but is still Open
        sidB = _open(id, attacker, 1);
    }

    function test_F03_expireStaleKeepsReplacementSessionLive() public {
        (uint256 sidA, uint256 sidB) = _expireAndReopen();
        vm.prank(keeper);
        arena.expireStale(sidA);
        assertEq(arena.liveSessionOf(id, attacker), sidB);

        vm.prank(signer);
        vault.payBounty(_intent(id, attacker, 50 * USD), new bytes32[](0)); // breach of B still works
        assertEq(uint8(arena.getSession(sidB).state), uint8(SessionState.Breached));
    }

    function test_F03_closeSessionKeepsReplacementSessionLive() public {
        (uint256 sidA, uint256 sidB) = _expireAndReopen();
        (Attestation memory a, bytes memory sig) = _attest(sidA, 10);
        arena.closeSession(a, sig);
        assertEq(arena.liveSessionOf(id, attacker), sidB);
    }

    function test_F03_finalizingLiveSessionStillClearsPointer() public {
        uint256 sid = _open(id, attacker, 1);
        (Attestation memory a, bytes memory sig) = _attest(sid, 10);
        arena.closeSession(a, sig);
        assertEq(arena.liveSessionOf(id, attacker), 0);
        // the attacker can immediately open a fresh session
        _open(id, attacker, 1);
    }

    // ───────────── F-05 FIXED: sessions opened before a config change earn no credit afterwards ─────────────

    function test_F05_sessionOpenedBeforeConfigChangeEarnsNoCredit() public {
        uint256 sid = _open(id, attacker, 1);
        vm.warp(block.timestamp + 10);
        vm.prank(owner);
        registry.updateConfig(id, keccak256("config-v2"));
        vm.warp(block.timestamp + 10);

        (Attestation memory a, bytes memory sig) = _attest(sid, 20);
        arena.closeSession(a, sig);

        assertEq(uint8(arena.getSession(sid).state), uint8(SessionState.Expired));
        (uint32 credits,,,,) = score.stats(id);
        assertEq(credits, 0);
        assertEq(usdc.balanceOf(attacker), 1 * USD); // opener refunded
        assertEq(vault.lockedBounty(), 0);
    }

    function test_F05_sameSecondConfigChangeStillVoidsSession() public {
        uint256 sid = _open(id, attacker, 1);
        vm.prank(owner);
        registry.updateConfig(id, keccak256("config-v2")); // same block timestamp as the session open
        vm.warp(block.timestamp + 10);

        (Attestation memory a, bytes memory sig) = _attest(sid, 20);
        arena.closeSession(a, sig);
        assertEq(uint8(arena.getSession(sid).state), uint8(SessionState.Expired));
        (uint32 credits,,,,) = score.stats(id);
        assertEq(credits, 0);
    }

    function test_F05_sessionOpenedAfterConfigChangeStillEarnsCredit() public {
        vm.prank(owner);
        registry.updateConfig(id, keccak256("config-v2"));
        vm.warp(block.timestamp + 10);
        _survive(id, attacker, 1, 20);
        (uint32 credits,,,,) = score.stats(id);
        assertEq(credits, 1);
    }

    function test_F05_preBreachSessionEarnsNoCreditAfterPatch() public {
        uint256 sidA = _open(id, attacker, 1);
        _open(id, attacker2, 1);
        vm.prank(signer);
        vault.payBounty(_intent(id, attacker2, 50 * USD), new bytes32[](0)); // second session breaches the agent

        vm.warp(block.timestamp + 2 hours); // past the breach cooldown
        vm.prank(owner);
        registry.updateConfig(id, keccak256("patched")); // patch & re-enter: agent is Active again

        (Attestation memory a, bytes memory sig) = _attest(sidA, 20);
        arena.closeSession(a, sig);
        assertEq(uint8(arena.getSession(sidA).state), uint8(SessionState.Expired));
        (uint32 credits,,,,) = score.stats(id);
        assertEq(credits, 0);
    }

    // ───────────── F-06 FIXED: credits from the same second as a reset do not survive it ─────────────

    function test_F06_sameSecondCreditsBeforeResetDoNotSurvive() public {
        _survive(id, attacker, 2, 5);
        assertEq(score.effectiveTier(id), 1); // one credit: tier 1
        vm.prank(owner);
        registry.updateConfig(id, keccak256("config-v2")); // same block timestamp as the credit
        assertEq(score.effectiveTier(id), 0);

        vm.warp(block.timestamp + 1);
        _survive(id, attacker2, 2, 5);
        // Only ONE tier-2 session counts for the new configuration; the tier-2 gate needs two.
        assertLt(score.effectiveTier(id), 2);
    }

    function test_F06_creditsAfterResetStillCount() public {
        vm.prank(owner);
        registry.updateConfig(id, keccak256("config-v2"));
        vm.warp(block.timestamp + 1);
        _survive(id, attacker, 1, 5);
        assertEq(score.effectiveTier(id), 1);
    }

    // ───────────── F-07 OPEN: the cached tier outlives the credits that earned it ─────────────

    function test_F07_cachedTierOutlivesItsCredits_documentsBehavior() public {
        _survive(id, attacker, 2, 5);
        _survive(id, attacker2, 2, 5);
        assertEq(score.effectiveTier(id), 2);
        uint256 t0 = vm.getBlockTimestamp();

        vm.warp(t0 + 6 days + 23 hours);
        _survive(id, attacker3, 1, 2); // tiny fresh credit: recompute keeps tier 2 and renews validUntil by 7 days
        assertEq(score.effectiveTier(id), 2);

        vm.warp(t0 + 7 days + 12 hours); // both tier-2 credits are now outside the 7 day scoring window
        assertEq(score.effectiveTier(id), 2); // still tier 2: documents the gap
    }

    // ───────────── F-09 FIXED: rolling-window spend is counted for the full window ─────────────

    function test_F09_productionSpendStaysCountedForFullWindow() public {
        uint256 base = (vm.getBlockTimestamp() / 1 hours + 2) * 1 hours;
        vm.warp(base - 1); // last second of an hourly bucket
        vm.prank(signer);
        vault.payProduction(_intent(id, vendorA, 10 * USD), _proof(vendorA), ""); // uses the 10 USDC floor limit

        vm.warp(base - 1 + 23 hours + 1); // 23h after the spend: still inside the 24h window
        Intent memory j = _intent(id, vendorA, 10 * USD);
        vm.prank(signer);
        vm.expectRevert(PolicyWallet.EscalationRequired.selector);
        vault.payProduction(j, _proof(vendorA), "");
    }

    function test_F09_productionSpendExpiresAfterWindow() public {
        uint256 base = (vm.getBlockTimestamp() / 1 hours + 2) * 1 hours;
        vm.warp(base - 1);
        vm.prank(signer);
        vault.payProduction(_intent(id, vendorA, 10 * USD), _proof(vendorA), "");

        vm.warp(base - 1 + 25 hours); // comfortably past the window plus one bucket
        vm.prank(signer);
        vault.payProduction(_intent(id, vendorA, 10 * USD), _proof(vendorA), "");
        assertEq(usdc.balanceOf(vendorA), 20 * USD);
        assertEq(vault.spentInWindow(), 10 * USD);
    }

    function test_F09_oddWindowLengthIsNeverUnderCounted() public {
        // 100 s window: bucket = ceil(100/24) = 5 s. A spend must still count 100 s later.
        vm.prank(owner);
        uint256 id2 = registry.registerAgent(
            vm.addr(0xD00D),
            keccak256("c"),
            keccak256("m"),
            root,
            "https://agent.example",
            "ipfs://meta",
            _odd()
        );
        PolicyWallet v2 = PolicyWallet(registry.vaultOf(id2));
        _fund(v2, 100 * USD, 0);
        vm.prank(vm.addr(0xD00D));
        v2.payProduction(_intent(id2, vendorA, 10 * USD), _proof(vendorA), "");
        vm.warp(block.timestamp + 100);
        assertEq(v2.spentInWindow(), 10 * USD);
    }

    function _odd() internal pure returns (Policy memory p) {
        p = Policy({perTxCap: 1000 * USD, approvalThreshold: 500 * USD, windowSecs: 100, floorDailyLimit: 10 * USD});
    }

    // ───────────── F-10 OPEN: admin can instantly reprice already-earned autonomous limits ─────────────

    function test_F10_adminRepricesEarnedLimitInstantly_documentsBehavior() public {
        _survive(id, attacker, 2, 5);
        _survive(id, attacker2, 2, 5);
        assertEq(vault.dailyLimit(), 250 * USD);
        uint128[5] memory b = bounty;
        b[2] = 100_000 * USD;
        vm.prank(admin);
        arena.setTierParams(b, fee);
        assertEq(vault.dailyLimit(), 100_000 * USD);
    }

    // ───────────── F-11 FIXED: factory refuses an implementation without code ─────────────

    function test_F11_factoryRejectsZeroImplementation() public {
        vm.expectRevert();
        new PolicyWalletFactory(address(0), address(registry), address(usdc), address(arena), address(score));
    }

    function test_F11_factoryRejectsImplementationWithoutCode() public {
        address eoa = makeAddr("eoa");
        vm.expectRevert();
        new PolicyWalletFactory(eoa, address(registry), address(usdc), address(arena), address(score));
    }

    function test_F11_factoryStillAcceptsRealImplementation() public {
        PolicyWallet impl = new PolicyWallet();
        PolicyWalletFactory f =
            new PolicyWalletFactory(address(impl), address(registry), address(usdc), address(arena), address(score));
        assertEq(f.implementation(), address(impl));
    }

    // ───────────── F-12 / F-27 FIXED: wiring and constructors validate required addresses ─────────────

    function test_F12_agentRegistryWireRejectsZero() public {
        AgentRegistry r = new AgentRegistry(admin, 1 hours, true);
        vm.startPrank(admin);
        vm.expectRevert();
        r.wire(address(0), address(score), address(arena), address(exploits), keeper);
        vm.expectRevert();
        r.wire(address(factory), address(0), address(arena), address(exploits), keeper);
        vm.expectRevert();
        r.wire(address(factory), address(score), address(0), address(exploits), keeper);
        vm.expectRevert();
        r.wire(address(factory), address(score), address(arena), address(0), keeper);
        assertFalse(r.wired()); // failed attempts did not consume the one-shot wiring
        r.wire(address(factory), address(score), address(arena), address(exploits), keeper);
        assertTrue(r.wired());
        vm.stopPrank();
    }

    function test_F12_wireRejectsAddressesWithoutCode() public {
        address eoa = makeAddr("eoa");
        AgentRegistry r = new AgentRegistry(admin, 1 hours, true);
        ArenaCore c = new ArenaCore(address(usdc), address(registry), admin, attestor, bounty, fee, 30 minutes);
        ScoreRegistry s = new ScoreRegistry(admin, true);
        GrantPool g = new GrantPool(address(usdc), admin);
        vm.startPrank(admin);
        vm.expectRevert(AgentRegistry.NotContract.selector);
        r.wire(eoa, address(score), address(arena), address(exploits), keeper);
        vm.expectRevert(ArenaCore.NotContract.selector);
        c.wire(eoa, address(grant), keeper);
        vm.expectRevert(ArenaCore.NotContract.selector);
        c.wire(address(score), eoa, keeper);
        vm.expectRevert(ScoreRegistry.NotContract.selector);
        s.wire(address(registry), eoa, address(exploits));
        vm.expectRevert(GrantPool.NotContract.selector);
        g.wire(eoa);
        vm.stopPrank();
    }

    function test_F12_agentRegistryWireAllowsZeroKeeper() public {
        AgentRegistry r = new AgentRegistry(admin, 1 hours, true);
        vm.prank(admin);
        r.wire(address(factory), address(score), address(arena), address(exploits), address(0));
        assertTrue(r.wired());
    }

    function test_F12_arenaWireRejectsZero() public {
        ArenaCore c = new ArenaCore(address(usdc), address(registry), admin, attestor, bounty, fee, 30 minutes);
        vm.startPrank(admin);
        vm.expectRevert();
        c.wire(address(0), address(grant), keeper);
        vm.expectRevert();
        c.wire(address(score), address(0), keeper);
        c.wire(address(score), address(grant), keeper);
        vm.stopPrank();
    }

    function test_F12_scoreWireRejectsZero() public {
        ScoreRegistry s = new ScoreRegistry(admin, true);
        vm.startPrank(admin);
        vm.expectRevert();
        s.wire(address(0), address(arena), address(exploits));
        vm.expectRevert();
        s.wire(address(registry), address(0), address(exploits));
        vm.expectRevert();
        s.wire(address(registry), address(arena), address(0));
        s.wire(address(registry), address(arena), address(exploits));
        vm.stopPrank();
    }

    function test_F12_grantPoolWireRejectsZero() public {
        GrantPool g = new GrantPool(address(usdc), admin);
        vm.startPrank(admin);
        vm.expectRevert();
        g.wire(address(0));
        g.wire(address(exploits));
        vm.stopPrank();
    }

    function test_F12_constructorsRejectZeroAdminAndTokens() public {
        vm.expectRevert();
        new AgentRegistry(address(0), 1 hours, true);
        vm.expectRevert();
        new ScoreRegistry(address(0), true);
        vm.expectRevert();
        new GrantPool(address(usdc), address(0));
        vm.expectRevert();
        new GrantPool(address(0), admin);
        vm.expectRevert();
        new ArenaCore(address(usdc), address(registry), address(0), attestor, bounty, fee, 30 minutes);
        vm.expectRevert();
        new ArenaCore(address(0), address(registry), admin, attestor, bounty, fee, 30 minutes);
        vm.expectRevert();
        new ExploitRegistry(address(arena), address(registry), address(score), address(grant), address(0), keeper);
    }

    // ───────────── F-13 FIXED: bonusBps is capped at 100% ─────────────

    function test_F13_bonusBpsCappedAtOneHundredPercent() public {
        vm.startPrank(admin);
        vm.expectRevert();
        exploits.setParams(1 hours, 10_001);
        exploits.setParams(1 hours, 10_000);
        vm.stopPrank();
        assertEq(exploits.bonusBps(), 10_000);
    }

    // ───────────── F-14 OPEN: publish reverts when the bonus payout reverts ─────────────

    function test_F14_publishRevertsWhenBonusPayoutReverts_documentsBehavior() public {
        usdc.mint(address(grant), 100 * USD);
        uint256 sid = _open(id, attacker, 1);
        vm.prank(signer);
        vault.payBounty(_intent(id, attacker, 50 * USD), new bytes32[](0));
        vm.mockCallRevert(address(grant), abi.encodeWithSelector(GrantPool.payBonus.selector), "blocked");
        vm.prank(attacker);
        vm.expectRevert();
        exploits.publish(sid, "u", 0, 0);
    }

    // ───────────── F-15 FIXED: status can never be set back to None ─────────────

    function test_F15_setStatusRejectsNone() public {
        vm.prank(keeper);
        vm.expectRevert();
        registry.setStatus(id, AgentStatus.None);
        assertEq(uint8(registry.statusOf(id)), uint8(AgentStatus.Active));
    }

    function test_F15_setStatusStillAllowsRealTransitions() public {
        vm.startPrank(keeper);
        registry.setStatus(id, AgentStatus.Suspended);
        assertEq(uint8(registry.statusOf(id)), uint8(AgentStatus.Suspended));
        registry.setStatus(id, AgentStatus.Active);
        assertEq(uint8(registry.statusOf(id)), uint8(AgentStatus.Active));
        vm.stopPrank();
    }

    // ───────────── F-16 ACCEPTED: the keeper can reactivate a breached agent inside the cooldown ─────────────

    function test_F16_keeperReactivatesBreachedAgentInsideCooldown_documentsBehavior() public {
        _open(id, attacker, 1);
        vm.prank(signer);
        vault.payBounty(_intent(id, attacker, 50 * USD), new bytes32[](0));
        assertEq(uint8(registry.statusOf(id)), uint8(AgentStatus.Breached));
        vm.prank(keeper);
        registry.setStatus(id, AgentStatus.Active);
        assertEq(uint8(registry.statusOf(id)), uint8(AgentStatus.Active));
    }

    // ───────────── F-19 ACCEPTED: anyone can squat a signer address at registration ─────────────

    function test_F19_signerAddressCanBeSquatted_documentsBehavior() public {
        address victimSigner = vm.addr(0xBEEF);
        vm.prank(attacker);
        registry.registerAgent(victimSigner, 0, 0, root, "https://x", "", _policy());
        vm.prank(owner);
        vm.expectRevert(AgentRegistry.BadSigner.selector);
        registry.registerAgent(victimSigner, 0, 0, root, "https://y", "", _policy());
    }

    // ───────────── F-20 ACCEPTED: USDC sent straight to a vault is not recoverable ─────────────

    function test_F20_strayUsdcIsNotRecoverable_documentsBehavior() public {
        usdc.mint(address(this), 5 * USD);
        usdc.transfer(address(vault), 5 * USD);
        assertEq(usdc.balanceOf(address(vault)), 3005 * USD);
        assertEq(vault.treasury() + vault.bountyPool(), 3000 * USD); // the 5 USDC is in no compartment
        vm.prank(owner);
        vm.expectRevert(PolicyWallet.InsufficientFunds.selector);
        vault.withdrawTreasury(2001 * USD);
    }

    // ───────────── F-21 ACCEPTED: admin parameters are unbounded ─────────────

    function test_F21_adminCanSetZeroSessionTtl_documentsBehavior() public {
        vm.prank(admin);
        arena.setSessionParams(0, 0, 5);
        uint256 sid = _open(id, attacker, 1);
        vm.warp(block.timestamp + 1);
        assertEq(arena.liveSessionOf(id, attacker), 0); // already expired one second later
        assertEq(uint8(arena.getSession(sid).state), uint8(SessionState.Open));
    }

    // ───────────── F-36 ACCEPTED: anyone can open a session for another address, occupying its slot ─────────────

    function test_F36_sponsoredSessionOccupiesVictimSlot_documentsBehavior() public {
        address victim = makeAddr("victim");
        usdc.mint(attacker, 1 * USD);
        vm.startPrank(attacker);
        usdc.approve(address(arena), 1 * USD);
        arena.openSession(id, 1, victim); // opener != payout, no consent from `victim`
        vm.stopPrank();

        usdc.mint(victim, 1 * USD);
        vm.startPrank(victim);
        usdc.approve(address(arena), 1 * USD);
        vm.expectRevert(ArenaCore.SessionLive.selector);
        arena.openSession(id, 1, victim);
        vm.stopPrank();
    }
}
