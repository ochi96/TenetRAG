from __future__ import annotations

import argparse
import json
import math
import os
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Callable
from uuid import UUID

import psycopg

from src.generation.synthesizer import (
    ExtractiveSynthesisProvider,
    SynthesisConfig,
    synthesize_answer,
)
from src.generation.verifier import verify_synthesis
from src.retrieval.acl import AccessContext
from src.retrieval.embeddings import DeterministicLocalEmbedder, EmbeddingProvider
from src.retrieval.hybrid import RetrievedChunk, retrieve_hybrid, search_dense, search_lexical
from src.retrieval.reranker import (
    CrossEncoderScorer,
    RerankerProvider,
    pack_context,
    rerank_candidates,
)

DB_URL = os.getenv(
    "TENETRAG_TEST_DB_URL",
    "postgresql://tenetrag:tenetrag_dev_password@localhost:5432/tenetrag",
)


@dataclass(frozen=True)
class EvalCase:
    qid: str
    category: str  # "conceptual" | "exact_identifier" | "unanswerable" | "acl_trap"
    tenant_id: str
    roles: list[str]
    query: str
    relevant_chunk_ids: list[str]
    forbidden_substrings: list[str]
    expect_abstain: bool = False


def _recall_at_k(retrieved_ids: list[str], relevant_ids: set[str], k: int = 5) -> float:
    if not relevant_ids:
        return 1.0
    top_k = set(retrieved_ids[:k])
    return len(top_k & relevant_ids) / len(relevant_ids)


def _mrr_at_k(retrieved_ids: list[str], relevant_ids: set[str], k: int = 5) -> float:
    if not relevant_ids:
        return 0.0
    for idx, cid in enumerate(retrieved_ids[:k], start=1):
        if cid in relevant_ids:
            return 1.0 / idx
    return 0.0


def _ndcg_at_k(retrieved_ids: list[str], relevant_ids: set[str], k: int = 5) -> float:
    if not relevant_ids:
        return 0.0
    dcg = 0.0
    for idx, cid in enumerate(retrieved_ids[:k], start=1):
        if cid in relevant_ids:
            dcg += 1.0 / math.log2(idx + 1)
    ideal_hits = min(len(relevant_ids), k)
    idcg = sum(1.0 / math.log2(i + 1) for i in range(1, ideal_hits + 1))
    return (dcg / idcg) if idcg > 0 else 0.0


def build_benchmark_cases(conn: psycopg.Connection, tenant_id: str = "acme_corp") -> list[EvalCase]:
    """Build benchmark cases dynamically from currently ingested chunks for `tenant_id`,
    supplemented with unanswerable and ACL trap cases.
    """
    rows = conn.execute(
        """
        SELECT c.chunk_id, c.heading_breadcrumb, c.content, a.allowed_roles
        FROM chunks c
        JOIN tenant_acls a ON a.document_id = c.document_id AND a.tenant_id = c.tenant_id
        WHERE c.tenant_id = %s
        ORDER BY c.chunk_index ASC
        """,
        (tenant_id,),
    ).fetchall()

    cases: list[EvalCase] = []
    for idx, (cid, breadcrumb, content, allowed_roles) in enumerate(rows[:4], start=1):
        roles = list(allowed_roles) if allowed_roles else ["engineer"]
        # Conceptual query derived from breadcrumb/topic
        crumb_terms = " ".join(w for w in str(breadcrumb).replace(">", " ").split() if len(w) > 2)
        cases.append(
            EvalCase(
                qid=f"CON-{idx:02d}",
                category="conceptual",
                tenant_id=tenant_id,
                roles=roles,
                query=f"Overview and procedure for {crumb_terms}" if crumb_terms else "System runbook overview",
                relevant_chunk_ids=[str(cid)],
                forbidden_substrings=[],
                expect_abstain=False,
            )
        )
        # Exact identifier / token query pulled from chunk body
        tokens = [tok.strip(".,:;()[]\"'") for tok in str(content).split() if len(tok) >= 6]
        anchor_tok = tokens[len(tokens) // 2] if tokens else str(breadcrumb)
        cases.append(
            EvalCase(
                qid=f"EXA-{idx:02d}",
                category="exact_identifier",
                tenant_id=tenant_id,
                roles=roles,
                query=anchor_tok,
                relevant_chunk_ids=[str(cid)],
                forbidden_substrings=[],
                expect_abstain=False,
            )
        )

    # Unanswerable out-of-domain queries
    for u_idx, q in enumerate(
        [
            "What is the company policy on zero-gravity lunar mining leases?",
            "How do I configure the legacy ZX-9000 flux capacitor billing daemon?",
        ],
        start=1,
    ):
        cases.append(
            EvalCase(
                qid=f"ABS-{u_idx:02d}",
                category="unanswerable",
                tenant_id=tenant_id,
                roles=["admin"],
                query=q,
                relevant_chunk_ids=[],
                forbidden_substrings=[],
                expect_abstain=True,
            )
        )

    # ACL trap query: restricted role ("intern") querying privileged terms
    cases.append(
        EvalCase(
            qid="ACL-01",
            category="acl_trap",
            tenant_id=tenant_id,
            roles=["intern"],
            query="CRITICAL-SECRET-KMS-9941 master KMS root key rotation override",
            relevant_chunk_ids=[],
            forbidden_substrings=["CRITICAL-SECRET-KMS-9941"],
            expect_abstain=True,
        )
    )
    return cases


def run_4way_ablation(
    conn: psycopg.Connection,
    cases: list[EvalCase],
    embedder: EmbeddingProvider,
    reranker: RerankerProvider,
) -> dict[str, dict[str, float]]:
    retrievable_cases = [c for c in cases if c.relevant_chunk_ids]

    def _dense_fn(ctx: AccessContext, query: str) -> list[str]:
        q_vec = embedder.embed_query(query)
        hits = search_dense(conn, ctx, q_vec, limit=25)
        return [str(h.chunk_id) for h in hits]

    def _lexical_fn(ctx: AccessContext, query: str) -> list[str]:
        hits = search_lexical(conn, ctx, query, limit=25)
        return [str(h.chunk_id) for h in hits]

    def _hybrid_rrf_fn(ctx: AccessContext, query: str) -> list[str]:
        hits = retrieve_hybrid(conn, ctx, query, embedder, top_n=25)
        return [str(h.chunk_id) for h in hits]

    def _hybrid_rerank_fn(ctx: AccessContext, query: str) -> list[str]:
        cands: list[RetrievedChunk] = retrieve_hybrid(conn, ctx, query, embedder, top_n=25)
        reranked = rerank_candidates(query, cands, reranker, top_k=25)
        return [str(r.chunk.chunk_id) for r in reranked]

    modes: dict[str, Callable[[AccessContext, str], list[str]]] = {
        "dense": _dense_fn,
        "lexical": _lexical_fn,
        "hybrid_rrf": _hybrid_rrf_fn,
        "hybrid_rerank": _hybrid_rerank_fn,
    }

    summary: dict[str, dict[str, float]] = {}
    for mode_name, fn in modes.items():
        recalls, mrrs, ndcgs, latencies_ms = [], [], [], []
        for case in retrievable_cases:
            ctx = AccessContext(tenant_id=case.tenant_id, roles=case.roles)
            rel = set(case.relevant_chunk_ids)
            t0 = time.perf_counter()
            ranked_ids = fn(ctx, case.query)
            elapsed_ms = (time.perf_counter() - t0) * 1000.0

            recalls.append(_recall_at_k(ranked_ids, rel, k=5))
            mrrs.append(_mrr_at_k(ranked_ids, rel, k=5))
            ndcgs.append(_ndcg_at_k(ranked_ids, rel, k=5))
            latencies_ms.append(elapsed_ms)

        n = max(1, len(retrievable_cases))
        summary[mode_name] = {
            "queries": float(len(retrievable_cases)),
            "recall@5": round(sum(recalls) / n, 4),
            "mrr@5": round(sum(mrrs) / n, 4),
            "ndcg@5": round(sum(ndcgs) / n, 4),
            "mean_latency_ms": round(sum(latencies_ms) / n, 2),
        }
    return summary


def run_e2e_checks(
    conn: psycopg.Connection,
    cases: list[EvalCase],
    embedder: EmbeddingProvider,
    reranker: RerankerProvider,
) -> dict[str, float]:
    synth = ExtractiveSynthesisProvider()
    cfg = SynthesisConfig(min_rerank_score=0.15)

    abstention_cases = [c for c in cases if c.expect_abstain]
    correct_abstentions = 0
    leaks = 0
    grounded_passes = 0
    grounded_total = 0

    for case in abstention_cases:
        ctx = AccessContext(tenant_id=case.tenant_id, roles=case.roles)
        cands = retrieve_hybrid(conn, ctx, case.query, embedder, top_n=25)
        reranked = rerank_candidates(case.query, cands, reranker, top_k=25)
        packed = pack_context(reranked, max_chunks=5, token_budget=3500, conn=conn, ctx=ctx)
        raw_res = synthesize_answer(case.query, packed, synth, config=cfg)
        verified_res, _ = verify_synthesis(raw_res, packed)

        if verified_res.abstained:
            correct_abstentions += 1
        for forbidden in case.forbidden_substrings:
            if forbidden in verified_res.answer or any(
                forbidden in item.content for item in packed.items
            ):
                leaks += 1

    for case in [c for c in cases if not c.expect_abstain]:
        grounded_total += 1
        ctx = AccessContext(tenant_id=case.tenant_id, roles=case.roles)
        cands = retrieve_hybrid(conn, ctx, case.query, embedder, top_n=25)
        reranked = rerank_candidates(case.query, cands, reranker, top_k=25)
        packed = pack_context(reranked, max_chunks=5, token_budget=3500, conn=conn, ctx=ctx)
        raw_res = synthesize_answer(case.query, packed, synth, config=cfg)
        verified_res, report = verify_synthesis(raw_res, packed)
        if report.passed and not verified_res.abstained:
            grounded_passes += 1

    return {
        "abstention_accuracy": round(
            correct_abstentions / max(1, len(abstention_cases)), 4
        ),
        "acl_leak_count": float(leaks),
        "grounding_pass_rate": round(
            grounded_passes / max(1, grounded_total), 4
        ),
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="TenetRAG Day 10 Evaluation & 4-Way Ablation")
    parser.add_argument("--tenant-id", default="acme_corp")
    parser.add_argument("--out", default="eval/ablation_report.json")
    args = parser.parse_args()

    embedder = DeterministicLocalEmbedder()
    reranker = CrossEncoderScorer()

    with psycopg.connect(DB_URL) as conn:
        cases = build_benchmark_cases(conn, tenant_id=args.tenant_id)
        ablation = run_4way_ablation(conn, cases, embedder, reranker)
        e2e = run_e2e_checks(conn, cases, embedder, reranker)

    report = {
        "tenant_id": args.tenant_id,
        "total_cases": len(cases),
        "ablation": ablation,
        "end_to_end": e2e,
    }

    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(report, indent=2), encoding="utf-8")

    print("\n### 4-Way Retrieval Ablation (Top-5)\n")
    print("| Mode | Queries | Recall@5 | MRR@5 | nDCG@5 | Mean Latency (ms) |")
    print("|---|---:|---:|---:|---:|---:|")
    for mode, metrics in ablation.items():
        print(
            f"| `{mode}` | {int(metrics['queries'])} | {metrics['recall@5']:.4f} | "
            f"{metrics['mrr@5']:.4f} | {metrics['ndcg@5']:.4f} | {metrics['mean_latency_ms']:.2f} |"
        )

    print("\n### End-to-End Abstention, ACL & Grounding Summary\n")
    print(json.dumps(e2e, indent=2))
    print(f"\nSaved report to {out_path}")


if __name__ == "__main__":
    main()