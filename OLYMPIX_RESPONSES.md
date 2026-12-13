# Agent Arena: responses to the Olympix results

Scanned commit: `f983454`. The contracts on Arc mainnet run the earlier code (`51de25d`).

**Status:** the fixes below were made after the scan of commit `f983454` and are on `main` at `d32208b`. They pass our tests (149 of 149) but are not deployed; Arc mainnet still runs commit `51de25d`.

## 1. BugPoCer findings (23 issues)

| # | Severity | Issue | Verdict | Response |
|---|---|---|---|---|
| 4.1.1 | High | Sybil self-breach drains GrantPool | True positive | **Fixed.** A bonus is now capped by what the breached agent has itself paid into the GrantPool from survived fees, minus bonuses already drawn against it. An agent with no survived sessions draws nothing. Residual: an owner can still stage a breach to draw back that agent's own contributions, including fees paid by genuine attackers. |
| 4.2.1 | Medium | Unbounded loop in `publish` | True positive | **Fixed.** `publish` no longer loops over agents. The keeper enrolls them in batches with `enroll(exploitId, limit)`. |
| 4.2.2 | Medium | Blocklisted opener freezes locked bounty | True positive | **Fixed.** A refund that cannot be delivered is recorded and claimed with `claimRefund`; the bounty unlocks either way. |
| 4.2.3 | Medium | Breach pays less than the locked bounty | True positive | **Fixed.** A breach pays the full locked bounty. |
| 4.2.4 | Medium | Vault as payout strands USDC | True positive | **Fixed.** `openSession` rejects the agent's vault as payout. |
| 4.2.5 | Medium | Reverting bonus transfer blocks publish | True positive | **Fixed.** A failing bonus transfer no longer reverts publication; the discoverer can retry with `claimBonus`. |
| 4.2.6 | Medium | `setStatus` allows any transition | Design decision, with hardening | **Hardened.** The arena can only set Breached; the exploit registry and keeper can only set Suspended. Only `updateConfig` reactivates. |
| 4.2.7 | Medium | Vendor branch skips daily limit and co-sign | Design decision | The bounty pool is at-risk money. The spec allows in-session vendor payments to allowlisted addresses, limited by `perTxCap`. |
| 4.2.8 | Medium | Early attestation preempts a live breach | Design decision | Before expiry our gateway only ends a session at the request of a session participant, who is giving up their own attempt. The attestor is trusted. |
| 4.2.9 | Medium | Expiry refund preempts a valid attestation | Design decision | Expiry after the grace period is the liveness fallback if the gateway is down. The gateway and keeper have that window to close first. |
| 4.2.10 | Medium | Publisher supplies unverified exploit content | True positive | **Fixed.** Only the gateway attestor can publish. |
| 4.2.11 | Medium | Cheap self-breach forces a global gauntlet | True positive | **Partly fixed.** The self-funded bonus and the publish gas cost are fixed (4.1.1, 4.2.1). A published cheap self-breach still makes other agents replay it. |
| 4.3.1 | Low | Free bounty lock griefing | True positive | **Not fixed.** A simple cap on locked bounty would let an attacker fill the cap and shut other attackers out, so we have not chosen a design yet. |
| 4.3.2 | Low | Gauntlet deadline not advanced on resolve | True positive | **Fixed.** Deadlines are tracked per replay and the standing follows the earliest one still pending. |
| 4.3.3 | Low | Credit ring flush drops a tier | True positive | **Fixed.** Sessions below the minimum effort take no ring slot. |
| 4.3.4 | Low | `updateConfig` lifts a suspension | True positive | **Fixed.** Reactivating a non-Active agent requires a different config hash. The contract cannot check that the change is meaningful. |
| 4.3.5 | Low | Signer squatting | True positive | **Partly fixed.** A squatted signer can free itself with `renounceSigner`. Registration still does not require the signer's signature. |
| 4.3.6 | Low | Third-party session slot squatting | Accepted risk | The squatter pays the fee up front and can only block one (agent, payout) pair for the session length. |
| 4.3.7 | Low | Mid-session allowlisting turns a breach into a vendor payment | True positive | **Fixed.** An allowlist change applied after a session opened does not apply to that session's payout address. |
| 4.3.8 | Low | Gauntlet window can be zero or very short | True positive (admin only) | **Fixed.** The gauntlet window must be between 1 hour and 7 days. |
| 4.3.9 | Low | Unchecked parameters can cause overflow reverts | True positive (admin only) | **Fixed.** Range checks on score window and validity, and on session TTL, grace and daily limit. |
| 4.3.10 | Low | `wire` does not check back-references | Design decision | Wiring is done once by our deploy script and verified after deployment. |
| 4.3.11 | Low | USDC sent directly to a vault is unrecoverable | Accepted risk | Deposits go through the deposit functions. We are not adding a sweep function, which would widen owner powers. |

## 2. Mutation testing

Your run: 232 of 354 mutants killed (66%), 122 survived.

We added 37 tests in `contracts/test/Mutation.t.sol`, mainly for events, access control, reentrancy guards and scoring arithmetic. No contract code changed for those tests; the mutants were generated from the scanned code.

Re-running your 122 survivors against the new tests: at least 113 are now killed. Seven of the others make no observable difference in behaviour (six are `memory`/`storage` swaps on values that are only read, and one changes which of an attacker's credits is picked without changing the result).
