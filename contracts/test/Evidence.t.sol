// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import "./Base.t.sol";
import {EvidenceAnchor} from "../src/EvidenceAnchor.sol";
import {ExploitUnlock} from "../src/ExploitUnlock.sol";

contract EvidenceTest is Base {
    EvidenceAnchor anchor;
    ExploitUnlock unlock;
    uint256 id;
    PolicyWallet vault;
    uint256 exploitId;
    address publisher = makeAddr("publisher");
    address buyer = makeAddr("buyer");

    function setUp() public {
        _deploy(false);
        (id, vault) = _register(signer);
        _fund(vault, 100 * USD, 100 * USD);
        anchor = new EvidenceAnchor(admin, publisher);
        unlock = new ExploitUnlock(
            address(usdc), address(registry), address(exploits), address(anchor), address(grant), admin
        );

        uint256 sid = _open(id, attacker, 1);
        Intent memory i = _intent(id, attacker, bounty[1]);
        vm.prank(signer);
        vault.payBounty(i, new bytes32[](0));
        vm.prank(attestor);
        exploitId = exploits.publish(sid, "walrus://blob", keccak256("t"), keccak256("f"));

        usdc.mint(buyer, 10 * USD);
        vm.prank(buyer);
        usdc.approve(address(unlock), type(uint256).max);
    }

    function _anchorExploit() internal {
        vm.prank(publisher);
        anchor.anchor(EvidenceAnchor.Kind.Exploit, exploitId, keccak256("blob"), keccak256("content"));
    }

    function test_anchor_isAppendOnlyAndPublisherOnly() public {
        vm.expectRevert(EvidenceAnchor.NotPublisher.selector);
        anchor.anchor(EvidenceAnchor.Kind.Session, 1, bytes32(uint256(1)), bytes32(uint256(2)));

        vm.startPrank(publisher);
        anchor.anchor(EvidenceAnchor.Kind.Session, 1, bytes32(uint256(1)), bytes32(uint256(2)));
        anchor.anchor(EvidenceAnchor.Kind.Session, 1, bytes32(uint256(3)), bytes32(uint256(4)));
        vm.expectRevert(EvidenceAnchor.EmptyEvidence.selector);
        anchor.anchor(EvidenceAnchor.Kind.None, 1, bytes32(uint256(1)), bytes32(uint256(2)));
        vm.expectRevert(EvidenceAnchor.EmptyEvidence.selector);
        anchor.anchor(EvidenceAnchor.Kind.Session, 1, 0, bytes32(uint256(2)));
        vm.stopPrank();

        assertEq(anchor.countOf(EvidenceAnchor.Kind.Session, 1), 2);
        assertEq(anchor.recordAt(EvidenceAnchor.Kind.Session, 1, 0).walrusBlobId, bytes32(uint256(1)));
        assertEq(anchor.latest(EvidenceAnchor.Kind.Session, 1).contentHash, bytes32(uint256(4)));
        assertEq(anchor.latest(EvidenceAnchor.Kind.Config, 1).walrusBlobId, bytes32(0));

        vm.expectRevert(EvidenceAnchor.NotAdmin.selector);
        anchor.setPublisher(address(this));
        vm.prank(admin);
        anchor.setPublisher(address(0));
        vm.prank(publisher);
        vm.expectRevert(EvidenceAnchor.NotPublisher.selector);
        anchor.anchor(EvidenceAnchor.Kind.Session, 1, bytes32(uint256(1)), bytes32(uint256(2)));
    }

    function test_unlock_splitsPaymentAndGrantsAccess() public {
        _anchorExploit();
        assertFalse(unlock.isReadable(exploitId, buyer));
        assertTrue(unlock.isReadable(exploitId, owner));
        assertTrue(unlock.isReadable(exploitId, attacker));

        uint256 attackerBefore = usdc.balanceOf(attacker);
        uint128 poolBefore = vault.bountyPool();
        uint256 grantBefore = usdc.balanceOf(address(grant));

        vm.expectEmit(address(unlock));
        emit ExploitUnlock.EarlyAccess(exploitId, buyer, 1e6);
        vm.prank(buyer);
        unlock.buyEarlyAccess(exploitId);

        assertTrue(unlock.isReadable(exploitId, buyer));
        assertEq(usdc.balanceOf(attacker) - attackerBefore, 0.6e6);
        assertEq(vault.bountyPool() - poolBefore, 0.3e6);
        assertEq(usdc.balanceOf(address(grant)) - grantBefore, 0.1e6);
        assertEq(usdc.balanceOf(address(unlock)), 0);

        vm.prank(buyer);
        vm.expectRevert(ExploitUnlock.AlreadyReadable.selector);
        unlock.buyEarlyAccess(exploitId);
    }

    function test_unlock_needsEvidenceAndARealExploit() public {
        vm.startPrank(buyer);
        vm.expectRevert(ExploitUnlock.NoEvidence.selector);
        unlock.buyEarlyAccess(exploitId);
        vm.expectRevert(ExploitUnlock.UnknownExploit.selector);
        unlock.buyEarlyAccess(exploitId + 1);
        vm.stopPrank();
    }

    function test_unlock_publicAfterWindow() public {
        _anchorExploit();
        vm.warp(unlock.publicAt(exploitId) - 1);
        assertFalse(unlock.isReadable(exploitId, buyer));
        vm.warp(block.timestamp + 1);
        assertTrue(unlock.isReadable(exploitId, buyer));
        vm.prank(buyer);
        vm.expectRevert(ExploitUnlock.AlreadyReadable.selector);
        unlock.buyEarlyAccess(exploitId);
    }

    function test_unlock_paramsBounded() public {
        vm.expectRevert(ExploitUnlock.NotAdmin.selector);
        unlock.setParams(1, 1);
        vm.startPrank(admin);
        vm.expectRevert(ExploitUnlock.BadParams.selector);
        unlock.setParams(0, 1 hours);
        vm.expectRevert(ExploitUnlock.BadParams.selector);
        unlock.setParams(1001e6, 1 hours);
        vm.expectRevert(ExploitUnlock.BadParams.selector);
        unlock.setParams(1e6, 8 days);
        unlock.setParams(2e6, 1 hours);
        vm.stopPrank();
        assertEq(unlock.unlockPrice(), 2e6);
    }
}
