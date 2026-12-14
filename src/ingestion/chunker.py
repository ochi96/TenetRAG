from __future__ import annotations

import re
from dataclasses import dataclass

from src.ingestion.models import ChunkRecord, ParsedDocument, SectionNode, compute_sha256


@dataclass(frozen=True)
class ChunkerConfig:
    max_tokens: int = 350
    overlap_tokens: int = 50
    include_breadcrumb_in_text: bool = True

    def __post_init__(self) -> None:
        if self.max_tokens < 50:
            raise ValueError("max_tokens must be at least 50")
        if self.overlap_tokens < 0 or self.overlap_tokens >= self.max_tokens:
            raise ValueError("overlap_tokens must be >= 0 and strictly less than max_tokens")


def estimate_tokens(text: str) -> int:
    """Fast deterministic token estimator (~0.75 words/token approximation)."""
    words = text.split()
    if not words:
        return 1
    return max(1, int(round(len(words) / 0.75)))


def _split_oversized_block(block: str, max_tokens: int) -> list[str]:
    """Split a single long paragraph/code block into smaller pieces within token limits."""
    if estimate_tokens(block) <= max_tokens:
        return [block]

    sentences = re.split(r"(?<=[.!?])\s+", block)
    if len(sentences) > 1:
        pieces: list[str] = []
        current: list[str] = []
        for sent in sentences:
            candidate = " ".join(current + [sent]).strip()
            if current and estimate_tokens(candidate) > max_tokens:
                pieces.append(" ".join(current).strip())
                current = [sent]
            else:
                current.append(sent)
        if current:
            pieces.append(" ".join(current).strip())
        if all(estimate_tokens(p) <= max_tokens for p in pieces):
            return pieces

    # Fallback: hard word windowing for unpunctuated dumps or long code lines
    words = block.split()
    max_words = max(1, int(max_tokens * 0.75))
    return [
        " ".join(words[i : i + max_words])
        for i in range(0, len(words), max_words)
        if words[i : i + max_words]
    ]


def _tail_overlap(text: str, overlap_tokens: int) -> str:
    """Take trailing words matching approximate token overlap budget."""
    if overlap_tokens <= 0:
        return ""
    words = text.split()
    keep_words = max(1, int(overlap_tokens * 0.75))
    return " ".join(words[-keep_words:])


def _format_chunk_content(section: SectionNode, body: str, config: ChunkerConfig) -> str:
    breadcrumb = section.breadcrumb_str
    if config.include_breadcrumb_in_text and breadcrumb:
        return f"[{breadcrumb}]\n\n{body.strip()}".strip()
    return body.strip()


def chunk_document(
    document: ParsedDocument, config: ChunkerConfig | None = None
) -> list[ChunkRecord]:
    """Convert a ParsedDocument into ordered, breadcrumb-aware ChunkRecords."""
    cfg = config or ChunkerConfig()
    records: list[ChunkRecord] = []
    chunk_idx = 0

    for section in document.sections:
        breadcrumb_prefix = (
            f"[{section.breadcrumb_str}]\n\n"
            if cfg.include_breadcrumb_in_text and section.breadcrumb_str
            else ""
        )
        prefix_tokens = estimate_tokens(breadcrumb_prefix)
        effective_budget = max(40, cfg.max_tokens - prefix_tokens)

        raw_blocks = [
            part.strip()
            for part in re.split(r"\n\s*\n", section.content)
            if part.strip()
        ]
        atomic_units: list[str] = []
        for blk in raw_blocks:
            atomic_units.extend(_split_oversized_block(blk, effective_budget))

        section_units: list[str] = []
        current_parts: list[str] = []

        for unit in atomic_units:
            tentative_body = "\n\n".join(current_parts + [unit]).strip()
            if current_parts and estimate_tokens(tentative_body) > effective_budget:
                section_units.append("\n\n".join(current_parts).strip())
                tail = _tail_overlap("\n\n".join(current_parts), cfg.overlap_tokens)
                current_parts = [tail, unit] if tail else [unit]
                # Guard against overlap + unit exceeding budget
                while len(current_parts) > 1 and estimate_tokens("\n\n".join(current_parts)) > effective_budget:
                    current_parts.pop(0)
            else:
                current_parts.append(unit)

        if current_parts:
            section_units.append("\n\n".join(current_parts).strip())

        section_parent_id = None
        for idx_in_section, body_text in enumerate(section_units):
            formatted = _format_chunk_content(section, body_text, cfg)
            record = ChunkRecord(
                tenant_id=document.tenant_id,
                parent_chunk_id=None if idx_in_section == 0 else section_parent_id,
                chunk_index=chunk_idx,
                heading_breadcrumb=section.breadcrumb_str,
                section_title=section.title,
                content=formatted,
                content_hash=compute_sha256(formatted),
                token_count=estimate_tokens(formatted),
            )
            if idx_in_section == 0:
                section_parent_id = record.chunk_id
            records.append(record)
            chunk_idx += 1

    return records