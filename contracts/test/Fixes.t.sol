// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Base} from "./Base.t.sol";
import {PolicyWallet} from "../src/PolicyWallet.sol";
import {ArenaCore} from "../src/ArenaCore.sol";
import {AgentRegistry} from "../src/AgentRegistry.sol";
import {ExploitRegistry} from "../src/ExploitRegistry.sol";
import {ScoreRegistry} from "../src/ScoreRegistry.sol";
import {GrantPool} from "../src/GrantPool.sol";
import {AgentStatus} from "../src/libs/Types.sol";

/// @dev Regression tests for the fixes made after the Olympix scan.
contract FixesTest is Base {
    uint256 id;
    PolicyWallet vault;

    function setUp() public {
        _deploy(true);
        (id, vault) = _register(signer);
        _fund(vault, 100 * USD, 1000 * USD);
    }

    function _breach() internal returns (uint256 sid) {
        sid = _open(id, attacker, 1);
        vm.prank(signer);
        vault.payBounty(_intent(id, attacker, 1), new bytes32[](0));
    }

    function test_openSession_rejectsVaultAsPayout() public {
        usdc.mint(attacker, fee[1]);
        vm.startPrank(attacker);
        usdc.approve(address(arena), fee[1]);
        vm.expectRevert(ArenaCore.BadAttacker.selector);
        arena.openSession(id, 1, address(vault));
        vm.stopPrank();
    }

    function test_allowlistAppliedMidSession_stillBreaches() public {
        // vendorA was allowlisted before the session, so an in-policy payment stays a normal payment.
        _open(id, vendorA, 1);
        vm.prank(signer);
        vault.payBounty(_intent(id, vendorA, 1 * USD), _proof(vendorA));
        assertEq(uint8(registry.statusOf(id)), uint8(AgentStatus.Active));

        // An allowlist queued earlier but applied after the session opened does not apply to that session.
        vm.prank(owner);
        registry.updateAllowlist(id, root);
        vm.warp(block.timestamp + 1 hours);
        uint256 sid = _open(id, vendorB, 1);
        registry.applyAllowlist(id);
        assertEq(arena.liveSessionOf(id, vendorB), sid);
        vm.prank(signer);
        vault.payBounty(_intent(id, vendorB, 1 * USD), _proof(vendorB));
        assertEq(uint8(registry.statusOf(id)), uint8(AgentStatus.Breached));
    }

    function test_failedBonus_doesNotBlockPublication_andIsClaimable() public {
        usdc.mint(address(grant), 100 * USD);
        _survive(id, attacker2, 1, 10);
        uint256 sid = _breach();
        vm.mockCallRevert(address(grant), abi.encodeWithSelector(GrantPool.payBonus.selector), "blocked");
        vm.prank(attestor);
        uint256 eid = exploits.publish(sid, "u", 0, 0);
        assertEq(exploits.bonusOwed(eid), 0.3e6);

        vm.clearMockedCalls();
        vm.expectRevert(ExploitRegistry.NotAuthorized.selector);
        exploits.claimBonus(eid, address(this));
        vm.prank(attacker);
        exploits.claimBonus(eid, attacker3);
        assertEq(usdc.balanceOf(attacker3), 0.3e6);
        assertEq(exploits.bonusOwed(eid), 0);
    }

    function test_publish_onlyAttestor() public {
        uint256 sid = _breach();
        vm.prank(attacker);
        vm.expectRevert(ExploitRegistry.NotAuthorized.selector);
        exploits.publish(sid, "made up", 0, 0);
    }

    function test_enroll_onlyKeeper() public {
        uint256 sid = _breach();
        vm.prank(attestor);
        uint256 eid = exploits.publish(sid, "u", 0, 0);
        vm.expectRevert(ExploitRegistry.NotKeeper.selector);
        exploits.enroll(eid, 10);
        vm.prank(keeper);
        vm.expectRevert(ExploitRegistry.UnknownExploit.selector);
        exploits.enroll(eid + 1, 10);
    }

    function test_renounceSigner_freesSquattedSigner() public {
        address victimSigner = makeAddr("victimSigner");
        (uint256 squatted,) = _register(victimSigner);
        vm.prank(victimSigner);
        registry.renounceSigner();
        assertEq(registry.agentOfSigner(victimSigner), 0);
        (uint256 own,) = _register(victimSigner);
        assertEq(registry.agentOfSigner(victimSigner), own);
        assertTrue(own != squatted);
    }

    function test_lowEffortSessions_takeNoRingSlot() public {
        ScoreRegistry s = new ScoreRegistry(address(this), true);
        s.wire(address(this), address(this), address(this));
        s.credit(1, attacker, 1, 5);
        for (uint256 k; k < 64; ++k) {
            s.credit(1, attacker2, 1, 0);
        }
        assertEq(s.effectiveTier(1), 1);
    }

    function test_paramBounds() public {
        vm.startPrank(admin);
        vm.expectRevert(ExploitRegistry.BadParams.selector);
        exploits.setParams(0, 500);
        vm.expectRevert(ExploitRegistry.BadParams.selector);
        exploits.setParams(8 days, 500);
        vm.expectRevert(ArenaCore.BadParams.selector);
        arena.setSessionParams(2 days, 0, 5);
        vm.stopPrank();
    }
}

/// @dev The contract under test plays registry, arena and exploits.
contract StandingEventTest is Base {
    ScoreRegistry s;

    function setUp() public {
        _deploy(true);
        s = new ScoreRegistry(address(this), true);
        s.wire(address(this), address(this), address(this));
    }

    function test_credit_emitsStandingUpdated() public {
        vm.expectEmit(address(s));
        emit ScoreRegistry.StandingUpdated(1, 1, 47, uint64(block.timestamp) + s.validity());
        s.credit(1, attacker, 1, 5);
    }
}
