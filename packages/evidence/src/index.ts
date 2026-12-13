/** Walrus evidence store (through Morse) and the Walrus <-> Arc encoding used by EvidenceAnchor. */
import { readFileSync, writeFileSync, existsSync } from "node:fs";
import { join } from "node:path";
import {
  addEntry, createCollection, createPublication, KeypairAdapter, morseConfig,
  toBlobObjectId, toPublicationId, toPublisherCapId,
} from "@arcadiasystems/morse-sdk";
import { SuiGrpcClient } from "@mysten/sui/grpc";
import { Ed25519Keypair } from "@mysten/sui/keypairs/ed25519";
import { keccak256, type Hex } from "viem";
import { WalrusClient } from "@mysten/walrus";
import { REPO_ROOT } from "@arena/shared/node";

export const COLLECTIONS = ["agents", "sessions", "exploits", "decisions"] as const;
export type Collection = (typeof COLLECTIONS)[number];
export const UPLOAD_RELAY = process.env.WALRUS_UPLOAD_RELAY || "https://upload-relay.testnet.walrus.space";
export const AGGREGATOR = "https://aggregator.walrus-testnet.walrus.space";
const EPOCHS = Number(process.env.WALRUS_EPOCHS || 30); // testnet epochs are one day
const SPACE_FILE = join(REPO_ROOT, "deployments", "walrus.testnet.json");

export interface Space { publicationId: string; publisherCapId: string; ownerCapId: string }

/** Deterministic JSON (sorted keys, bigint as string) so anyone can recompute the hash. */
export function canonicalJson(value: unknown): string {
  return JSON.stringify(value, (_k, v) => {
    if (typeof v === "bigint") return v.toString();
    if (v && typeof v === "object" && !Array.isArray(v)) {
      return Object.fromEntries(Object.keys(v).sort().map((k) => [k, (v as Record<string, unknown>)[k]]));
    }
    return v;
  });
}

/** A Walrus blob id is 32 bytes written as base64url; on Arc it is stored as those bytes. */
export const blobIdToBytes32 = (id: string): Hex => `0x${Buffer.from(id, "base64url").toString("hex")}`;
export const bytes32ToBlobId = (b: Hex): string => Buffer.from(b.slice(2), "hex").toString("base64url");
export const blobUrl = (blobId: string) => `${AGGREGATOR}/v1/blobs/${blobId}`;

export function suiContext() {
  const key = process.env.MORSE_PRIVATE_KEY;
  if (!key) throw new Error("Missing env var MORSE_PRIVATE_KEY");
  const config = morseConfig({ network: "testnet" });
  const client = new SuiGrpcClient({ network: "testnet", baseUrl: config.rpcUrl });
  const keypair = Ed25519Keypair.fromSecretKey(key);
  const adapter = KeypairAdapter.fromSecretKey(key, client);
  return { config, client, keypair, adapter };
}

export function loadSpace(): Space | null {
  return existsSync(SPACE_FILE) ? (JSON.parse(readFileSync(SPACE_FILE, "utf8")) as Space) : null;
}

/** Creates the publication and its four collections once; later calls reuse them. */
export async function ensureSpace(): Promise<Space> {
  const found = loadSpace();
  if (found) return found;
  const { adapter, config } = suiContext();
  const p = await createPublication(adapter, config, { name: "Arena Evidence", slug: `arena-evidence-${Date.now()}` });
  const space = { publicationId: p.publicationId, publisherCapId: p.publisherCapId, ownerCapId: p.ownerCapId };
  for (const name of COLLECTIONS) {
    await createCollection(adapter, config, {
      publicationId: p.publicationId, publisherCapId: p.publisherCapId, name, storageMode: "blob" as never,
    });
    console.log(`  collection ${name}`);
  }
  writeFileSync(SPACE_FILE, JSON.stringify(space, null, 2));
  return space;
}

export interface Stored { blobId: string; blobObjectId: string; entryId: number; contentHash: Hex }

/** Registers, uploads (through the relay) and certifies a blob. The blob object stays with our Sui key. */
async function upload(bytes: Uint8Array): Promise<{ blobId: string; blobObjectId: string }> {
  const { client, keypair } = suiContext();
  const walrus = new WalrusClient({
    network: "testnet", suiClient: client, uploadRelay: { host: UPLOAD_RELAY, sendTip: { max: 10_000 } },
  });
  const r = await walrus.writeBlob({ blob: bytes, deletable: false, epochs: EPOCHS, signer: keypair });
  return { blobId: r.blobId, blobObjectId: String(r.blobObject.id) };
}

/** Uploads `body` to Walrus and records it as a Morse entry. */
export async function store(collection: Collection, name: string, body: string): Promise<Stored> {
  const space = await ensureSpace();
  const { adapter, config } = suiContext();
  const bytes = new TextEncoder().encode(body);
  const blob = await upload(bytes);
  const contentHash = keccak256(bytes);
  const entry = await addEntry(adapter, config, {
    publicationId: toPublicationId(space.publicationId),
    publisherCapId: toPublisherCapId(space.publisherCapId),
    collectionName: collection, name, blobObjectId: toBlobObjectId(blob.blobObjectId), contentType: "application/json",
  });
  return { blobId: blob.blobId, blobObjectId: blob.blobObjectId, entryId: entry.entryId, contentHash };
}

/** Downloads a blob and checks it against the hash anchored on Arc. */
export async function fetchVerified(blobId: string, contentHash: Hex): Promise<string> {
  const res = await fetch(blobUrl(blobId));
  if (!res.ok) throw new Error(`Walrus aggregator ${res.status} for ${blobId}`);
  const bytes = new Uint8Array(await res.arrayBuffer());
  if (keccak256(bytes) !== contentHash) throw new Error(`hash mismatch for blob ${blobId}`);
  return new TextDecoder().decode(bytes);
}
