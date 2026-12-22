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
from src.retrieval.embeddings import BedrockTitanEmbedder
from src.retrieval.hybrid import retrieve_hybrid
from src.retrieval.reranker import CrossEncoderScorer, pack_context, rerank_candidates

from typing import Any
from urllib.parse import unquote, urlparse
import psycopg
from psycopg.conninfo import conninfo_to_dict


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

def dsn_to_kwargs(dsn: str) -> dict[str, Any]:
    """Best-effort conversion from a DSN/URL into psycopg.connect kwargs."""
    cleaned = dsn.strip().strip('"').strip("'")
    try:
        info = conninfo_to_dict(cleaned)
        return {
            "host": info.get("host", "localhost"),
            "port": int(info.get("port", 5432)),
            "dbname": info.get("dbname", "postgres"),
            "user": info.get("user", ""),
            "password": info.get("password", ""),
        }
    except psycopg.ProgrammingError:
        # Fallback for URLs with unescaped characters in the password
        parsed = urlparse(cleaned)
        return {
            "host": parsed.hostname or "localhost",
            "port": parsed.port or 5432,
            "dbname": (parsed.path or "/postgres").lstrip("/"),
            "user": unquote(parsed.username or ""),
            "password": unquote(parsed.password or ""),
        }
        
@asynccontextmanager
async def lifespan(app: FastAPI):
    region = os.getenv("AWS_REGION", "us-east-1")
    prefix = os.getenv("SSM_PREFIX", "/tenetrag/dev").rstrip("/")

    app.state.db_url = _load_db_url(region, prefix)
    app.state.embedder = BedrockTitanEmbedder(region_name=region)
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
    
    print(ctx)
    
    print(app.state.db_url)
    
    # from urllib.parse import urlparse

    
    # parsed = urlparse(app.state.db_url)
    
    # print(parsed)
    

    try:
        db_kwargs = dsn_to_kwargs(app.state.db_url)
        print(db_kwargs)
        with psycopg.connect(
            # host=db_kwargs["host"],
            # port=db_kwargs["port"],
            host="127.0.0.1",
            port=15432,
        
            dbname=db_kwargs["dbname"],
            user=db_kwargs["user"],
            password=db_kwargs["password"],
            connect_timeout=5,
        ) as conn:
            with conn.cursor() as cur:
                cur.execute("SELECT 1")
                print(cur.fetchone())
            candidates = retrieve_hybrid(
                conn, ctx, req.query, app.state.embedder, top_n=25
            )
            
            print(conn)
            
            print(candidates)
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
        print(exc)
        raise HTTPException(status_code=500, detail=str(exc)) from exc
    
    # Load quantized weights onto the GPU directly instead of quantizing weights at load time
    
    # curl -i -sS -X POST http://127.0.0.1:8000/query   -H "Content-Type: application/json"   -H "X-Tenant-Id: default_tenant"   -H "X-Roles: member"   -d '{"query": "what is the effect of Load quantized weights onto the GPU directly instead of quantizing weights at load time", "top_k": 5, "min_rerank_score": 0.15}'