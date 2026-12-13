"use client";
import { useState } from "react";
import { keccak256, type Address, type Hex } from "viem";
import { useReadContract } from "wagmi";
import { evidenceAnchorAbi } from "@arena/shared";

const ANCHOR = process.env.NEXT_PUBLIC_EVIDENCE_ANCHOR as Address | "";
const AGGREGATOR = process.env.NEXT_PUBLIC_WALRUS_AGGREGATOR || "https://aggregator.walrus-testnet.walrus.space";
export const EVIDENCE_KIND = { session: 1, exploit: 2, config: 3, decisions: 4 } as const;

/** Reads the anchor on Arc, downloads the blob from Walrus and recomputes the hash, all in the browser. */
export function WalrusVerify({ kind, subjectId, expectedHash, title }: {
  kind: keyof typeof EVIDENCE_KIND; subjectId: string; expectedHash?: Hex; title: string;
}) {
  const { data } = useReadContract({
    address: ANCHOR || undefined,
    abi: evidenceAnchorAbi,
    functionName: "latest",
    args: [EVIDENCE_KIND[kind], BigInt(subjectId)],
    query: { enabled: !!ANCHOR, refetchInterval: 15_000 },
  });
  const [result, setResult] = useState<{ ok: boolean; note: string; body?: string } | null>(null);
  const [busy, setBusy] = useState(false);

  if (!ANCHOR || !data) return null;
  const anchored = data.anchoredAt !== 0n;
  const blobId = anchored ? btoa(String.fromCharCode(...(data.walrusBlobId.slice(2).match(/../g) ?? []).map((h) => parseInt(h, 16))))
    .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "") : "";
  const url = `${AGGREGATOR}/v1/blobs/${blobId}`;

  async function verify() {
    setBusy(true);
    setResult(null);
    try {
      const res = await fetch(url);
      if (!res.ok) throw new Error(`Walrus returned ${res.status}`);
      const bytes = new Uint8Array(await res.arrayBuffer());
      const hash = keccak256(bytes);
      const ok = hash === data!.contentHash && (!expectedHash || hash === expectedHash);
      setResult({
        ok,
        note: ok ? "Hash of the Walrus blob matches the record on Arc." : "Mismatch: the blob does not match what Arc recorded.",
        body: new TextDecoder().decode(bytes),
      });
    } catch (e) {
      setResult({ ok: false, note: (e as Error).message });
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="panel p-4">
      <div className="flex flex-wrap items-center gap-3">
        <h2 className="panel-title">{title}</h2>
        {anchored ? (
          <>
            <button className="btn-ghost ml-auto" onClick={verify} disabled={busy}>{busy ? "Checking…" : "Verify on Walrus"}</button>
            <a className="text-xs underline" href={url} target="_blank" rel="noreferrer">raw blob</a>
          </>
        ) : (
          <span className="ml-auto text-xs text-slate-400">Not published to Walrus yet</span>
        )}
      </div>
      {anchored && <div className="mt-1 break-all font-mono text-[11px] text-slate-400">blob {blobId}</div>}
      {result && (
        <div className="mt-3 space-y-2">
          <div className="text-sm">{result.ok ? "✅" : "❌"} {result.note}</div>
          {result.body && <pre className="max-h-72 overflow-auto whitespace-pre-wrap rounded bg-ink-800 p-3 text-[11px]">{result.body.replace(/‖/g, "\n\n— ‖ —\n\n")}</pre>}
        </div>
      )}
    </section>
  );
}
