/** Read-only: Arc testnet balances, deployed code, and a dedicated Sui testnet key for Walrus storage (created once). */
import { appendFileSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { formatUnits } from "viem";
import { Ed25519Keypair } from "@mysten/sui/keypairs/ed25519";
import { env, loadDeployment } from "../packages/shared/src/node";
import { account, publicClient } from "./lib";

async function main() {
  const dep = loadDeployment();
  console.log("chain", await publicClient.getChainId());
  for (const k of ["DEPLOYER_KEY", "GATEWAY_ATTESTOR_KEY", "KEEPER_KEY"]) {
    const a = account(k).address;
    console.log(k, a, formatUnits(await publicClient.getBalance({ address: a }), 18), "USDC");
  }
  for (const k of ["registry", "exploits", "grantPool", "arena"] as const) {
    console.log(k, ((await publicClient.getCode({ address: dep[k] })) ?? "0x").length, "hex chars of code");
  }
  const envPath = join(__dirname, "..", ".env");
  let key = env.optional("MORSE_PRIVATE_KEY") ?? /^MORSE_PRIVATE_KEY=(.+)$/m.exec(readFileSync(envPath, "utf8"))?.[1];
  if (!key) {
    key = new Ed25519Keypair().getSecretKey();
    appendFileSync(envPath, `\nMORSE_PRIVATE_KEY=${key}\n`);
    console.log("created MORSE_PRIVATE_KEY in .env (gitignored)");
  }
  console.log("sui address", Ed25519Keypair.fromSecretKey(key).toSuiAddress());
}
void main();
