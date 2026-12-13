/**
 * Deploys EvidenceAnchor + ExploitUnlock next to an existing Arena deployment (nothing is redeployed) and writes
 * deployments/<chainId>.evidence.json.   ARENA_ENV=testnet pnpm tsx scripts/deploy-evidence.ts
 */
import { existsSync, writeFileSync } from "node:fs";
import type { Abi, Address, Hex } from "viem";
import { evidenceAnchorAbi, EvidenceAnchorBytecode } from "../packages/shared/src/abi/EvidenceAnchor";
import { exploitUnlockAbi, ExploitUnlockBytecode } from "../packages/shared/src/abi/ExploitUnlock";
import { deploymentPath, loadDeployment } from "../packages/shared/src/node";
import { account, publicClient, waitOk, wallet } from "./lib";

async function main() {
  const dep = loadDeployment();
  const out = deploymentPath(dep.chainId).replace(/\.json$/, ".evidence.json");
  if (existsSync(out) && !process.argv.includes("--force")) return console.log(`already deployed: ${out}`);
  const chainId = await publicClient.getChainId();
  if (chainId !== dep.chainId || chainId !== 5042002) throw new Error(`testnet only (RPC is chain ${chainId})`);

  const deployer = wallet("DEPLOYER_KEY");
  async function deploy(name: string, abi: Abi, bytecode: Hex, args: unknown[]): Promise<Address> {
    const r = await waitOk(await deployer.deployContract({ abi, bytecode, args }), `deploy ${name}`);
    console.log(`    ${name} @ ${r.contractAddress}`);
    return r.contractAddress!;
  }
  const admin = deployer.account.address;
  const publisher = account("GATEWAY_ATTESTOR_KEY").address;
  const startBlock = Number(await publicClient.getBlockNumber());
  const anchor = await deploy("EvidenceAnchor", evidenceAnchorAbi, EvidenceAnchorBytecode, [admin, publisher]);
  const unlock = await deploy("ExploitUnlock", exploitUnlockAbi, ExploitUnlockBytecode, [
    dep.usdc, dep.registry, dep.exploits, anchor, dep.grantPool, admin,
  ]);
  writeFileSync(out, JSON.stringify({ chainId, anchor, unlock, publisher, startBlock }, null, 2));
  console.log(`written to ${out}`);
}
void main();
