from __future__ import annotations

from dataclasses import dataclass
from uuid import UUID

from src.ingestion.pipeline import DBConnection
from src.retrieval.acl import AccessContext, build_acl_filter_sql
from src.retrieval.embeddings import EmbeddingProvider, format_pgvector


@dataclass(frozen=True)
class RetrievedChunk:
    chunk_id: UUID
    document_id: UUID
    parent_chunk_id: UUID | None
    chunk_index: int
    heading_breadcrumb: str
    section_title: str
    content: str
    token_count: int
    dense_rank: int | None = None
    dense_score: float | None = None
    lexical_rank: int | None = None
    lexical_score: float | None = None
    rrf_score: float = 0.0


def search_dense(
    conn: DBConnection,
    ctx: AccessContext,
    query_embedding: list[float],
    *,
    limit: int = 30,
) -> list[RetrievedChunk]:
    """Retrieve top-k chunks by cosine similarity within strict tenant + RBAC pre-filters."""
    acl_sql, acl_params = build_acl_filter_sql(ctx, chunk_alias="c", acl_alias="a")
    vec_literal = format_pgvector(query_embedding)

    sql = f"""
        SELECT
            c.chunk_id,
            c.document_id,
            c.parent_chunk_id,
            c.chunk_index,
            c.heading_breadcrumb,
            c.section_title,
            c.content,
            c.token_count,
            1.0 - (c.embedding <=> %s::vector) AS cosine_similarity
        FROM chunks c
        {acl_sql}
          AND c.embedding IS NOT NULL
        ORDER BY c.embedding <=> %s::vector ASC, c.chunk_index ASC
        LIMIT %s
    """
    params = (vec_literal, *acl_params, vec_literal, limit)
    rows = conn.execute(sql, params).fetchall()

    results: list[RetrievedChunk] = []
    for rank, row in enumerate(rows, start=1):
        results.append(
            RetrievedChunk(
                chunk_id=UUID(str(row[0])),
                document_id=UUID(str(row[1])),
                parent_chunk_id=UUID(str(row[2])) if row[2] is not None else None,
                chunk_index=int(row[3]),
                heading_breadcrumb=str(row[4]),
                section_title=str(row[5]),
                content=str(row[6]),
                token_count=int(row[7]),
                dense_rank=rank,
                dense_score=float(row[8]),
            )
        )
    return results


def search_lexical(
    conn: DBConnection,
    ctx: AccessContext,
    query_text: str,
    *,
    limit: int = 30,
) -> list[RetrievedChunk]:
    """Retrieve top-k chunks by PostgreSQL ts_rank_cd within strict tenant + RBAC pre-filters."""
    cleaned_query = query_text.strip()
    if not cleaned_query:
        return []

    acl_sql, acl_params = build_acl_filter_sql(ctx, chunk_alias="c", acl_alias="a")
    sql = f"""
        WITH q AS (
            SELECT websearch_to_tsquery('english', %s) AS tsq
        )
        SELECT
            c.chunk_id,
            c.document_id,
            c.parent_chunk_id,
            c.chunk_index,
            c.heading_breadcrumb,
            c.section_title,
            c.content,
            c.token_count,
            ts_rank_cd(c.search_tsv, q.tsq) AS lex_score
        FROM chunks c
        CROSS JOIN q
        {acl_sql}
          AND q.tsq <> ''::tsquery
          AND c.search_tsv @@ q.tsq
        ORDER BY lex_score DESC, c.chunk_index ASC
        LIMIT %s
    """
    params = (cleaned_query, *acl_params, limit)
    rows = conn.execute(sql, params).fetchall()

    results: list[RetrievedChunk] = []
    for rank, row in enumerate(rows, start=1):
        results.append(
            RetrievedChunk(
                chunk_id=UUID(str(row[0])),
                document_id=UUID(str(row[1])),
                parent_chunk_id=UUID(str(row[2])) if row[2] is not None else None,
                chunk_index=int(row[3]),
                heading_breadcrumb=str(row[4]),
                section_title=str(row[5]),
                content=str(row[6]),
                token_count=int(row[7]),
                lexical_rank=rank,
                lexical_score=float(row[8]),
            )
        )
    return results


def fuse_rrf(
    dense_results: list[RetrievedChunk],
    lexical_results: list[RetrievedChunk],
    *,
    k: int = 60,
    top_n: int = 25,
) -> list[RetrievedChunk]:
    """Combine dense and lexical candidate lists via Reciprocal Rank Fusion (k=60)."""
    if k <= 0:
        raise ValueError("RRF constant k must be positive")

    merged: dict[UUID, dict[str, object]] = {}

    for item in dense_results:
        assert item.dense_rank is not None
        rrf_contrib = 1.0 / (k + item.dense_rank)
        merged[item.chunk_id] = {
            "base": item,
            "dense_rank": item.dense_rank,
            "dense_score": item.dense_score,
            "lexical_rank": None,
            "lexical_score": None,
            "rrf_score": rrf_contrib,
        }

    for item in lexical_results:
        assert item.lexical_rank is not None
        rrf_contrib = 1.0 / (k + item.lexical_rank)
        if item.chunk_id in merged:
            entry = merged[item.chunk_id]
            entry["lexical_rank"] = item.lexical_rank
            entry["lexical_score"] = item.lexical_score
            entry["rrf_score"] = float(entry["rrf_score"]) + rrf_contrib
        else:
            merged[item.chunk_id] = {
                "base": item,
                "dense_rank": None,
                "dense_score": None,
                "lexical_rank": item.lexical_rank,
                "lexical_score": item.lexical_score,
                "rrf_score": rrf_contrib,
            }

    fused: list[RetrievedChunk] = []
    for entry in merged.values():
        base = entry["base"]
        assert isinstance(base, RetrievedChunk)
        fused.append(
            RetrievedChunk(
                chunk_id=base.chunk_id,
                document_id=base.document_id,
                parent_chunk_id=base.parent_chunk_id,
                chunk_index=base.chunk_index,
                heading_breadcrumb=base.heading_breadcrumb,
                section_title=base.section_title,
                content=base.content,
                token_count=base.token_count,
                dense_rank=entry["dense_rank"],  # type: ignore[arg-type]
                dense_score=entry["dense_score"],  # type: ignore[arg-type]
                lexical_rank=entry["lexical_rank"],  # type: ignore[arg-type]
                lexical_score=entry["lexical_score"],  # type: ignore[arg-type]
                rrf_score=float(entry["rrf_score"]),
            )
        )

    fused.sort(
        key=lambda c: (
            -c.rrf_score,
            c.dense_rank if c.dense_rank is not None else 10_000,
            c.lexical_rank if c.lexical_rank is not None else 10_000,
            c.chunk_index,
        )
    )
    return fused[:top_n]


def retrieve_hybrid(
    conn: DBConnection,
    ctx: AccessContext,
    query_text: str,
    embedder: EmbeddingProvider,
    *,
    arm_limit: int = 30,
    rrf_k: int = 60,
    top_n: int = 25,
) -> list[RetrievedChunk]:
    """Run dense + lexical retrieval with strict ACL pre-filters and fuse via RRF."""
    query_vec = embedder.embed_query(query_text)
    dense_hits = search_dense(conn, ctx, query_vec, limit=arm_limit)
    lexical_hits = search_lexical(conn, ctx, query_text, limit=arm_limit)
    return fuse_rrf(dense_hits, lexical_hits, k=rrf_k, top_n=top_n)