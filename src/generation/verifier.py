from __future__ import annotations

from dataclasses import dataclass

from src.generation.synthesizer import SynthesisResult
from src.retrieval.reranker import PackedContextResult


@dataclass(frozen=True)
class VerificationReport:
    passed: bool
    invalid_chunk_ids: list[str]
    ungrounded_claims: int
    reasons: list[str]


def verify_synthesis(
    result: SynthesisResult,
    packed: PackedContextResult,
    *,
    strict_downgrade_on_failure: bool = True,
) -> tuple[SynthesisResult, VerificationReport]:
    """Verify that all cited chunk_ids exist in packed context and claims are grounded.

    If `strict_downgrade_on_failure` is True and a non-abstained result cites
    unknown chunk_ids or has empty claims, converts it into an explicit abstention
    so unverified claims are never surfaced as grounded answers.
    """
    allowed_ids = {str(item.chunk_id) for item in packed.items}
    reasons: list[str] = []
    invalid_ids: list[str] = []
    ungrounded_claims = 0

    if result.abstained:
        if result.claims:
            reasons.append("Abstained synthesis must not emit claims.")
        if not result.abstention_reason:
            reasons.append("Abstained synthesis is missing abstention_reason.")
        passed = len(reasons) == 0
        return result, VerificationReport(
            passed=passed,
            invalid_chunk_ids=[],
            ungrounded_claims=0,
            reasons=reasons,
        )

    if not result.claims:
        ungrounded_claims += 1
        reasons.append("Non-abstained answer contains zero claims.")

    for idx, claim in enumerate(result.claims):
        if not claim.statement.strip() or not claim.chunk_ids:
            ungrounded_claims += 1
            reasons.append(f"Claim {idx} lacks a statement or chunk_id citations.")
            continue
        for cid in claim.chunk_ids:
            if cid not in allowed_ids and cid not in invalid_ids:
                invalid_ids.append(cid)
                reasons.append(f"Claim {idx} cites chunk_id {cid!r} not in packed context.")

    for cid in result.cited_chunk_ids:
        if cid not in allowed_ids and cid not in invalid_ids:
            invalid_ids.append(cid)
            reasons.append(f"Top-level cited_chunk_ids includes {cid!r} not in packed context.")

    if not reasons:
        return result, VerificationReport(
            passed=True,
            invalid_chunk_ids=[],
            ungrounded_claims=0,
            reasons=[],
        )

    if not strict_downgrade_on_failure:
        return result, VerificationReport(
            passed=False,
            invalid_chunk_ids=invalid_ids,
            ungrounded_claims=ungrounded_claims,
            reasons=reasons,
        )

    downgraded = SynthesisResult(
        query=result.query,
        abstained=True,
        abstention_reason="Grounding verification failed: " + "; ".join(reasons),
        answer="I cannot provide a verified answer because claim citations could not be verified against the retrieved context.",
        claims=[],
        cited_chunk_ids=[],
        top_rerank_score=result.top_rerank_score,
        packed_token_count=result.packed_token_count,
    )
    return downgraded, VerificationReport(
        passed=False,
        invalid_chunk_ids=invalid_ids,
        ungrounded_claims=ungrounded_claims,
        reasons=reasons,
    )