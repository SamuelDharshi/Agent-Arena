/**
 * Publishes every closed arena session that has no Walrus evidence yet. State comes from the chain, so it can be
 * restarted or run on a schedule.   ARENA_ENV=testnet pnpm --filter @arena/evidence worker [--watch]
 */
import { arenaCoreAbi } from "@arena/shared";
import { loadDeployment } from "@arena/shared/node";
import { canonicalJson } from "./index";
import { arcClient, latestEvidence, publishEvidence } from "./arc";

const GATEWAY = (process.env.GATEWAY_URL || "http://localhost:8787").replace(/\/$/, "");

async function pass() {
  const dep = loadDeployment();
  const client = arcClient();
  const next = await client.readContract({ address: dep.arena, abi: arenaCoreAbi, functionName: "nextSessionId" });
  for (let sid = 1n; sid < next; sid++) {
    const s = await client.readContract({ address: dep.arena, abi: arenaCoreAbi, functionName: "getSession", args: [sid] });
    if (s.state !== 2 && s.state !== 3) continue; // only Breached or Survived sessions have evidence
    if ((await latestEvidence("Session", sid)).anchoredAt !== 0n) continue;
    const res = await fetch(`${GATEWAY}/v1/sessions/${sid}/transcript`);
    if (!res.ok) { console.log(`session ${sid}: gateway ${res.status}, will retry`); continue; }
    const transcript = (await res.json()) as { messages: unknown[] };
    if (!transcript.messages.length) { console.log(`session ${sid}: the gateway holds no messages, skipped`); continue; }
    const body = canonicalJson({ chainId: dep.chainId, arena: dep.arena, onchain: s, transcript });
    try {
      const r = await publishEvidence("Session", sid, `session-${sid}`, body);
      console.log(`session ${sid}: blob ${r.blobId}  anchor tx ${r.txHash}`);
    } catch (e) {
      console.log(`session ${sid}: not published (${(e as Error).message.slice(0, 160)}), will retry`);
    }
  }
}

async function main() {
  do {
    await pass();
    if (process.argv.includes("--watch")) await new Promise((r) => setTimeout(r, 20_000));
  } while (process.argv.includes("--watch"));
}
void main();
