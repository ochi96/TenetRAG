
import psycopg
from src.retrieval.acl import AccessContext
from src.retrieval.embeddings import DeterministicLocalEmbedder, backfill_missing_embeddings
from src.retrieval.hybrid import retrieve_hybrid

DB_URL = "postgresql://tenetrag:tenetrag_dev_password@localhost:5432/tenetrag"
embedder = DeterministicLocalEmbedder()

with psycopg.connect(DB_URL) as conn:
    embedded_count = backfill_missing_embeddings(conn, embedder)
    print(f"Backfilled embeddings for {embedded_count} chunks")

    # 1. Authorized engineer query
    eng_ctx = AccessContext(tenant_id="acme_corp", roles=["engineer"])
    hits = retrieve_hybrid(conn, eng_ctx, "What is the societal impact of this paper", embedder, top_n=5)
    print(f"Engineer hits: {len(hits)}")
    for h in hits:
        print(f"  rrf={h.rrf_score:.4f} dense_rank={h.dense_rank} lex_rank={h.lexical_rank} | {h.heading_breadcrumb}")

    # 2. Unauthorized intern query against an engineer/admin-only doc
    intern_ctx = AccessContext(tenant_id="acme_corp", roles=["intern"])
    intern_hits = retrieve_hybrid(conn, intern_ctx, "What is the societal impact of this paper", embedder, top_n=5)
    print(f"Intern hits (should be 0 for engineer/admin-only docs): {len(intern_hits)}")