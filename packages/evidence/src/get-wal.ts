/** Swaps testnet SUI for testnet WAL on the Walrus exchange. Usage: tsx src/get-wal.ts [sui] */
import "@arena/shared/node";
import { TESTNET_WALRUS_PACKAGE_CONFIG } from "@mysten/walrus";
import { Transaction } from "@mysten/sui/transactions";
import { suiContext } from "./index";

async function main() {
  const { client, keypair } = suiContext();
  const exchangeId = TESTNET_WALRUS_PACKAGE_CONFIG.exchangeIds[0];
  const { object } = await client.core.getObject({ objectId: exchangeId });
  const pkg = object.type.split("::")[0];
  const mist = BigInt(Math.floor(Number(process.argv[2] || 0.2) * 1e9));
  const tx = new Transaction();
  const [sui] = tx.splitCoins(tx.gas, [mist]);
  const wal = tx.moveCall({ target: `${pkg}::wal_exchange::exchange_all_for_wal`, arguments: [tx.object(exchangeId), sui] });
  tx.transferObjects([wal], keypair.toSuiAddress());
  const res = await client.signAndExecuteTransaction({ transaction: tx, signer: keypair });
  console.log(JSON.stringify(res.Transaction?.status ?? res.FailedTransaction?.status));
  console.log((await client.core.listBalances({ owner: keypair.toSuiAddress() })).balances);
}
void main();
