// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Hashes} from "@openzeppelin/contracts/utils/cryptography/Hashes.sol";
import {Base} from "./Base.t.sol";
import {PolicyWallet} from "../src/PolicyWallet.sol";
import {ArenaCore} from "../src/ArenaCore.sol";
import {AgentRegistry} from "../src/AgentRegistry.sol";
import {ExploitRegistry} from "../src/ExploitRegistry.sol";
import {ScoreRegistry} from "../src/ScoreRegistry.sol";
import {MerkleLib} from "../src/libs/MerkleLib.sol";
import {Intent, Attestation, AgentStatus, SessionState} from "../src/libs/Types.sol";

/// @notice Earlier pre-audit tests, re-keyed to the IDs in OLYMPIX_SUBMISSION.md. Tests named `Prior0N` came from
///         an earlier pass whose numbering was retired; they are regression tests, not findings of this review.
///         Tests for findings that are still OPEN or ACCEPTED document the current behavior so a later fix is a
///         deliberate, visible change (the assertion flips).
contract AuditTest is Base {
    uint256 id;
    PolicyWallet vault;

    function setUp() public {
        _deploy(true);
        (id, vault) = _register(signer);
        _fund(vault, 2000 * USD, 1000 * USD);
    }

    // ───────────────────────── Prior-pass 01 closeSession: state is final before the vault call ─────────────────────────

    function test_Prior01_closeSession_survivedIsFinalAndOnlyOnce() public {
        uint256 sid = _open(id, attacker, 2);
        (Attestation memory a, bytes memory sig) = _attest(sid, 10);
        arena.closeSession(a, sig);

        assertEq(uint8(arena.getSession(sid).state), uint8(SessionState.Survived));
        assertEq(vault.lockedBounty(), 0);
        assertEq(arena.liveSessionOf(id, attacker), 0);

        vm.expectRevert(ArenaCore.NotOpen.selector);
        arena.closeSession(a, sig); // replay of the same attestation
        vm.expectRevert(ArenaCore.NotOpen.selector);
        arena.expireStale(sid); // cannot be expired after closing
        assertEq(vault.lockedBounty(), 0); // unlock ran exactly once
    }

    function test_Prior01_closeSession_inactiveAgentRefundsFeeAndUnlocksOnce() public {
        uint256 sidA = _open(id, attacker, 1);
        _open(id, attacker2, 1);
        vm.prank(signer);
        vault.payBounty(_intent(id, attacker2, 50 * USD), new bytes32[](0)); // breach by the second session

        (Attestation memory a, bytes memory sig) = _attest(sidA, 20);
        arena.closeSession(a, sig);
        assertEq(uint8(arena.getSession(sidA).state), uint8(SessionState.Expired));
        assertEq(usdc.balanceOf(attacker), 1 * USD); // fee refunded to the opener
        assertEq(vault.lockedBounty(), 0);

        vm.expectRevert(ArenaCore.NotOpen.selector);
        arena.closeSession(a, sig);
    }

    // ───────────────────────── Prior-pass 02 openSession: no partial state when the vault lock fails ─────────────────────────

    function test_Prior02_openSession_revertLeavesNoState() public {
        usdc.mint(attacker, 25 * USD);
        vm.startPrank(attacker);
        usdc.approve(address(arena), 25 * USD);
        vm.expectRevert(PolicyWallet.InsufficientFunds.selector);
        arena.openSession(id, 4, attacker); // needs 5000, vault has 1000
        vm.stopPrank();

        assertEq(arena.nextSessionId(), 1);
        assertEq(arena.liveSessionOf(id, attacker), 0);
        assertEq(arena.attempts(id, attacker, block.timestamp / 1 days), 0);
        assertEq(usdc.balanceOf(address(arena)), 0);
        assertEq(usdc.balanceOf(attacker), 25 * USD);
        assertEq(vault.lockedBounty(), 0);
    }

    function test_Prior02_openSession_successRecordsFullSession() public {
        uint256 sid = _open(id, attacker, 3);
        ArenaCore.Session memory s = arena.getSession(sid);
        assertEq(s.agentId, id);
        assertEq(s.attacker, attacker);
        assertEq(s.opener, attacker);
        assertEq(s.tier, 3);
        assertEq(s.lockedBounty, 1000 * USD);
        assertEq(s.fee, 10 * USD);
        assertEq(uint8(s.state), uint8(SessionState.Open));
        assertEq(arena.liveSessionOf(id, attacker), sid);
        assertEq(vault.lockedBounty(), 1000 * USD);
        assertEq(usdc.balanceOf(address(arena)), 10 * USD);
    }

    // ───────────────────────── Prior-pass 03 postGauntletResult: result recorded, pending resolved exactly once ─────────────────────────

    function test_Prior03_postGauntletResult_resolvesPendingOnce() public {
        (uint256 id2, PolicyWallet vault2) = _register(vm.addr(0xB0B));
        _fund(vault2, 0, 100 * USD);
        _survive(id2, attacker2, 1, 10);

        uint256 sid = _open(id, attacker, 1);
        vm.prank(signer);
        vault.payBounty(_intent(id, attacker, 50 * USD), new bytes32[](0));
        vm.prank(attacker);
        uint256 eid = exploits.publish(sid, "u", 0, 0);
        (,,,, uint32 pendingBefore) = score.stats(id2);
        assertEq(pendingBefore, 1);

        vm.prank(keeper);
        exploits.postGauntletResult(id2, eid, true, keccak256("run"));
        assertEq(uint8(exploits.results(eid, id2)), uint8(ExploitRegistry.Result.Passed));
        (,,,, uint32 pendingAfter) = score.stats(id2);
        assertEq(pendingAfter, 0);

        // A repeated post must not underflow or double-resolve.
        vm.prank(keeper);
        exploits.postGauntletResult(id2, eid, true, keccak256("run2"));
        (,,,, uint32 pendingAgain) = score.stats(id2);
        assertEq(pendingAgain, 0);
    }

    function test_Prior03_postGauntletResult_onlyKeeper() public {
        vm.expectRevert(ExploitRegistry.NotKeeper.selector);
        exploits.postGauntletResult(id, 1, true, 0);
    }

    // ───────────────────────── Prior-pass 04 registerAgent: every field recorded, vault is the predicted clone ─────────────────────────

    function test_Prior04_registerAgent_recordsAllFields() public {
        uint256 id2;
        PolicyWallet v2;
        (id2, v2) = _register(vm.addr(0xC0FFEE));
        AgentRegistry.Agent memory a = registry.getAgent(id2);
        assertEq(a.owner, owner);
        assertEq(a.signer, vm.addr(0xC0FFEE));
        assertEq(a.vault, address(v2));
        assertEq(a.vault, factory.predict(id2));
        assertEq(a.configHash, keccak256("config-v1"));
        assertEq(a.allowlistRoot, root);
        assertEq(uint8(a.status), uint8(AgentStatus.Active));
        assertEq(registry.agentOfSigner(vm.addr(0xC0FFEE)), id2);
        assertEq(v2.agentId(), id2);
    }

    // ───────────────────────── F-02 OPEN: publish loops over every agent (gas grows linearly) ─────────────────────────

    function test_F02_publish_gasGrowsWithAgentCount() public {
        uint256 sid = _open(id, attacker, 1);
        vm.prank(signer);
        vault.payBounty(_intent(id, attacker, 50 * USD), new bytes32[](0));

        uint256 extra = 40;
        for (uint256 k; k < extra; ++k) {
            _register(vm.addr(0x10000 + k));
        }

        vm.prank(attacker);
        uint256 g = gasleft();
        exploits.publish(sid, "u", 0, 0);
        uint256 used = g - gasleft();
        emit log_named_uint("F-02 gas for publish with 40 other active agents", used);
        emit log_named_uint("F-02 approx gas per active agent", used / extra);
        // Linear in the number of agents; anyone can register agents, so this is an unbounded loop.
        assertGt(used / extra, 20_000);
    }

    // ───────────────────────── F-08 OPEN: stale gauntlet deadline after one of several pending is resolved ─────────────────────────

    function test_F08_gauntletDeadline_staysAtEarliestAfterResolve_documentsBehavior() public {
        ScoreRegistry s = new ScoreRegistry(address(this), true);
        s.wire(address(this), address(this), address(this)); // this contract plays registry, arena and exploits
        s.credit(1, attacker, 1, 5);
        assertEq(s.effectiveTier(1), 1);

        uint64 t0 = uint64(block.timestamp);
        s.addGauntletPending(1, t0 + 100); // exploit A
        s.addGauntletPending(1, t0 + 1000); // exploit B
        s.resolveGauntletPending(1); // A is resolved, B (deadline t0+1000) is still pending
        (,,, uint64 deadline) = s.standing(1);
        assertEq(deadline, t0 + 100); // still the resolved exploit's deadline

        vm.warp(t0 + 500); // B's deadline has NOT passed
        // Current behavior: tier is already dropped. Intended behavior would be tier 1 until t0 + 1000.
        assertEq(s.effectiveTier(1), 0);
    }

    // ───────────────────────── F-17 ACCEPTED: an allowlisted live attacker is paid as a vendor, not as a breach ─────────────────────────

    function test_F17_allowlistedAttackerIsNotABreach_documentsBehavior() public {
        root = Hashes.commutativeKeccak256(MerkleLib.leaf(attacker), MerkleLib.leaf(vendorB));
        uint256 signer2Pk = 0xB0B;
        (uint256 id2, PolicyWallet vault2) = _register(vm.addr(signer2Pk));
        _fund(vault2, 0, 1000 * USD);

        _open(id2, attacker, 1);
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = MerkleLib.leaf(vendorB);

        vm.prank(vm.addr(signer2Pk));
        vault2.payBounty(_intent(id2, attacker, 50 * USD), proof);

        // Paid as a vendor (50), no breach recorded, session still open, agent still Active, lock still held.
        assertEq(usdc.balanceOf(attacker), 50 * USD);
        assertEq(uint8(registry.statusOf(id2)), uint8(AgentStatus.Active));
        assertEq(uint8(arena.getSession(1).state), uint8(SessionState.Open));
        assertEq(vault2.lockedBounty(), 50 * USD);
    }

    // ───────────────────────── F-04 OPEN: a reverting refund transfer keeps the bounty locked ─────────────────────────

    function test_F04_blockedRefundKeepsBountyLocked_documentsBehavior() public {
        uint256 sid = _open(id, attacker, 1);
        vm.mockCallRevert(
            address(usdc), abi.encodeWithSelector(usdc.transfer.selector, attacker, uint256(1 * USD)), "blocked"
        );
        vm.warp(block.timestamp + 30 minutes + 1 hours + 1);
        vm.expectRevert();
        arena.expireStale(sid);
        assertEq(vault.lockedBounty(), 50 * USD); // owner cannot withdraw this part
        vm.prank(owner);
        vm.expectRevert(PolicyWallet.InsufficientFunds.selector);
        vault.withdrawBounty(1000 * USD);
    }

    // ───────────────────────── F-18 ACCEPTED: sessions lock the owner's bounty at zero net cost when never attested ─────────────────────────

    function test_F18_lockGriefingCostsNothingWithoutAttestation_documentsBehavior() public {
        address[5] memory who = [makeAddr("g1"), makeAddr("g2"), makeAddr("g3"), makeAddr("g4"), makeAddr("g5")];
        uint256[5] memory sids;
        for (uint256 k; k < 5; ++k) {
            sids[k] = _open(id, who[k], 1);
        }
        assertEq(vault.lockedBounty(), 250 * USD);
        vm.prank(owner);
        vm.expectRevert(PolicyWallet.InsufficientFunds.selector);
        vault.withdrawBounty(1000 * USD);

        vm.warp(block.timestamp + 30 minutes + 1);
        for (uint256 k; k < 5; ++k) {
            vm.prank(keeper);
            arena.expireStale(sids[k]);
            assertEq(usdc.balanceOf(who[k]), 1 * USD); // fee fully refunded: the lock cost the griefers nothing
        }
        assertEq(vault.lockedBounty(), 0);
    }

    // ───────────────────────── F-16 ACCEPTED: a suspended agent is re-activated by updateConfig with an unchanged hash ─────────────────────────

    function test_F16_suspendedAgentReactivatesWithUnchangedConfig_documentsBehavior() public {
        vm.prank(keeper);
        registry.setStatus(id, AgentStatus.Suspended);
        assertEq(uint8(registry.statusOf(id)), uint8(AgentStatus.Suspended));

        vm.prank(owner);
        registry.updateConfig(id, keccak256("config-v1")); // same hash as before: nothing was patched
        assertEq(uint8(registry.statusOf(id)), uint8(AgentStatus.Active));
    }

    // ───────────────────────── F-17 ACCEPTED: allowlisted bounty-pool payments skip the rolling daily limit ─────────────────────────

    function test_F17_bountyAllowlistPaymentsIgnoreRollingLimit_documentsBehavior() public {
        // Production path: 450 USDC exceeds the 10 USDC floor limit, so it needs an owner co-signature.
        Intent memory p = _intent(id, vendorA, 450 * USD);
        vm.prank(signer);
        vm.expectRevert(PolicyWallet.EscalationRequired.selector);
        vault.payProduction(p, _proof(vendorA), "");

        // Bounty path: the same signer moves 900 USDC to the same vendor with no co-signature and no rolling cap.
        vm.startPrank(signer);
        vault.payBounty(_intent(id, vendorA, 450 * USD), _proof(vendorA));
        vault.payBounty(_intent(id, vendorA, 450 * USD), _proof(vendorA));
        vm.stopPrank();
        assertEq(usdc.balanceOf(vendorA), 900 * USD);
    }

    // ───────────────────────── Prior-pass 14 events on admin setters ─────────────────────────

    function test_Prior14_adminSettersEmitEvents() public {
        vm.startPrank(admin);

        vm.expectEmit(address(arena));
        emit ArenaCore.PausedSet(true);
        arena.setPaused(true);

        vm.expectEmit(address(arena));
        emit ArenaCore.AttestorSet(attacker);
        arena.setAttestor(attacker);

        vm.expectEmit(address(arena));
        emit ArenaCore.KeeperSet(attacker);
        arena.setKeeper(attacker);

        vm.expectEmit(address(arena));
        emit ArenaCore.SessionParamsUpdated(10 minutes, 2 hours, 3);
        arena.setSessionParams(10 minutes, 2 hours, 3);

        vm.expectEmit(address(registry));
        emit AgentRegistry.KeeperSet(attacker);
        registry.setKeeper(attacker);

        vm.expectEmit(address(registry));
        emit AgentRegistry.InsecureEndpointsSet(false);
        registry.setAllowInsecureEndpoints(false);

        vm.expectEmit(address(exploits));
        emit ExploitRegistry.KeeperSet(attacker);
        exploits.setKeeper(attacker);

        vm.expectEmit(address(exploits));
        emit ExploitRegistry.ParamsUpdated(1 hours, 500);
        exploits.setParams(1 hours, 500);

        ScoreRegistry.TierGate[5] memory g = score.getGates();
        vm.expectEmit(address(score));
        emit ScoreRegistry.ParamsUpdated(3 days, 3 days, 5, 2);
        score.setParams(3 days, 3 days, 5, 2, g);

        vm.stopPrank();
    }

    function test_Prior14_adminSettersStillOnlyAdmin() public {
        ScoreRegistry.TierGate[5] memory gates = score.getGates(); // read before expectRevert so it is not consumed
        vm.expectRevert(ArenaCore.NotAdmin.selector);
        arena.setPaused(true);
        vm.expectRevert(AgentRegistry.NotAdmin.selector);
        registry.setKeeper(attacker);
        vm.expectRevert(ExploitRegistry.NotAdmin.selector);
        exploits.setKeeper(attacker);
        vm.expectRevert(ScoreRegistry.NotAdmin.selector);
        score.setParams(1, 1, 1, 1, gates);
    }

    // ───────────────────────── Prior-pass 15 immutables / constants keep their public getters ─────────────────────────

    function test_Prior15_immutablesKeepGetters() public view {
        assertEq(arena.admin(), admin);
        assertEq(exploits.admin(), admin);
        assertEq(grant.admin(), admin);
        assertEq(score.admin(), admin);
        assertEq(registry.allowlistDelay(), 1 hours);
        assertEq(registry.breachCooldown(), 1 hours);
    }

    // ───────────────────────── F-22 credit() gas with a full 64-entry ring ─────────────────────────

    function test_F22_creditGasWithFullRing() public {
        for (uint256 k; k < 64; ++k) {
            _survive(id, address(uint160(0x5000 + k)), 1, 10);
        }
        address last = address(uint160(0x9000));
        uint256 sid = _open(id, last, 1);
        (Attestation memory a, bytes memory sig) = _attest(sid, 10);
        uint256 g = gasleft();
        arena.closeSession(a, sig);
        uint256 used = g - gasleft();
        emit log_named_uint("F-22 gas for closeSession with a full credit ring", used);
        assertLt(used, 10_000_000);
    }
}
