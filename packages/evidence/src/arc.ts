/** Arc side: anchor a stored blob with the publisher key and read records back. */
import { readFileSync } from "node:fs";
import { createPublicClient, createWalletClient, http, type Address, type Hex } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { chainFor, evidenceAnchorAbi, RECEIPT_TIMEOUT_MS } from "@arena/shared";
import { deploymentPath, env } from "@arena/shared/node";
import { blobIdToBytes32, store, type Collection, type Stored } from "./index";

export const Kind = { Session: 1, Exploit: 2, Config: 3, Decisions: 4 } as const;
export type KindName = keyof typeof Kind;
const COLLECTION: Record<KindName, Collection> = { Session: "sessions", Exploit: "exploits", Config: "agents", Decisions: "decisions" };

export function evidenceDeployment(): { anchor: Address; unlock: Address; startBlock: number } {
  return JSON.parse(readFileSync(deploymentPath(env.chainId).replace(/\.json$/, ".evidence.json"), "utf8"));
}

const transport = () => http(env.rpcUrl, { retryCount: 6, retryDelay: 1500 });
export const arcClient = () => createPublicClient({ chain: chainFor(env.chainId, env.rpcUrl), transport: transport() });

export async function latestEvidence(kind: KindName, subjectId: bigint) {
  return arcClient().readContract({
    address: evidenceDeployment().anchor, abi: evidenceAnchorAbi, functionName: "latest", args: [Kind[kind], subjectId],
  });
}

/** Store on Walrus, then anchor on Arc. Skips the upload when the same bytes are already anchored. */
export async function publishEvidence(kind: KindName, subjectId: bigint, name: string, body: string): Promise<Stored & { txHash: Hex }> {
  const stored = await store(COLLECTION[kind], name, body);
  const chain = chainFor(env.chainId, env.rpcUrl);
  const wallet = createWalletClient({ account: privateKeyToAccount(env.key("GATEWAY_ATTESTOR_KEY")), chain, transport: transport() });
  const txHash = await wallet.writeContract({
    address: evidenceDeployment().anchor, abi: evidenceAnchorAbi, functionName: "anchor",
    args: [Kind[kind], subjectId, blobIdToBytes32(stored.blobId), stored.contentHash],
  });
  const r = await arcClient().waitForTransactionReceipt({ hash: txHash, timeout: RECEIPT_TIMEOUT_MS });
  if (r.status !== "success") throw new Error(`anchor reverted (${txHash})`);
  return { ...stored, txHash };
}
