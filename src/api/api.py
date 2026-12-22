from contextlib import asynccontextmanager
import json
import os
import boto3
from fastapi import FastAPI, Header, HTTPException
import psycopg
from pydantic import BaseModel, Field

from src.generation.synthesizer import (
    BedrockConverseSynthesizer,
    SynthesisConfig,
    synthesize_answer,
)
from src.generation.verifier import verify_synthesis
from src.retrieval.acl import AccessContext
from src.retrieval.embeddings import AmazonBedrockEmbeddingProvider
from src.retrieval.hybrid import retrieve_hybrid
from src.retrieval.reranker import CrossEncoderScorer, pack_context, rerank_candidates


class QueryRequest(BaseModel):
    query: str = Field(min_length=1)
    top_k: int = Field(default=5, ge=1, le=15)
    min_rerank_score: float = Field(default=0.15, ge=0.0, le=1.0)


def _load_db_url(region: str, prefix: str) -> str:
    ssm = boto3.client("ssm", region_name=region)
    secrets = boto3.client("secretsmanager", region_name=region)

    host = ssm.get_parameter(Name=f"{prefix}/db/host")["Parameter"]["Value"]
    port = ssm.get_parameter(Name=f"{prefix}/db/port")["Parameter"]["Value"]
    name = ssm.get_parameter(Name=f"{prefix}/db/name")["Parameter"]["Value"]
    secret_arn = ssm.get_parameter(Name=f"{prefix}/db/secret_arn")["Parameter"]["Value"]

    secret = json.loads(secrets.get_secret_value(SecretId=secret_arn)["SecretString"])
    return (
        f"postgresql://{secret['username']}:{secret['password']}"
        f"@{host}:{port}/{name}?sslmode=require"
    )


@asynccontextmanager
async def lifespan(app: FastAPI):
    region = os.getenv("AWS_REGION", "us-east-1")
    prefix = os.getenv("SSM_PREFIX", "/tenetrag/dev").rstrip("/")

    app.state.db_url = _load_db_url(region, prefix)
    app.state.embedder = AmazonBedrockEmbeddingProvider(region_name=region)
    app.state.reranker = CrossEncoderScorer()
    app.state.generator = BedrockConverseSynthesizer(region_name=region)
    yield


app = FastAPI(title="TenetRAG API", lifespan=lifespan)


@app.get("/health")
def health():
    return {"status": "ok"}


@app.post("/query")
def query(
    req: QueryRequest,
    x_tenant_id: str = Header(..., alias="X-Tenant-Id"),
    x_roles: str = Header(..., alias="X-Roles"),
):
    roles = [r.strip() for r in x_roles.split(",") if r.strip()]
    ctx = AccessContext(tenant_id=x_tenant_id, roles=roles)

    try:
        with psycopg.connect(app.state.db_url) as conn:
            candidates = retrieve_hybrid(
                conn, ctx, req.query, app.state.embedder, top_n=25
            )
            reranked = rerank_candidates(
                req.query, candidates, app.state.reranker, top_k=25
            )
            packed = pack_context(
                reranked,
                max_chunks=req.top_k,
                token_budget=3500,
                conn=conn,
                ctx=ctx,
            )

        synthesized = synthesize_answer(
            req.query,
            packed,
            app.state.generator,
            config=SynthesisConfig(min_rerank_score=req.min_rerank_score),
        )
        verified, report = verify_synthesis(synthesized, packed)

        return {
            "abstained": verified.abstained,
            "abstention_reason": verified.abstention_reason,
            "answer": verified.answer,
            "claims": [c.model_dump() for c in verified.claims],
            "cited_chunk_ids": verified.cited_chunk_ids,
            "verification": {
                "passed": report.passed,
                "invalid_chunk_ids": report.invalid_chunk_ids,
                "ungrounded_claims": report.ungrounded_claims,
            },
        }
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc