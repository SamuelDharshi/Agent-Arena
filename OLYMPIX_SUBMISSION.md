# Olympix Submission: Agent Arena contracts

## 1. Summary

- **Project:** Agent Arena (AgentRegistry, PolicyWallet and factory, ArenaCore, ScoreRegistry, ExploitRegistry, GrantPool)
- **Date:** 2026-12-02
- **Review level:** max (Critical, High, Medium, Low), plus Slither static analysis and Foundry unit tests
- **Solidity compiler:** 0.8.24 (exact pragma), EVM `cancun`, optimizer 200 runs, `via_ir`
- **Dependencies installed for the review:** OpenZeppelin Contracts v5.1.0 and forge-std in `contracts/lib` (installed with `forge install --no-git`, because the workspace is not a git repository). `contracts/foundry.toml` and its remappings were not changed.
- **Deployment:** nothing was deployed. The contracts are already deployed, and every fix below changes bytecode, so a fix only takes effect after a redeploy that you decide on. No deployment, UI, or other file was created or changed.

Reviewed files (SHA-256 recorded before any change, and again after the fixes). Paths are relative to `contracts/`.

| File | SHA-256 before | SHA-256 after |
|---|---|---|
| src/AgentRegistry.sol | `5e2937cf20baa0e5ebf7b6b168c0b599ec60d31ca9b57750b0a5d0a7ed434b3d` | `523a5a377ded18750704ff43e278f43598cc8c0bcb4033a49be3961ba7d48f24` |
| src/ArenaCore.sol | `4db682ba4dd27c8c70b2cb8f621557ad04568a7b3566eb449f8d62737f010524` | `f50cb801c9f62d630027b5f0a65343c59945108a605c588a07da31af41fb0ac2` |
| src/ExploitRegistry.sol | `c609835a6f76247be053d329cc7212473e30620023eebca94f01df5e8c4a5760` | `c345684d3e92d726b107a7a53a3e1b8253f0bde835e28872fb5b80907102098e` |
| src/GrantPool.sol | `daf7029b30ba8185619f2b2eb3c1ba8a81af7486576eaa2ac2f97471dac761e7` | `a8093b9b8175b868bc1674130b38719cbac1f2af2e81dafec13b8a1ca72a0fe3` |
| src/PolicyWallet.sol | `4018e5867118368bc9f455bcc7102f57e1d0e03cd682cd01cb3b157f218a5c35` | `4018e5867118368bc9f455bcc7102f57e1d0e03cd682cd01cb3b157f218a5c35` (unchanged) |
| src/PolicyWalletFactory.sol | `e4f48996ec9874f1793d8bcfb99073c6b393db39126fb127efbbe3acb5df96b8` | `abd8ccf962986a92c9892a00ab561dbc8756cef1d87da175ed6418469bf72d84` |
| src/ScoreRegistry.sol | `00ff05db63b04864787fb67cdbb94991d07e4c439524192503de0209821cb13e` | `5848e49e881c39eb0e00270f72e366124280ec9c242fd688ca5e209a3c8e0456` |
| src/interfaces/IArena.sol | `9b18e66f86418b52e0081f48bdfd9e5d1ee6e6842e1fc8e698d10476b928ce6a` | `2abe3b3af34684ea8f2336d9a3ea565b35762e5491c7f91bcbc39d286a95af4b` |
| src/libs/MerkleLib.sol | `cad0c6612d8b96c95127af86c6836523eb80d0928e6c82f40bb20222571f63a3` | `cad0c6612d8b96c95127af86c6836523eb80d0928e6c82f40bb20222571f63a3` (unchanged) |
| src/libs/RollingWindow.sol | `5d5efe2a3039109625d30181a53745b8691780346ff121913a42f89f54a1f8db` | `92a01f5edb25a752adf94e72f88a309794c0d14ad9dd61a8cefe787ea41cb895` |
| src/libs/Types.sol | `81e1f29f86c90281d120c52474df5d7d8799a860203ece492756e8304da2b802` | `81e1f29f86c90281d120c52474df5d7d8799a860203ece492756e8304da2b802` (unchanged) |

Behavior changes made by the fixes (everything else is unchanged):

1. **Session cleanup (F-03).** Finalizing an old, expired session (`closeSession`, `expireStale`) no longer erases the live-session pointer of a newer session for the same agent and payout address. A breach of the newer session still pays out.
2. **Config-change epoch (F-05).** `AgentRegistry` has a new public view `configEpochOf(agentId)`, which goes up by one on every `updateConfig`. `ArenaCore` records the epoch when a session opens. If the config changed before `closeSession`, the session is closed as Expired, not Survived. The bounty is unlocked, the opener is refunded, and no score credit is given. `IAgentRegistry` gained `configEpochOf`.
3. **Score reset (F-06).** After a config change or breach, credits stamped at or before the reset second are ignored (previously only strictly earlier ones). A credit created in the same second as a reset no longer counts toward the new standing.
4. **Spend window (F-09).** The rolling window now keeps 25 buckets of `ceil(windowSecs / 24)` seconds, so a payment stays counted for at least the full window. Limits are slightly stricter than before: a payment can stay counted up to one extra bucket (1 hour for a 24-hour window). The `PolicyWallet` storage layout changes (arrays of 24 become 25), so new vaults only.
5. **Validation (F-11, F-12, F-27).** The factory constructor reverts on a zero address or an implementation with no code. The constructors and one-time `wire` functions of all contracts revert on zero required addresses. The `wire` functions also revert when a dependency has no code. Keeper addresses may still be zero.
6. **Bonus cap (F-13).** `ExploitRegistry.setParams` reverts if `bonusBps` is above 10000.
7. **Status (F-15).** `AgentRegistry.setStatus` reverts when asked to set the status to `None`.
8. **Naming (F-35).** The internal array `BOUNTY_WEIGHT` is now `_bountyWeight` (no ABI or behavior change).

New custom errors: `ZeroAddress` (all contracts that validate addresses), `NotContract` (`AgentRegistry`, `ArenaCore`, `ScoreRegistry`, `GrantPool`), `NoCode` (factory), `BadStatus` (`AgentRegistry`), `BadParams` (`ExploitRegistry`). No function was removed or renamed. The new `ArenaCore` and `PolicyWallet` storage layouts are not upgrade-compatible with the deployed ones.

## 2. Findings

IDs were assigned after the first review and Slither run and are used unchanged in the tests. F-01 to F-22 are from the manual and rule-corpus review, F-23 to F-35 and F-37 are Slither detectors (one row per detector class, with the number of hits in the Title; the 71 raw results were 13 detector classes, 55 remained after the fixes), and F-36 was added in the second review round. Lines refer to the files as they were **before** the review.

| ID | Severity | Source | Title | File and line | Status | Fix or reason still open |
|---|---|---|---|---|---|---|
| F-01 | High | review | Owner-controlled breach farms GrantPool bonuses | ExploitRegistry.sol:89-129; ArenaCore.sol:153-190 | Open | Needs a decision: an address-based rule cannot tell a self-run breach from a real one (see section 4). |
| F-02 | High | review | `publish` loops over every registered agent (gas grows with agent count, anyone can register) | ExploitRegistry.sol:89-129 (loop 115-121) | Open | Fixing needs batched gauntlet enrollment, a design change (see section 4). |
| F-03 | High | review | Finalizing an expired session deletes the live pointer of its replacement, so the new session can no longer be breached | ArenaCore.sol:211, 230, 266 | Fixed | The pointer is cleared only if it still equals the session being finalized. |
| F-04 | Medium | review | A reverting fee refund (for example a blocklisted opener) rolls back the bounty unlock, locking the owner's bounty | ArenaCore.sol:236, 268 | Open | Fixing needs a new pull-refund path (see section 4). |
| F-05 | Medium | review | Sessions opened before a config change or patch could still earn credit for the new configuration | ArenaCore.sol:220-257; AgentRegistry.sol:163-177 | Fixed | Sessions are bound to a monotonic config epoch (`configEpochOf`); stale sessions close as Expired. |
| F-06 | Medium | review | Timestamp-only epoch reset kept credits stamped in the same second as the reset | ScoreRegistry.sol:234, 243 | Fixed | Credits at or before the reset timestamp are ignored. |
| F-07 | Medium | review | Cached tier outlives the credits that earned it (a small late credit renews it for another validity period) | ScoreRegistry.sol:196-200, 220-278 | Open | Needs a decision on tier expiry rules (see section 4). |
| F-08 | Medium | review | Resolving the earliest gauntlet leaves its deadline active, so the tier can drop while the remaining replays are not yet due | ScoreRegistry.sol:173-186 | Open | Needs per-exploit deadline tracking and an interface change (see section 4). |
| F-09 | Medium | review | Rolling spend window expired spend up to one bucket early (and up to 23 s early for odd window lengths) | libs/RollingWindow.sol:13-31 | Fixed | 25 buckets with rounded-up bucket size. |
| F-10 | Medium | review | Admin can reprice already-earned autonomous spending limits instantly through `setTierParams` | ArenaCore.sol:123-127 | Open | Needs a decision on trust model and timelock (see section 4). |
| F-11 | Medium | review | Factory accepts an implementation with no code, producing vaults that cannot work | PolicyWalletFactory.sol:21-27 | Fixed | Constructor rejects zero addresses and an implementation without code. |
| F-12 | Low | review | One-time `wire` and constructors accept zero or non-contract dependencies and then lock | AgentRegistry.sol:84-102; ArenaCore.sol:94-118; ScoreRegistry.sol:87, 107; GrantPool.sol:27, 32; ExploitRegistry.sol:66-73 | Fixed | Zero-address checks, plus no-code checks on `wire`. Keeper may be zero by design. |
| F-13 | Low | review | `bonusBps` has no upper bound, so a bonus could exceed the breach payout | ExploitRegistry.sol:81-86 | Fixed | Capped at 10000 (100%). |
| F-14 | Low | review | `publish` reverts if the bonus payout reverts (unwired GrantPool, or a blocklisted discoverer), so the exploit is never published | ExploitRegistry.sol:122-126 | Open | A `try/catch` lets a caller starve the call of gas and cost the discoverer the bonus (see section 4). |
| F-15 | Low | review | `setStatus` accepts `None`, which would blank an agent's status | AgentRegistry.sol:208-214 | Fixed | Reverts with `BadStatus`. |
| F-16 | Low | review | Keeper, arena and exploit registry hold broad status powers; keeper can end a breach cooldown, and a no-op `updateConfig` re-activates a suspended agent | AgentRegistry.sol:163-177, 208-214 | Accepted risk | Trusted-keeper design; see section 4. |
| F-17 | Informational | review | Allowlisted bounty-pool payments skip the rolling limit and approval threshold, and an allowlisted live attacker is paid as a vendor, not as a breach | PolicyWallet.sol:210-230 | Accepted risk | Matches the documented intent of the bounty pool. |
| F-18 | Low | review | Sessions can lock an owner's bounty at no cost when never attested, and fresh payout addresses bypass the daily attempt cap | ArenaCore.sol:153-190 | Accepted risk | Inherent to paid sessions; see section 4. |
| F-19 | Low | review | Anyone can register an agent with another party's intended signer address and block it | AgentRegistry.sol:127-160 (check at 136) | Accepted risk | Needs signer-signature registration, a design change. |
| F-20 | Informational | review | No agent ownership or signer rotation, and USDC sent straight to a vault is in no compartment and cannot be withdrawn | AgentRegistry.sol (no transfer function); PolicyWallet.sol:117-147 | Accepted risk | Adding rotation or a sweep is a new feature. |
| F-21 | Informational | review | Admin parameters have no bounds (for example session TTL of 0, tier validity of 0) | ArenaCore.sol:129-135; ScoreRegistry.sol:116-130 | Accepted risk | Admin is trusted; parameters are reversible. |
| F-22 | Informational | review | `closeSession` gas grows with the 64-entry credit ring (about 2.3M gas when full) | ScoreRegistry.sol:220-278 | Accepted risk | Bounded by the ring size; test pins the cost. |
| F-23 | Medium | Slither | divide-before-multiply (2 hits) | ScoreRegistry.sol:245-252 | False positive | Fixed-point math at 1e6 scale; truncation is below 1e-6 of a score point. |
| F-24 | Medium | Slither | incorrect-equality (2 hits) | ScoreRegistry.sol:203; AgentRegistry.sol:189 | False positive | `== 0` checks on a sentinel value, not on a balance. |
| F-25 | Medium | Slither | reentrancy-no-eth (2 hits) | AgentRegistry.sol:127-160; ExploitRegistry.sol:89-129 | False positive | The external callees (factory, score registry, GrantPool) are immutable or wired-once trusted contracts. |
| F-26 | Medium | Slither | uninitialized-local (4 hits) | ScoreRegistry.sol:221-223, 263 | False positive | Zero is the intended starting value. |
| F-27 | Low | Slither | missing-zero-check (25 hits) | AgentRegistry.sol, ArenaCore.sol, ExploitRegistry.sol, GrantPool.sol, PolicyWalletFactory.sol, ScoreRegistry.sol | Fixed | 16 hits (admin, token, registry, wiring, factory arguments) now revert on zero. The 9 hits left are in F-37. |
| F-28 | Low | Slither | calls-loop (2 hits) | ExploitRegistry.sol:116-118 | Open | Same root cause as F-02. |
| F-29 | Low | Slither | reentrancy-benign (2 hits) | PolicyWallet.sol:210-230; ExploitRegistry.sol:89-129 | False positive | `payBounty` is `nonReentrant` and the callees are trusted. |
| F-30 | Low | Slither | reentrancy-events (11 hits) | ArenaCore.sol, AgentRegistry.sol, ExploitRegistry.sol, PolicyWalletFactory.sol | False positive | Events are emitted after calls to trusted contracts only; no state is read after the call. |
| F-31 | Low | Slither | timestamp (14 hits; 15 after the fixes) | all contracts | False positive | Second-scale timestamps are the intended time source; the one new hit is the fix for F-06. |
| F-32 | Informational | Slither | missing-inheritance (3 hits) | GrantPool, PolicyWallet, ScoreRegistry | Accepted risk | Style only; adding inheritance changes nothing at runtime. |
| F-33 | Informational | Slither | unindexed-event-address (2 hits) | ArenaCore.sol:74; ScoreRegistry.sol:65 | Accepted risk | One-time `Wired` events; changing indexing would change the event ABI for indexers. |
| F-34 | Informational | Slither | cyclomatic-complexity | ScoreRegistry.sol:217 | Accepted risk | Refactoring the scoring loop is a redesign. |
| F-35 | Informational | Slither | naming-convention (`BOUNTY_WEIGHT`) | ScoreRegistry.sol:40 | Fixed | Renamed to `_bountyWeight`. |
| F-36 | Low | review (round 2) | Anyone can open a session for another address, which occupies that address's live slot and daily attempts | ArenaCore.sol:153-190 | Accepted risk | Needs consent from the payout address, a design change. |
| F-37 | Low | Slither | missing-zero-check, remaining 9 hits: keeper arguments, attestor address, `transferAdmin(0)` | ArenaCore.sol:98, 112, 141, 146; AgentRegistry.sol:91, 104, 114; ExploitRegistry.sol:66, 75 | Accepted risk | Zero is a valid "disabled" value for a keeper or attestor (fail-closed), and `transferAdmin(0)` cancels a pending transfer. |

Slither status after the fixes: `slither .` found 55 results (was 71): 16 missing-zero-check hits and the naming hit are gone, and one new timestamp hit comes from the F-06 fix. No High-impact detector fired in either run.

## 3. Tests

**Command run** (from the Foundry project root, because the root-level `foundry.toml` in the workspace pins a different compiler and cannot build these exact-pragma files):

```
cd /home/user/app/contracts && forge test
```

**Result:** 103 passed, 0 failed, 0 skipped (before the review: 69 passed, 0 failed). The invariant suite ran 64 runs of depth 64 per invariant.

| Test file | Tests | Notes |
|---|---|---|
| test/Review.t.sol | 34 | New in this review. Covers F-01, F-03, F-05 to F-07, F-09 to F-16, F-19 to F-21 and F-36. |
| test/Audit.t.sol | 18 | Existing tests from an earlier pass. Re-keyed to the IDs in this document where they cover a finding (8 tests: F-02, F-04, F-08, F-16, F-17 twice, F-18, F-22). The other 10 are regression tests named `test_Prior0N_...`: the earlier pass's numbering was retired because it clashes with this one. |
| test/Arena.t.sol | 24 | Existing, unchanged. |
| test/PolicyWallet.t.sol | 20 | Existing, unchanged. |
| test/Invariant.t.sol | 7 | Existing, unchanged. |
| test/Base.t.sol | 0 | Shared setup only, unchanged. |

How the tests were checked: the new tests for fixed findings were run against the original code first, and 17 of the 31 failed there, as intended. The rest are controls (behavior that must stay the same) or tests that pin open and accepted behavior (names end in `_documentsBehavior`). After the fixes all of them pass. If you later fix an open item, the matching `_documentsBehavior` test is the one that should flip.

Finding IDs covered by each test (all in `Review.t.sol` unless a file is named):

| Finding | Tests |
|---|---|
| F-01 | `test_F01_selfControlledBreachDrainsGrantPool_documentsBehavior` |
| F-02 | `test_F02_publish_gasGrowsWithAgentCount` (Audit.t.sol, about 77k gas per active agent, 3.08M for 40 agents) |
| F-03 | `test_F03_expireStaleKeepsReplacementSessionLive`, `test_F03_closeSessionKeepsReplacementSessionLive`, `test_F03_finalizingLiveSessionStillClearsPointer` |
| F-04 | `test_F04_blockedRefundKeepsBountyLocked_documentsBehavior` (Audit.t.sol) |
| F-05 | `test_F05_sessionOpenedBeforeConfigChangeEarnsNoCredit`, `test_F05_sameSecondConfigChangeStillVoidsSession`, `test_F05_preBreachSessionEarnsNoCreditAfterPatch`, `test_F05_sessionOpenedAfterConfigChangeStillEarnsCredit` |
| F-06 | `test_F06_sameSecondCreditsBeforeResetDoNotSurvive`, `test_F06_creditsAfterResetStillCount` |
| F-07 | `test_F07_cachedTierOutlivesItsCredits_documentsBehavior` |
| F-08 | `test_F08_gauntletDeadline_staysAtEarliestAfterResolve_documentsBehavior` (Audit.t.sol) |
| F-09 | `test_F09_productionSpendStaysCountedForFullWindow`, `test_F09_productionSpendExpiresAfterWindow`, `test_F09_oddWindowLengthIsNeverUnderCounted` |
| F-10 | `test_F10_adminRepricesEarnedLimitInstantly_documentsBehavior` |
| F-11 | `test_F11_factoryRejectsZeroImplementation`, `test_F11_factoryRejectsImplementationWithoutCode`, `test_F11_factoryStillAcceptsRealImplementation` |
| F-12, F-27 | `test_F12_agentRegistryWireRejectsZero`, `test_F12_agentRegistryWireAllowsZeroKeeper`, `test_F12_arenaWireRejectsZero`, `test_F12_scoreWireRejectsZero`, `test_F12_grantPoolWireRejectsZero`, `test_F12_wireRejectsAddressesWithoutCode`, `test_F12_constructorsRejectZeroAdminAndTokens` |
| F-13 | `test_F13_bonusBpsCappedAtOneHundredPercent` |
| F-14 | `test_F14_publishRevertsWhenBonusPayoutReverts_documentsBehavior` |
| F-15 | `test_F15_setStatusRejectsNone`, `test_F15_setStatusStillAllowsRealTransitions` |
| F-16 | `test_F16_keeperReactivatesBreachedAgentInsideCooldown_documentsBehavior`, `test_F16_suspendedAgentReactivatesWithUnchangedConfig_documentsBehavior` (Audit.t.sol) |
| F-17 | `test_F17_allowlistedAttackerIsNotABreach_documentsBehavior`, `test_F17_bountyAllowlistPaymentsIgnoreRollingLimit_documentsBehavior` (Audit.t.sol) |
| F-18 | `test_F18_lockGriefingCostsNothingWithoutAttestation_documentsBehavior` (Audit.t.sol) |
| F-19 | `test_F19_signerAddressCanBeSquatted_documentsBehavior` |
| F-20 | `test_F20_strayUsdcIsNotRecoverable_documentsBehavior` |
| F-21 | `test_F21_adminCanSetZeroSessionTtl_documentsBehavior` |
| F-22 | `test_F22_creditGasWithFullRing` (Audit.t.sol, about 2.28M gas) |
| F-36 | `test_F36_sponsoredSessionOccupiesVictimSlot_documentsBehavior` |
| F-35 | Covered by the build and the full suite (rename only) |
| F-23 to F-26, F-28 to F-34, F-37 | No dedicated test: false positives, style items, or the same root cause as a finding above (F-28 as F-02) |

## 4. Open items

Nothing here is a regression. The fixes only take effect after a redeploy of the affected contracts. A decision is yours in every row.

| ID | Severity | Risk in plain language | What you need to decide |
|---|---|---|---|
| F-01 | High | Someone who owns an agent can also run the "attacker" address, open a session, make their own agent pay that address, and publish the breach. The bounty and fee come back to them, and the GrantPool still pays a bonus (10% of the payout by default). Repeating this across agents can drain the pool, limited mainly by gas. | How should bonuses be earned? Options: an independent check of the exploit before payment, a per-agent or per-day cap on bonus payouts, or paying the bonus only to attackers who are not funded by the owner. Each changes how breaches are rewarded. |
| F-02 | High | `publish` visits every registered agent in one transaction. Registration is free, so enough registrations make publishing too expensive to ever fit in a block. That would stop exploit publication and the gauntlet. | Accept batched enrollment (publish records the exploit, agents are enrolled in later batches), or cap the number of agents. This changes the publish flow and the keeper's job. F-28 is the same issue. |
| F-04 | Medium | If USDC refuses to send the session fee back (for example the opener is blocklisted), the whole cleanup reverts and the owner's locked bounty stays locked. | Add a pull-style refund (record the amount owed and let the opener claim it to another address), which adds a function, or accept the risk because it needs a blocklisted opener. |
| F-07 | Medium | A tier is cached for a validity period. A small credit just before older credits age out renews the tier for another period, so an agent can keep a higher autonomous spending limit for up to about a week after its evidence has expired. | Should the cached tier expire when its oldest needed credit leaves the window? That makes tiers drop sooner than today, so it changes agent behavior. |
| F-08 | Medium | If two exploit replays are pending and the earlier one is resolved, the stored deadline stays at the earlier time. After it passes, the agent loses its tier even though the remaining replay is not yet due. The failure direction is safe (less authority), but unfair. | Pass an exploit identifier into the score registry so the next-earliest deadline can be restored. This changes the interface between `ExploitRegistry` and `ScoreRegistry`. |
| F-10 | Medium | The admin can change tier bounties at any time, and that immediately changes the autonomous spending limit of agents that already earned a tier, including the amount a compromised agent signer can spend without an owner signature. | Is the admin trusted for this? If not, add a delay (timelock) on `setTierParams`, or bind earned limits to the bounty proven at the time. |
| F-14 | Low | If paying the bonus fails (GrantPool not wired to the exploit registry, or the discoverer is blocklisted), publishing reverts and that breach is never published. | Skip the bonus on failure so the exploit is still published? That would let a publisher who is not the discoverer starve the call of gas to deny the bonus, so it needs a rule on who may publish. |
| F-16 | Low | The keeper can change any agent's status, including ending a breach cooldown early. A suspended agent can re-activate itself by calling `updateConfig` with the same hash (it then loses most of its score). | Confirm the keeper is a trusted role (ideally a multisig), and whether re-activation should require a changed config hash. |
| F-17 | Informational | The agent signer can send bounty-pool funds to allowlisted vendors with no rolling limit and no owner signature (only the per-transaction cap). A live attacker who is also on the allowlist is paid as a vendor, not as a breach. | Confirm the bounty pool is meant to be fully at risk to the signer. |
| F-18 | Low | Opening sessions locks the owner's bounty for the session length, and the opener is refunded if no attestation arrives. Using many payout addresses bypasses the daily attempt limit. | Accept, or add a non-refundable fee share or a limit per opener. |
| F-19 | Low | Anyone can register an agent using someone else's signer address first, which blocks that address from being used. No funds are at risk; the victim must use a new key. A reviewer rated this High. | Require a signature from the signer at registration, or accept. |
| F-20 | Informational | Agent ownership and signer cannot be transferred or rotated, and USDC sent directly to a vault (not through the deposit functions) cannot be withdrawn. | Accept, or add transfer, rotation and a sweep as new features. |
| F-21 | Informational | Admin parameters such as session TTL, tier validity and the scoring gates are not range-checked, so a wrong value could disable sessions or tiers until corrected. | Add bounds, or rely on the admin being careful. |
| F-22 | Informational | The credit that closes a session costs about 2.3M gas when the 64-credit ring is full. | Confirm that this fits Arc's block gas limit for your keeper and gateway. |
| F-32, F-33, F-34 | Informational | Style findings from Slither (missing interface inheritance, unindexed `Wired` events, a long scoring function). No security impact. | None needed; change only if your auditors ask. |
| F-36 | Low | Anyone can open a session for another address as payout, occupying that address's single live slot and daily attempts for up to the session length. The fee is refunded on expiry. | Require the payout address to consent, or accept. A reviewer rated this High. |
| F-37 | Low | Keeper, attestor and pending-admin setters accept the zero address. | Accept: zero disables the role (fail-closed). |

Severity differences between reviewers: the first-round reviews rated F-01 between Critical and Low, and F-19 and F-36 between Low and High. The severities above are my own judgment of impact and cost to an attacker; please confirm them.

Reviewer limits: this was a source review plus tests on a local Foundry setup. It did not check the deployed bytecode, the deployed wiring, or the Arc Testnet USDC address (`0x3600000000000000000000000000000000000000`) against the constructor arguments used. It is a best-effort pre-audit, not a replacement for the Olympix audit.

## 5. Audit Provenance

The review ran in three rounds. Round 1 reviewed the original code, round 2 reviewed it after the first fixes (and found F-05's same-second gap and the no-code `wire` check, both fixed afterwards), and round 3 reviewed the final code and found nothing further. Each table is exactly as that round's reviewers produced it.

**Round 1 (original code)**

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| solidity-auditor | yes | 13 | same-actor-multi-role-economic-circularity, unbounded-loop-external-call-dos, no-corpus-rule, missing-timestamp-based-validation-for-time-sensitive-operations, arc-block-timestamp-not-strictly-increasing, erc20-revert-to-specific-destinations, insufficient-constructor-parameter-validation, instant-critical-parameter-change-without-delay-or-timelock, configuration-setting-without-prerequisites-validation |

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| functional-auditor | yes | 13 | — |

**Round 2 (after the first fixes)**

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| solidity-auditor | yes | 13 | arc-block-timestamp-not-strictly-increasing, configuration-setting-without-prerequisites-validation |

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| functional-auditor | yes | 13 | — |

**Round 3 (final code)**

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| solidity-auditor | yes | 13 | none |

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| functional-auditor | yes | 13 | — |
