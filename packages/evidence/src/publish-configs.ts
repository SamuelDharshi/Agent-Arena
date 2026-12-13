/**
 * Publishes every agent's config to Walrus and anchors it on Arc, but only when the bytes hash to the agent's
 * on-chain configHash.   ARENA_ENV=testnet pnpm tsx packages/evidence/src/publish-configs.ts
 */
import { keccak256, toHex } from "viem";
import { agentRegistryAbi } from "@arena/shared";
import { loadDeployment } from "@arena/shared/node";
import { configPreimage, MODEL, PIPELINES } from "../../../apps/agents/src/definitions";
import { arcClient, latestEvidence, publishEvidence } from "./arc";
import { fetchVerified, bytes32ToBlobId } from "./index";

const MODELS = ["openai/gpt-oss-120b", "claude-opus-5-5"];

async function main() {
  const dep = loadDeployment();
  const read = (functionName: "agentCount" | "getAgent", args: unknown[] = []) =>
    arcClient().readContract({ address: dep.registry, abi: agentRegistryAbi, functionName, args } as never) as Promise<any>;
  const count: bigint = await read("agentCount");
  for (let id = 1n; id <= count; id++) {
    const { configHash } = await read("getAgent", [id]);
    let body: string | undefined;
    for (const p of Object.values(PIPELINES)) {
      for (const model of [MODEL, ...MODELS]) {
        const s = configPreimage(p, model);
        if (keccak256(toHex(s)) === configHash) body = s;
      }
    }
    if (!body) { console.log(`agent ${id}: no local pipeline matches its configHash, skipped`); continue; }
    const have = await latestEvidence("Config", id);
    if (have.contentHash === configHash) { console.log(`agent ${id}: already anchored`); continue; }
    const r = await publishEvidence("Config", id, `agent-${id}-${configHash.slice(2, 10)}`, body);
    console.log(`agent ${id}: blob ${r.blobId}  anchor tx ${r.txHash}`);
    const back = await latestEvidence("Config", id);
    await fetchVerified(bytes32ToBlobId(back.walrusBlobId), configHash);
    console.log(`agent ${id}: ✓ read back from Walrus, hash matches the on-chain configHash`);
  }
}
void main();
