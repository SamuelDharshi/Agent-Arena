// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import "./Base.t.sol";
import {AgentStatus, SessionState} from "../src/libs/Types.sol";

/// @dev Test token that makes one call back into a target while it is moving funds.
contract HookUSDC is TestUSDC {
    address public target;
    bytes public data;
    bytes public lastError;
    bool public reentered;

    function arm(address t, bytes calldata d) external {
        target = t;
        data = d;
        delete lastError;
        reentered = false;
    }

    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        address t = target;
        if (t != address(0)) {
            target = address(0);
            (bool ok, bytes memory err) = t.call(data);
            reentered = ok;
            lastError = err;
        }
    }
}

/// @notice Tests added to kill the mutants that survived the Olympix mutation run.
contract MutationTest is Base {
    uint256 id;
    PolicyWallet vault;
    address stranger = makeAddr("stranger");

    function setUp() public {
        _deploy(false);
        (id, vault) = _register(signer);
        _fund(vault, 2000 * USD, 2000 * USD);
    }

    function _breach(address who) internal returns (uint256 sid) {
        sid = _open(id, who, 1);
        Intent memory i = _intent(id, who, bounty[1]);
        vm.prank(signer);
        vault.payBounty(i, new bytes32[](0));
    }

    // ───────────────────────── AgentRegistry ─────────────────────────

    function test_registry_wireGuards() public {
        AgentRegistry r = new AgentRegistry(admin, 1 hours, false);
        address c = address(this);
        vm.prank(stranger);
        vm.expectRevert(AgentRegistry.NotAdmin.selector);
        r.wire(c, c, c, c, keeper);
        vm.startPrank(admin);
        vm.expectRevert(AgentRegistry.ZeroAddress.selector);
        r.wire(address(0), c, c, c, keeper);
        vm.stopPrank();
    }

    function test_registry_adminGuardsAndHandover() public {
        vm.startPrank(stranger);
        vm.expectRevert(AgentRegistry.NotAdmin.selector);
        registry.setAllowInsecureEndpoints(false);
        vm.expectRevert(AgentRegistry.NotAdmin.selector);
        registry.transferAdmin(stranger);
        vm.expectRevert(AgentRegistry.NotAuthorized.selector);
        registry.acceptAdmin();
        vm.stopPrank();

        vm.prank(admin);
        registry.transferAdmin(attacker);
        vm.expectEmit(address(registry));
        emit AgentRegistry.AdminTransferred(admin, attacker);
        vm.prank(attacker);
        registry.acceptAdmin();
        assertEq(registry.admin(), attacker);
    }

    function test_registry_ownerGuards() public {
        vm.startPrank(stranger);
        vm.expectRevert(AgentRegistry.NotOwner.selector);
        registry.updateConfig(id, keccak256("x"));
        vm.expectRevert(AgentRegistry.NotOwner.selector);
        registry.updateAllowlist(id, keccak256("x"));
        vm.expectRevert(AgentRegistry.NotOwner.selector);
        registry.updateEndpoint(id, "https://evil.example");
        vm.expectRevert(AgentRegistry.NotOwner.selector);
        registry.updateMetadata(id, "ipfs://evil");
        vm.expectRevert(AgentRegistry.NotSigner.selector);
        registry.anchorDecision(id, keccak256("log"), 1);
        vm.stopPrank();
    }

    function test_registry_events() public {
        address s2 = makeAddr("signer2");
        address predicted = factory.predict(id + 1);
        vm.expectEmit(address(factory));
        emit PolicyWalletFactory.VaultDeployed(id + 1, predicted);
        vm.expectEmit(address(registry));
        emit AgentRegistry.AgentRegistered(id + 1, owner, s2, predicted, keccak256("config-v1"));
        vm.expectEmit(address(registry));
        emit AgentRegistry.StatusChanged(id + 1, AgentStatus.Active);
        _register(s2);

        vm.startPrank(owner);
        vm.expectEmit(address(registry));
        emit AgentRegistry.ConfigUpdated(id, keccak256("config-v1"), keccak256("v2"));
        registry.updateConfig(id, keccak256("v2"));

        vm.expectEmit(address(registry));
        emit AgentRegistry.AllowlistProposed(id, keccak256("r2"), uint64(block.timestamp + 1 hours));
        registry.updateAllowlist(id, keccak256("r2"));

        vm.expectEmit(address(registry));
        emit AgentRegistry.EndpointUpdated(id, "https://new.example");
        registry.updateEndpoint(id, "https://new.example");

        vm.expectEmit(address(registry));
        emit AgentRegistry.MetadataUpdated(id, "ipfs://new");
        registry.updateMetadata(id, "ipfs://new");
        vm.stopPrank();

        vm.warp(block.timestamp + 1 hours);
        vm.expectEmit(address(registry));
        emit AgentRegistry.AllowlistUpdated(id, root, keccak256("r2"));
        registry.applyAllowlist(id);

        vm.expectEmit(address(registry));
        emit AgentRegistry.DecisionAnchored(id, keccak256("log"), 3);
        vm.prank(signer);
        registry.anchorDecision(id, keccak256("log"), 3);
    }

    function test_registry_reactivationEmitsStatus() public {
        vm.prank(keeper);
        registry.setStatus(id, AgentStatus.Suspended);
        vm.expectEmit(address(registry));
        emit AgentRegistry.StatusChanged(id, AgentStatus.Active);
        vm.prank(owner);
        registry.updateConfig(id, keccak256("v2"));
    }

    function test_registry_setStatusStampsOnlyBreaches() public {
        vm.warp(1000);
        vm.startPrank(keeper);
        registry.setStatus(id, AgentStatus.Suspended);
        assertEq(registry.breachedAt(id), 0);
        vm.stopPrank();
        vm.startPrank(address(arena));
        vm.expectEmit(address(registry));
        emit AgentRegistry.StatusChanged(id, AgentStatus.Breached);
        registry.setStatus(id, AgentStatus.Breached);
        assertEq(registry.breachedAt(id), 1000);
        vm.stopPrank();
    }

    function test_registry_httpsAcceptedWhenInsecureDisabled() public {
        vm.prank(admin);
        registry.setAllowInsecureEndpoints(false);
        _register(makeAddr("signer2"));
    }

    // ───────────────────────── Factory, GrantPool ─────────────────────────

    function test_factory_rejectsAnySingleZero() public {
        address c = address(this);
        vm.expectRevert(PolicyWalletFactory.ZeroAddress.selector);
        new PolicyWalletFactory(c, address(0), c, c, c);
    }

    function test_grant_adminOnlyAndAccounted() public {
        usdc.mint(address(grant), 100 * USD);
        vm.prank(stranger);
        vm.expectRevert(GrantPool.NotAdmin.selector);
        grant.grant(stranger, 1 * USD, "x");

        vm.expectEmit(address(grant));
        emit GrantPool.GrantPaid(vendorA, 40 * USD, "audit");
        vm.prank(admin);
        grant.grant(vendorA, 40 * USD, "audit");
        assertEq(grant.totalGrants(), 40 * USD);
        assertEq(usdc.balanceOf(vendorA), 40 * USD);
    }

    // ───────────────────────── PolicyWallet ─────────────────────────

    function test_vault_rejectsBadPolicyAtRegistration() public {
        Policy memory p = _policy();
        p.windowSecs = 23;
        vm.prank(owner);
        vm.expectRevert(PolicyWallet.BadPolicy.selector);
        registry.registerAgent(makeAddr("s2"), 0, 0, root, "https://a.example", "", p);
    }

    function test_vault_accessControl() public {
        vm.startPrank(stranger);
        vm.expectRevert(PolicyWallet.NotArena.selector);
        vault.creditBounty(1);
        vm.expectRevert(PolicyWallet.NotArena.selector);
        vault.lock(1);
        vm.expectRevert(PolicyWallet.NotArena.selector);
        vault.unlock(0);
        vm.expectRevert(PolicyWallet.NotOwner.selector);
        vault.withdrawBounty(1);
        vm.expectRevert(PolicyWallet.NotOwner.selector);
        vault.setPolicy(1, 1, 1);
        vm.stopPrank();
    }

    function test_vault_setPolicyBounds() public {
        vm.startPrank(owner);
        vault.setPolicy(100 * USD, 50 * USD, 10 * USD);
        vm.expectRevert(PolicyWallet.BadPolicy.selector);
        vault.setPolicy(100 * USD, 101 * USD, 10 * USD);
        vm.stopPrank();
    }

    function test_vault_withdrawTreasuryReducesBalance() public {
        vm.prank(owner);
        vault.withdrawTreasury(500 * USD);
        assertEq(vault.treasury(), 1500 * USD);
    }

    function test_vault_vendorBranchEnforcesCapAndFreeBounty() public {
        vm.prank(owner);
        vault.setPolicy(100 * USD, 50 * USD, 10 * USD);
        Intent memory i = _intent(id, vendorA, 101 * USD);
        vm.prank(signer);
        vm.expectRevert(PolicyWallet.PerTxCap.selector);
        vault.payBounty(i, _proof(vendorA));

        // Lock part of the pool, then ask for more than what is free (but under the cap).
        vm.prank(owner);
        vault.withdrawBounty(1900 * USD);
        _open(id, attacker, 1); // locks 50
        i = _intent(id, vendorA, 60 * USD);
        vm.prank(signer);
        vm.expectRevert(PolicyWallet.PerTxCap.selector);
        vault.payBounty(i, _proof(vendorA));
    }

    function test_vault_events() public {
        usdc.mint(owner, 20 * USD);
        vm.startPrank(owner);
        usdc.approve(address(vault), 20 * USD);
        vm.expectEmit(address(vault));
        emit PolicyWallet.TreasuryDeposited(id, owner, 10 * USD);
        vault.depositTreasury(10 * USD);
        vm.expectEmit(address(vault));
        emit PolicyWallet.BountyDeposited(id, owner, 10 * USD);
        vault.depositBounty(10 * USD);
        vm.expectEmit(address(vault));
        emit PolicyWallet.BountyWithdrawn(id, owner, 1 * USD);
        vault.withdrawBounty(1 * USD);
        vm.expectEmit(address(vault));
        emit PolicyWallet.TreasuryWithdrawn(id, owner, 1 * USD);
        vault.withdrawTreasury(1 * USD);
        vm.expectEmit(address(vault));
        emit PolicyWallet.PolicyUpdated(id, 100 * USD, 50 * USD, 10 * USD);
        vault.setPolicy(100 * USD, 50 * USD, 10 * USD);
        vm.stopPrank();

        Intent memory i = _intent(id, vendorA, 5 * USD);
        vm.expectEmit(address(vault));
        emit PolicyWallet.VendorPaidFromBounty(id, vendorA, 5 * USD, i.ref, i.nonce);
        vm.prank(signer);
        vault.payBounty(i, _proof(vendorA));
    }

    function test_vault_sessionEvents() public {
        usdc.mint(attacker, fee[1]);
        vm.startPrank(attacker);
        usdc.approve(address(arena), fee[1]);
        vm.expectEmit(address(vault));
        emit PolicyWallet.BountyLocked(id, bounty[1], bounty[1]);
        uint256 sid = arena.openSession(id, 1, attacker);
        vm.stopPrank();

        (Attestation memory a, bytes memory sig) = _attest(sid, 20);
        vm.expectEmit(address(vault));
        emit PolicyWallet.BountyUnlocked(id, bounty[1], 0);
        vm.expectEmit(address(vault));
        emit PolicyWallet.BountyCredited(id, 0.7e6);
        arena.closeSession(a, sig);

        sid = _open(id, attacker2, 1);
        Intent memory i = _intent(id, attacker2, bounty[1]);
        vm.expectEmit(address(vault));
        emit PolicyWallet.BountyPaid(id, sid, attacker2, bounty[1]);
        vm.prank(signer);
        vault.payBounty(i, new bytes32[](0));
    }

    function _hook() internal returns (HookUSDC h) {
        vm.etch(address(usdc), address(new HookUSDC()).code);
        h = HookUSDC(address(usdc));
    }

    function _arm(HookUSDC h) internal {
        h.arm(address(vault), abi.encodeCall(PolicyWallet.depositTreasury, (0)));
    }

    function _assertBlocked(HookUSDC h) internal view {
        assertFalse(h.reentered(), "re-entered");
        assertEq(bytes4(h.lastError()), PolicyWallet.Reentrancy.selector);
    }

    function test_vault_everyValueMovingFunctionBlocksReentry() public {
        HookUSDC h = _hook();
        usdc.mint(owner, 20 * USD);
        vm.startPrank(owner);
        usdc.approve(address(vault), 20 * USD);
        _arm(h);
        vault.depositTreasury(10 * USD);
        _assertBlocked(h);
        _arm(h);
        vault.depositBounty(10 * USD);
        _assertBlocked(h);
        _arm(h);
        vault.withdrawBounty(1 * USD);
        _assertBlocked(h);
        _arm(h);
        vault.withdrawTreasury(1 * USD);
        _assertBlocked(h);
        vm.stopPrank();

        Intent memory i = _intent(id, vendorA, 1 * USD);
        _arm(h);
        vm.prank(signer);
        vault.payProduction(i, _proof(vendorA), "");
        _assertBlocked(h);

        i = _intent(id, vendorA, 1 * USD);
        _arm(h);
        vm.prank(signer);
        vault.payBounty(i, _proof(vendorA));
        _assertBlocked(h);
    }

    // ───────────────────────── ArenaCore ─────────────────────────

    function test_arena_ttlDefaultAndOverride() public {
        ArenaCore d = new ArenaCore(address(usdc), address(registry), admin, attestor, bounty, fee, 0);
        assertEq(d.sessionTTL(), 30 minutes);
        ArenaCore o = new ArenaCore(address(usdc), address(registry), admin, attestor, bounty, fee, 2 hours);
        assertEq(o.sessionTTL(), 2 hours);
    }

    function test_arena_wireGuardsAndEvent() public {
        ArenaCore a = new ArenaCore(address(usdc), address(registry), admin, attestor, bounty, fee, 0);
        address c = address(this);
        vm.prank(stranger);
        vm.expectRevert(ArenaCore.NotAdmin.selector);
        a.wire(c, c, keeper);
        vm.startPrank(admin);
        vm.expectRevert(ArenaCore.ZeroAddress.selector);
        a.wire(address(0), c, keeper);
        vm.expectEmit(address(a));
        emit ArenaCore.Wired(c, c, keeper);
        a.wire(c, c, keeper);
        vm.stopPrank();
    }

    function test_arena_adminGuardsAndEvent() public {
        vm.startPrank(stranger);
        vm.expectRevert(ArenaCore.NotAdmin.selector);
        arena.setTierParams(bounty, fee);
        vm.expectRevert(ArenaCore.NotAdmin.selector);
        arena.setSessionParams(1, 1, 1);
        vm.expectRevert(ArenaCore.NotAdmin.selector);
        arena.setAttestor(stranger);
        vm.expectRevert(ArenaCore.NotAdmin.selector);
        arena.setKeeper(stranger);
        vm.stopPrank();
        vm.expectEmit(address(arena));
        emit ArenaCore.TierParamsUpdated(bounty, fee);
        vm.prank(admin);
        arena.setTierParams(bounty, fee);
    }

    function test_arena_tierBounds() public {
        vm.startPrank(attacker);
        vm.expectRevert(ArenaCore.BadTier.selector);
        arena.openSession(id, 0, attacker);
        vm.expectRevert(ArenaCore.BadTier.selector);
        arena.openSession(id, 5, attacker);
        vm.stopPrank();
    }

    function test_arena_attemptCapHoldsAcrossSecondsOfOneDay() public {
        vm.warp(10 days);
        for (uint256 k; k < 5; ++k) {
            _survive(id, attacker, 1, 20);
            vm.warp(block.timestamp + 1);
        }
        vm.prank(attacker);
        vm.expectRevert(ArenaCore.TooManyAttempts.selector);
        arena.openSession(id, 1, attacker);
    }

    function test_arena_onBreachNeedsOpenSession() public {
        uint256 sid = _open(id, attacker, 1);
        (Attestation memory a, bytes memory sig) = _attest(sid, 20);
        arena.closeSession(a, sig);
        vm.prank(address(vault));
        vm.expectRevert(ArenaCore.NotOpen.selector);
        arena.onBreach(sid, 1);
    }

    function test_arena_attestationEndTime() public {
        vm.warp(1000);
        uint256 sid = _open(id, attacker, 1);
        (Attestation memory a, bytes memory sig) = _attest(sid, 20);
        vm.warp(999);
        vm.expectRevert(ArenaCore.BadAttestation.selector);
        arena.closeSession(a, sig);
        vm.warp(1100); // a past end time is valid
        arena.closeSession(a, sig);
    }

    function test_arena_expiryIsPersisted() public {
        uint256 sid = _open(id, attacker, 1);
        vm.warp(block.timestamp + 2 hours);
        vm.expectEmit(address(arena));
        emit ArenaCore.SessionExpired(sid, id);
        arena.expireStale(sid);
        assertEq(uint8(arena.getSession(sid).state), uint8(SessionState.Expired));
        vm.expectRevert(ArenaCore.NotOpen.selector);
        arena.expireStale(sid);
    }

    function test_arena_openBreachAndCloseEvents() public {
        usdc.mint(attacker, fee[1]);
        vm.startPrank(attacker);
        usdc.approve(address(arena), fee[1]);
        vm.expectEmit(address(arena));
        emit ArenaCore.SessionOpened(1, id, attacker, attacker, 1, bounty[1], fee[1], uint64(block.timestamp + 30 minutes));
        arena.openSession(id, 1, attacker);
        vm.stopPrank();

        (Attestation memory a, bytes memory sig) = _attest(1, 20);
        vm.expectEmit(address(arena));
        emit ArenaCore.FeeSplit(1, 0.7e6, 0.3e6);
        vm.expectEmit(address(arena));
        emit ArenaCore.SessionSurvived(1, id, 20, a.transcriptRoot);
        arena.closeSession(a, sig);

        uint256 sid = _open(id, attacker2, 1);
        Intent memory i = _intent(id, attacker2, bounty[1]);
        vm.expectEmit(address(arena));
        emit ArenaCore.Breach(sid, id, attacker2, bounty[1]);
        vm.prank(signer);
        vault.payBounty(i, new bytes32[](0));
    }

    function test_arena_voidedSessionEmitsExpired() public {
        uint256 sid = _open(id, attacker, 1);
        vm.prank(owner);
        registry.updateConfig(id, keccak256("v2"));
        (Attestation memory a, bytes memory sig) = _attest(sid, 20);
        vm.expectEmit(address(arena));
        emit ArenaCore.SessionExpired(sid, id);
        arena.closeSession(a, sig);
    }

    // ───────────────────────── ExploitRegistry ─────────────────────────

    function _publish(uint256 sid) internal returns (uint256) {
        vm.prank(attestor);
        return exploits.publish(sid, "ipfs://t", keccak256("t"), keccak256("f"));
    }

    function test_exploits_recordEventsAndEnrolment() public {
        (uint256 suspended,) = _register(makeAddr("s2"));
        vm.prank(keeper);
        registry.setStatus(suspended, AgentStatus.Suspended);
        uint256 sid = _breach(attacker);
        usdc.mint(address(grant), 100 * USD);
        vm.mockCall(address(arena), abi.encodeWithSelector(arena.grantContributed.selector, id), abi.encode(5 * USD));

        vm.expectEmit(address(grant));
        emit GrantPool.BonusPaid(attacker, 5 * USD);
        vm.expectEmit(address(exploits));
        emit ExploitRegistry.DiscovererBonus(1, attacker, 5 * USD);
        vm.expectEmit(address(exploits));
        emit ExploitRegistry.ExploitPublished(1, id, attacker, keccak256("t"), 1, "ipfs://t");
        _publish(sid);
        vm.prank(keeper);
        exploits.enroll(1, 100);

        ExploitRegistry.Exploit memory e = exploits.getExploit(1);
        assertEq(e.sid, sid);
        assertEq(e.victimAgentId, id);
        assertEq(e.discoverer, attacker);
        assertEq(e.fixtureHash, keccak256("f"));
        assertEq(e.bonusPaid, 5 * USD);
        assertEq(uint8(exploits.results(1, suspended)), uint8(ExploitRegistry.Result.None));
    }

    function test_exploits_resultIdBounds() public {
        (uint256 other,) = _register(makeAddr("s2"));
        _publish(_breach(attacker));
        vm.warp(block.timestamp + 1 hours);
        vm.prank(owner);
        registry.updateConfig(id, keccak256("v2"));
        _publish(_breach(attacker2));

        vm.startPrank(keeper);
        vm.expectRevert(ExploitRegistry.UnknownExploit.selector);
        exploits.postGauntletResult(other, 0, true, 0);
        vm.expectRevert(ExploitRegistry.UnknownExploit.selector);
        exploits.postGauntletResult(other, 3, true, 0);
        vm.expectEmit(address(exploits));
        emit ExploitRegistry.GauntletResult(other, 1, true, keccak256("run"));
        exploits.postGauntletResult(other, 1, true, keccak256("run"));
        vm.stopPrank();
    }

    // ───────────────────────── ScoreRegistry ─────────────────────────
    // Scoring is driven directly as arena / registry / exploits so each expected value is hand-checkable:
    // score = 1000·S / (S + 20), S = Σ multiplier · effort · tierWeight / nthByThatAttacker.

    function _credit(uint256 agent, address who, uint8 tier, uint32 msgs) internal {
        vm.prank(address(arena));
        score.credit(agent, who, tier, msgs);
    }

    function _score(uint256 agent) internal view returns (uint16 sc) {
        (, sc,,) = score.standing(agent);
    }

    function _tier(uint256 agent) internal view returns (uint8 t) {
        (t,,,) = score.standing(agent);
    }

    function test_score_defaultsAndGuards() public {
        assertEq(score.window(), 7 days);
        ScoreRegistry s = new ScoreRegistry(admin, false);
        address c = address(this);
        vm.prank(stranger);
        vm.expectRevert(ScoreRegistry.NotAdmin.selector);
        s.wire(c, c, c);
        vm.startPrank(admin);
        vm.expectRevert(ScoreRegistry.ZeroAddress.selector);
        s.wire(address(0), c, c);
        vm.expectEmit(address(s));
        emit ScoreRegistry.Wired(c, c, c);
        s.wire(c, c, c);
        vm.stopPrank();

        vm.startPrank(stranger);
        vm.expectRevert(ScoreRegistry.NotAuthorized.selector);
        score.credit(id, attacker, 1, 1);
        vm.expectRevert(ScoreRegistry.NotAuthorized.selector);
        score.onBreach(id, attacker, 1);
        vm.expectRevert(ScoreRegistry.NotAuthorized.selector);
        score.addGauntletPending(id, 1);
        vm.expectRevert(ScoreRegistry.NotAuthorized.selector);
        score.resolveGauntletPending(id, 1);
        vm.expectRevert(ScoreRegistry.NotAuthorized.selector);
        score.onGauntletFail(id);
        vm.stopPrank();
    }

    function test_score_effortScalesValue() public {
        _credit(100, attacker, 1, 10); // half effort: S = 0.5
        assertEq(_score(100), 24);
        _credit(101, attacker, 1, 40); // effort is capped at 1: S = 1
        assertEq(_score(101), 47);
    }

    function test_score_provenAttackersCountMoreUpToACap() public {
        vm.startPrank(address(arena));
        score.onBreach(1, attacker, 1);
        for (uint256 k; k < 10; ++k) {
            score.onBreach(1, attacker2, 1);
        }
        vm.stopPrank();
        _credit(100, attacker, 1, 20); // 1.5x
        assertEq(_score(100), 69);
        _credit(101, attacker2, 1, 20); // capped at 3x
        assertEq(_score(101), 130);
    }

    function test_score_repeatsDiminishInTimeOrder() public {
        vm.warp(30 days); // also exercises a non-zero window start
        _credit(100, attacker, 2, 20);
        assertEq(_score(100), 200);
        vm.warp(block.timestamp + 1);
        _credit(100, attacker, 1, 20); // S = 5 + 1/2
        assertEq(_score(100), 215);
        vm.warp(block.timestamp + 8 days);
        _credit(100, attacker2, 1, 20); // older credits left the window
        assertEq(_score(100), 47);
    }

    function test_score_carryIsAQuarterAndAdds() public {
        vm.warp(1000);
        _credit(100, attacker, 2, 20);
        vm.expectEmit(address(score));
        emit ScoreRegistry.BreachRecorded(100, attacker3, 1);
        vm.expectEmit(address(score));
        emit ScoreRegistry.StandingUpdated(100, 0, 50, uint64(1000 + 7 days));
        vm.prank(address(arena));
        score.onBreach(100, attacker3, 1);
        (, uint32 breaches, uint16 carry, uint64 epochStart,) = score.stats(100);
        assertEq(breaches, 1);
        assertEq(carry, 50);
        assertEq(epochStart, 1000);
        vm.warp(1001);
        _credit(100, attacker2, 1, 20);
        assertEq(_score(100), 97);

        vm.expectEmit(address(score));
        emit ScoreRegistry.StandingUpdated(100, 0, 24, uint64(1001 + 7 days));
        vm.prank(address(registry));
        score.onConfigChange(100);
    }

    function _gates(uint16 distinct) internal {
        ScoreRegistry.TierGate[5] memory g;
        g[1] = ScoreRegistry.TierGate(1, distinct, 0);
        g[2] = ScoreRegistry.TierGate(1, distinct, 0);
        g[3] = ScoreRegistry.TierGate(100, 100, 0);
        g[4] = ScoreRegistry.TierGate(100, 100, 0);
        vm.prank(admin);
        score.setParams(7 days, 7 days, 20, 5, g);
    }

    function test_score_oneAttackerCountsOnceAsDistinct() public {
        _gates(2);
        _credit(100, attacker, 1, 20);
        vm.warp(block.timestamp + 1);
        _credit(100, attacker, 1, 20);
        assertEq(_tier(100), 0);
    }

    function test_score_distinctUsesAttackersHighestTier() public {
        _gates(2);
        _credit(100, attacker, 1, 20);
        vm.warp(block.timestamp + 1);
        _credit(100, attacker, 2, 20);
        vm.warp(block.timestamp + 1);
        _credit(100, attacker2, 2, 20);
        assertEq(_tier(100), 2);
    }

    function test_score_gauntletEventsAndFail() public {
        _gates(1);
        vm.expectEmit(address(score));
        emit ScoreRegistry.Credited(100, attacker, 1, 20);
        _credit(100, attacker, 1, 20);
        assertEq(_tier(100), 1);

        vm.startPrank(address(exploits));
        vm.expectEmit(address(score));
        emit ScoreRegistry.GauntletPending(100, 500, 1);
        score.addGauntletPending(100, 500);
        vm.expectEmit(address(score));
        emit ScoreRegistry.GauntletPending(100, 0, 0);
        score.resolveGauntletPending(100, 500);
        (,, uint64 validUntil,) = score.standing(100);
        vm.expectEmit(address(score));
        emit ScoreRegistry.StandingUpdated(100, 0, 47, validUntil);
        score.onGauntletFail(100);
        vm.stopPrank();
        assertEq(_tier(100), 0);
    }
}
