from __future__ import annotations

import json
import os
import re
from dataclasses import dataclass
from typing import Protocol, Sequence
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, field_validator

from src.retrieval.reranker import PackedContextItem, PackedContextResult

_SENTENCE_SPLIT_RE = re.compile(r"(?<=[.!?])\s+|\n+")
_WORD_RE = re.compile(r"[a-z0-9_./:-]+")


class CitedClaim(BaseModel):
    model_config = ConfigDict(extra="forbid")

    statement: str = Field(min_length=1)
    chunk_ids: list[str] = Field(min_length=1)

    @field_validator("chunk_ids")
    @classmethod
    def normalize_and_validate_uuids(cls, values: list[str]) -> list[str]:
        cleaned: list[str] = []
        seen: set[str] = set()
        for raw in values:
            parsed = str(UUID(raw.strip()))
            if parsed not in seen:
                seen.add(parsed)
                cleaned.append(parsed)
        if not cleaned:
            raise ValueError("At least one valid chunk_id is required per claim")
        return cleaned


class SynthesisResult(BaseModel):
    model_config = ConfigDict(extra="forbid")

    query: str
    abstained: bool
    abstention_reason: str | None = None
    answer: str
    claims: list[CitedClaim] = Field(default_factory=list)
    cited_chunk_ids: list[str] = Field(default_factory=list)
    top_rerank_score: float | None = None
    packed_token_count: int = 0


@dataclass(frozen=True)
class SynthesisConfig:
    min_rerank_score: float = 0.15
    max_claims: int = 5
    max_tokens: int = 1024
    temperature: float = 0.0


class GeneratorProvider(Protocol):
    """Provider-agnostic grounded synthesis interface."""

    def generate(
        self,
        *,
        query: str,
        packed_items: Sequence[PackedContextItem],
        config: SynthesisConfig,
    ) -> tuple[str, list[CitedClaim]]: ...


class ExtractiveSynthesisProvider:
    """Deterministic, zero-dependency synthesizer grounded strictly in packed chunks.

    Selects sentences from packed chunks with highest query-token overlap and
    attaches the exact `chunk_id`s of the source chunks that supply each claim.
    """

    def generate(
        self,
        *,
        query: str,
        packed_items: Sequence[PackedContextItem],
        config: SynthesisConfig,
    ) -> tuple[str, list[CitedClaim]]:
        q_terms = {t for t in _WORD_RE.findall(query.lower()) if len(t) > 1}
        scored_candidates: list[tuple[float, str, str]] = []

        for item in packed_items:
            cid = str(item.chunk_id)
            raw_parts = _SENTENCE_SPLIT_RE.split(item.content.strip())
            for part in raw_parts:
                cleaned = " ".join(part.split()).strip(" -*")
                if len(cleaned) < 12:
                    continue
                p_terms = set(_WORD_RE.findall(cleaned.lower()))
                if not p_terms:
                    continue
                overlap = (
                    sum(1 for term in q_terms if term in p_terms) / len(q_terms)
                    if q_terms
                    else 0.2
                )
                # Slight boost for primary (non-expanded) high-rank chunks
                expansion_penalty = 0.85 if item.is_expanded_context else 1.0
                score = (overlap + 0.05 * item.rerank_score) * expansion_penalty
                scored_candidates.append((score, cleaned, cid))

        scored_candidates.sort(key=lambda x: (-x[0], len(x[1])))

        claims: list[CitedClaim] = []
        used_statements: set[str] = set()
        for score, statement, cid in scored_candidates:
            if len(claims) >= config.max_claims:
                break
            if q_terms and score < 0.05:
                continue
            norm_stmt = statement.lower()
            if norm_stmt in used_statements:
                continue
            used_statements.add(norm_stmt)
            claims.append(CitedClaim(statement=statement, chunk_ids=[cid]))

        if not claims and packed_items:
            first = packed_items[0]
            fallback_text = " ".join(first.content.strip().split())[:280].strip()
            if fallback_text:
                claims.append(
                    CitedClaim(statement=fallback_text, chunk_ids=[str(first.chunk_id)])
                )

        if not claims:
            return "", []

        answer_parts = [
            f"{c.statement} [{' '.join(f'[{cid}]' for cid in c.chunk_ids)}]"
            for c in claims
        ]
        return " ".join(answer_parts), claims


SYNTHESIS_JSON_SCHEMA: dict[str, object] = {
    "type": "object",
    "additionalProperties": False,
    "required": ["abstained", "abstention_reason", "answer", "claims"],
    "properties": {
        "abstained": {"type": "boolean"},
        "abstention_reason": {"type": ["string", "null"]},
        "answer": {"type": "string"},
        "claims": {
            "type": "array",
            "items": {
                "type": "object",
                "additionalProperties": False,
                "required": ["statement", "chunk_ids"],
                "properties": {
                    "statement": {"type": "string"},
                    "chunk_ids": {
                        "type": "array",
                        "items": {"type": "string"},
                    },
                },
            },
        },
    },
}


class BedrockConverseSynthesizer:
    """Amazon Bedrock Converse synthesizer using structured JSON Schema outputs."""

    def __init__(
        self,
        model_id: str | None = None,
        region_name: str | None = None,
        client: object | None = None,
    ) -> None:
        self.model_id = model_id or os.getenv(
            "BEDROCK_SYNTHESIS_MODEL_ID", "anthropic.claude-haiku-4-5-20251001-v1:0"
        )
        if client is not None:
            self._client = client
        else:
            import boto3

            self._client = boto3.client(
                "bedrock-runtime",
                region_name=region_name or os.getenv("AWS_REGION", "us-east-1"),
            )

    def generate(
        self,
        *,
        query: str,
        packed_items: Sequence[PackedContextItem],
        config: SynthesisConfig,
    ) -> tuple[str, list[CitedClaim]]:
        context_blocks = "\n\n".join(
            f"[chunk_id={item.chunk_id} | breadcrumb={item.heading_breadcrumb}]\n{item.content}"
            for item in packed_items
        )
        system_prompt = (
            "You are TenetRAG's grounded synthesis engine. Answer strictly from the "
            "provided context chunks. Every factual claim must cite one or more exact "
            "chunk_id values from the provided context. If the context does not contain "
            "sufficient evidence to answer accurately, set abstained=true and explain why."
        )
        user_prompt = f"Question:\n{query}\n\nAuthorized Context Chunks:\n{context_blocks}"

        response = self._client.converse(  # type: ignore[attr-defined]
            modelId=self.model_id,
            system=[{"text": system_prompt}],
            messages=[{"role": "user", "content": [{"text": user_prompt}]}],
            inferenceConfig={
                "maxTokens": config.max_tokens,
                "temperature": config.temperature,
            },
            outputConfig={
                "textFormat": {
                    "type": "json_schema",
                    "structure": {
                        "jsonSchema": {
                            "name": "GroundedSynthesisOutput",
                            "description": "Grounded answer with per-claim chunk_id citations or abstention",
                            "schema": json.dumps(SYNTHESIS_JSON_SCHEMA),
                        }
                    },
                }
            },
        )

        stop_reason = response.get("stopReason")
        if stop_reason == "guardrail_intervened":
            return "Abstained due to content guardrail policy.", []

        content_blocks = response.get("output", {}).get("message", {}).get("content", [])
        raw_text = next(
            (b["text"] for b in content_blocks if isinstance(b, dict) and "text" in b),
            "",
        )
        parsed = json.loads(raw_text)
        if parsed.get("abstained"):
            reason = parsed.get("abstention_reason") or "Insufficient evidence in context."
            return reason, []

        claims = [CitedClaim.model_validate(c) for c in parsed.get("claims", [])]
        answer = str(parsed.get("answer", "")).strip()
        return answer, claims


def _abstain_result(
    *,
    query: str,
    reason: str,
    top_rerank_score: float | None,
    packed_token_count: int,
) -> SynthesisResult:
    return SynthesisResult(
        query=query,
        abstained=True,
        abstention_reason=reason,
        answer=f"I cannot provide a verified answer: {reason}",
        claims=[],
        cited_chunk_ids=[],
        top_rerank_score=top_rerank_score,
        packed_token_count=packed_token_count,
    )


def synthesize_answer(
    query: str,
    packed: PackedContextResult,
    generator: GeneratorProvider,
    *,
    config: SynthesisConfig = SynthesisConfig(),
) -> SynthesisResult:
    """Run abstention gate and synthesize a grounded answer from packed chunks."""
    cleaned_query = query.strip()
    top_score = packed.top_rerank_score

    if not packed.items:
        return _abstain_result(
            query=cleaned_query,
            reason="No authorized context chunks were retrieved within the token budget.",
            top_rerank_score=top_score,
            packed_token_count=packed.total_tokens,
        )

    if top_score is not None and top_score < config.min_rerank_score:
        return _abstain_result(
            query=cleaned_query,
            reason=(
                f"Top reranker relevance score ({top_score:.4f}) is below the "
                f"abstention threshold ({config.min_rerank_score:.4f})."
            ),
            top_rerank_score=top_score,
            packed_token_count=packed.total_tokens,
        )

    raw_answer, claims = generator.generate(
        query=cleaned_query,
        packed_items=packed.items,
        config=config,
    )

    if not claims or not raw_answer.strip():
        return _abstain_result(
            query=cleaned_query,
            reason="No grounded claims could be derived from the provided context.",
            top_rerank_score=top_score,
            packed_token_count=packed.total_tokens,
        )

    cited_ids: list[str] = []
    seen_ids: set[str] = set()
    for claim in claims:
        for cid in claim.chunk_ids:
            if cid not in seen_ids:
                seen_ids.add(cid)
                cited_ids.append(cid)

    return SynthesisResult(
        query=cleaned_query,
        abstained=False,
        abstention_reason=None,
        answer=raw_answer.strip(),
        claims=claims,
        cited_chunk_ids=cited_ids,
        top_rerank_score=top_score,
        packed_token_count=packed.total_tokens,
    )