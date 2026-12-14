
import psycopg
from src.retrieval.acl import AccessContext
from src.retrieval.embeddings import DeterministicLocalEmbedder
from src.retrieval.hybrid import retrieve_hybrid
from src.retrieval.reranker import CrossEncoderScorer, pack_context, rerank_candidates

DB_URL = "postgresql://tenetrag:tenetrag_dev_password@localhost:5432/tenetrag"
embedder = DeterministicLocalEmbedder()
reranker = CrossEncoderScorer()
ctx = AccessContext(tenant_id="acme_corp", roles=["engineer"])

with psycopg.connect(DB_URL) as conn:
    candidates = retrieve_hybrid(conn, ctx, "KMS key rotation access policy", embedder, top_n=25)
    reranked = rerank_candidates("KMS key rotation access policy", candidates, reranker, top_k=25)
    packed = pack_context(reranked, max_chunks=5, token_budget=3500, conn=conn, ctx=ctx)

print(f"Packed {len(packed.items)} chunks ({packed.total_tokens}/{packed.token_budget} tokens), top_score={packed.top_rerank_score}")
for p in packed.items:
    print(f"  score={p.rerank_score:.4f} expanded={p.is_expanded_context} tokens={p.token_count} | {p.heading_breadcrumb}")