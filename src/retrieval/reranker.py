from __future__ import annotations

import math
import re
from dataclasses import dataclass
from typing import Protocol, Sequence
from uuid import UUID

from src.ingestion.pipeline import DBConnection
from src.retrieval.acl import AccessContext, build_acl_filter_sql
from src.retrieval.hybrid import RetrievedChunk


_TOKEN_RE = re.compile(r"[a-z0-9_./:-]+")


def _tokenize(text: str) -> list[str]:
    return _TOKEN_RE.findall(text.lower())


@dataclass(frozen=True)
class RerankedChunk:
    chunk: RetrievedChunk
    rerank_score: float
    rerank_rank: int
    expanded_from_chunk_id: UUID | None = None


@dataclass(frozen=True)
class PackedContextItem:
    chunk_id: UUID
    document_id: UUID
    parent_chunk_id: UUID | None
    chunk_index: int
    heading_breadcrumb: str
    section_title: str
    content: str
    token_count: int
    rrf_score: float
    rerank_score: float
    is_expanded_context: bool = False


@dataclass(frozen=True)
class PackedContextResult:
    items: list[PackedContextItem]
    total_tokens: int
    token_budget: int
    max_chunks: int
    top_rerank_score: float | None


class RerankerProvider(Protocol):
    """Cross-encoder / listwise reranking interface over (query, candidate_text) pairs."""

    def score_pairs(self, query: str, passages: Sequence[str]) -> list[float]: ...


@dataclass(frozen=True)
class CrossEncoderScorer:
    """Deterministic interaction scorer over joint (query, passage) token/phrase overlap.

    Computes normalized joint token coverage, exact contiguous phrase/identifier
    matches, and length-normalized interaction density so queries with specific
    identifiers or exact clauses rank ahead of generic matches. Serves as a
    zero-dependency local baseline alongside neural cross-encoders.
    """

    phrase_bonus: float = 0.25
    breadcrumb_weight: float = 0.15

    def _score_one(self, query: str, breadcrumb: str, content: str) -> float:
        q_tokens = _tokenize(query)
        if not q_tokens:
            return 0.0

        c_tokens = _tokenize(content)
        b_tokens = _tokenize(breadcrumb)
        if not c_tokens and not b_tokens:
            return 0.0

        c_set = set(c_tokens)
        b_set = set(b_tokens)
        q_unique = list(dict.fromkeys(q_tokens))

        body_matches = sum(1 for tok in q_unique if tok in c_set)
        crumb_matches = sum(1 for tok in q_unique if tok in b_set)

        body_coverage = body_matches / len(q_unique)
        crumb_coverage = crumb_matches / len(q_unique)

        # Bigram interaction checks adjacent token order between query and chunk
        q_bigrams = {f"{q_tokens[i]} {q_tokens[i+1]}" for i in range(len(q_tokens) - 1)}
        c_text_norm = " ".join(c_tokens)
        bigram_hits = sum(1 for bg in q_bigrams if bg in c_text_norm)
        bigram_ratio = (bigram_hits / len(q_bigrams)) if q_bigrams else body_coverage

        # Exact substring / identifier match boost (e.g., error codes, flags, tokens)
        q_stripped = query.strip().lower()
        exact_boost = self.phrase_bonus if (len(q_stripped) >= 4 and q_stripped in content.lower()) else 0.0

        # Mild length penalty for overly verbose chunks relative to matched tokens
        length_factor = 1.0 / (1.0 + 0.15 * math.log1p(max(0, len(c_tokens) - len(q_tokens))))

        raw = (
            0.55 * body_coverage
            + 0.25 * bigram_ratio
            + self.breadcrumb_weight * crumb_coverage
            + exact_boost
        ) * length_factor
        return round(min(1.0, max(0.0, raw)), 6)

    def score_pairs(self, query: str, passages: Sequence[str]) -> list[float]:
        return [self._score_one(query, "", p) for p in passages]

    def score_chunks(self, query: str, chunks: Sequence[RetrievedChunk]) -> list[float]:
        return [
            self._score_one(query, c.heading_breadcrumb, c.content)
            for c in chunks
        ]


def rerank_candidates(
    query: str,
    candidates: Sequence[RetrievedChunk],
    reranker: RerankerProvider,
    *,
    top_k: int = 25,
) -> list[RerankedChunk]:
    """Rerank top-k RRF candidates jointly against the query using a cross-encoder."""
    if top_k <= 0 or not candidates:
        return []

    sliced = list(candidates[:top_k])
    if isinstance(reranker, CrossEncoderScorer):
        scores = reranker.score_chunks(query, sliced)
    else:
        passages = [f"[{c.heading_breadcrumb}] {c.content}" for c in sliced]
        scores = reranker.score_pairs(query, passages)

    if len(scores) != len(sliced):
        raise ValueError(
            f"Reranker returned {len(scores)} scores for {len(sliced)} candidates"
        )

    paired = list(zip(sliced, scores, strict=True))
    paired.sort(
        key=lambda pair: (
            -float(pair[1]),
            -pair[0].rrf_score,
            pair[0].chunk_index,
        )
    )

    return [
        RerankedChunk(
            chunk=chunk,
            rerank_score=float(score),
            rerank_rank=idx,
        )
        for idx, (chunk, score) in enumerate(paired, start=1)
    ]


def _fetch_adjacent_chunks(
    conn: DBConnection,
    ctx: AccessContext,
    anchor: RetrievedChunk,
    *,
    window: int = 1,
) -> list[RetrievedChunk]:
    """Fetch sibling/parent chunks within [chunk_index - window, chunk_index + window]
    under strict tenant_id + allowed_roles SQL pre-filtering.
    """
    acl_sql, acl_params = build_acl_filter_sql(ctx, chunk_alias="c", acl_alias="a")
    min_idx = max(0, anchor.chunk_index - window)
    max_idx = anchor.chunk_index + window

    sql = f"""
        SELECT
            c.chunk_id,
            c.document_id,
            c.parent_chunk_id,
            c.chunk_index,
            c.heading_breadcrumb,
            c.section_title,
            c.content,
            c.token_count
        FROM chunks c
        {acl_sql}
          AND c.document_id = %s
          AND c.chunk_index BETWEEN %s AND %s
        ORDER BY c.chunk_index ASC
    """
    params = (*acl_params, str(anchor.document_id), min_idx, max_idx)
    rows = conn.execute(sql, params).fetchall()

    neighbors: list[RetrievedChunk] = []
    for row in rows:
        cid = UUID(str(row[0]))
        if cid == anchor.chunk_id:
            continue
        neighbors.append(
            RetrievedChunk(
                chunk_id=cid,
                document_id=UUID(str(row[1])),
                parent_chunk_id=UUID(str(row[2])) if row[2] is not None else None,
                chunk_index=int(row[3]),
                heading_breadcrumb=str(row[4]),
                section_title=str(row[5]),
                content=str(row[6]),
                token_count=int(row[7]),
                dense_rank=anchor.dense_rank,
                dense_score=anchor.dense_score,
                lexical_rank=anchor.lexical_rank,
                lexical_score=anchor.lexical_score,
                rrf_score=anchor.rrf_score * 0.9,
            )
        )
    return neighbors


def pack_context(
    reranked: Sequence[RerankedChunk],
    *,
    max_chunks: int = 5,
    token_budget: int = 3500,
    conn: DBConnection | None = None,
    ctx: AccessContext | None = None,
    expand_siblings: bool = True,
    sibling_score_threshold: float = 0.35,
) -> PackedContextResult:
    """Select top reranked chunks within a strict token budget and optional parent/sibling expansion."""
    if max_chunks <= 0 or token_budget <= 0 or not reranked:
        return PackedContextResult(
            items=[],
            total_tokens=0,
            token_budget=token_budget,
            max_chunks=max_chunks,
            top_rerank_score=None,
        )

    top_score = float(reranked[0].rerank_score)
    selected: list[PackedContextItem] = []
    seen_ids: set[UUID] = set()
    used_tokens = 0

    def _try_add(
        c: RetrievedChunk,
        *,
        rerank_score: float,
        is_expanded: bool,
    ) -> bool:
        nonlocal used_tokens
        if c.chunk_id in seen_ids:
            return False
        if len(selected) >= max_chunks:
            return False
        if used_tokens + c.token_count > token_budget:
            return False
        seen_ids.add(c.chunk_id)
        used_tokens += c.token_count
        selected.append(
            PackedContextItem(
                chunk_id=c.chunk_id,
                document_id=c.document_id,
                parent_chunk_id=c.parent_chunk_id,
                chunk_index=c.chunk_index,
                heading_breadcrumb=c.heading_breadcrumb,
                section_title=c.section_title,
                content=c.content,
                token_count=c.token_count,
                rrf_score=c.rrf_score,
                rerank_score=rerank_score,
                is_expanded_context=is_expanded,
            )
        )
        return True

    for item in reranked:
        if len(selected) >= max_chunks or used_tokens >= token_budget:
            break

        added_primary = _try_add(
            item.chunk,
            rerank_score=item.rerank_score,
            is_expanded=False,
        )
        if not added_primary:
            continue

        # Expand adjacent parent/sibling chunks when a strong match is found
        if (
            expand_siblings
            and conn is not None
            and ctx is not None
            and item.rerank_score >= sibling_score_threshold
        ):
            siblings = _fetch_adjacent_chunks(conn, ctx, item.chunk, window=1)
            for sib in siblings:
                if len(selected) >= max_chunks or used_tokens >= token_budget:
                    break
                _try_add(
                    sib,
                    rerank_score=round(item.rerank_score * 0.85, 6),
                    is_expanded=True,
                )

    return PackedContextResult(
        items=selected,
        total_tokens=used_tokens,
        token_budget=token_budget,
        max_chunks=max_chunks,
        top_rerank_score=top_score,
    )