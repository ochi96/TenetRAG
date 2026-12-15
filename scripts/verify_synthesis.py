
import psycopg
from src.generation.synthesizer import ExtractiveSynthesisProvider, SynthesisConfig, synthesize_answer
from src.generation.verifier import verify_synthesis
from src.retrieval.acl import AccessContext
from src.retrieval.embeddings import DeterministicLocalEmbedder
from src.retrieval.hybrid import retrieve_hybrid
from src.retrieval.reranker import CrossEncoderScorer, pack_context, rerank_candidates

DB_URL = "postgresql://tenetrag:tenetrag_dev_password@localhost:5432/tenetrag"
embedder = DeterministicLocalEmbedder()
reranker = CrossEncoderScorer()
synth = ExtractiveSynthesisProvider()
ctx = AccessContext(tenant_id="acme_corp", roles=["engineer"])

with psycopg.connect(DB_URL) as conn:
    for q in [
        "What is the impact to society",
        "quantum teleportation unicorn payroll schedule",
    ]:
        cands = retrieve_hybrid(conn, ctx, q, embedder, top_n=25)
        reranked = rerank_candidates(q, cands, reranker, top_k=25)
        packed = pack_context(reranked, max_chunks=5, token_budget=3500, conn=conn, ctx=ctx)
        res = synthesize_answer(q, packed, synth, config=SynthesisConfig(min_rerank_score=0.15))
        verified, report = verify_synthesis(res, packed)
        print(f"Query: {q!r} -> abstained={verified.abstained}, verified={report.passed}, cites={verified.cited_chunk_ids}")
        print(f"  Answer: {verified.answer[:160]}")
