from __future__ import annotations

import hashlib
from datetime import datetime, timezone
from enum import StrEnum
from typing import Any
from uuid import UUID, uuid4

from pydantic import BaseModel, Field, field_validator


def compute_sha256(text: str) -> str:
    """Return deterministic SHA-256 hex digest for normalized UTF-8 content."""
    normalized = text.replace("\r\n", "\n").strip()
    return hashlib.sha256(normalized.encode("utf-8")).hexdigest()


class DocType(StrEnum):
    MARKDOWN = "markdown"
    HTML = "html"
    PDF = "pdf"


class SectionNode(BaseModel):
    """Structured section extracted from a document before chunking."""

    title: str
    breadcrumb: list[str] = Field(default_factory=list)
    level: int = Field(ge=1, le=6, default=1)
    content: str
    metadata: dict[str, Any] = Field(default_factory=dict)

    @property
    def breadcrumb_str(self) -> str:
        return " > ".join(part.strip() for part in self.breadcrumb if part.strip())


class ParsedDocument(BaseModel):
    """Output of a document parser prior to chunking."""

    tenant_id: str = Field(min_length=1)
    source_uri: str = Field(min_length=1)
    title: str = Field(min_length=1)
    doc_type: DocType
    allowed_roles: list[str] = Field(min_length=1)
    sections: list[SectionNode] = Field(min_length=1)
    raw_text: str = Field(min_length=1)

    @field_validator("tenant_id")
    @classmethod
    def validate_tenant_id(cls, value: str) -> str:
        cleaned = value.strip()
        if not cleaned:
            raise ValueError("tenant_id cannot be blank")
        return cleaned

    @field_validator("allowed_roles")
    @classmethod
    def normalize_roles(cls, roles: list[str]) -> list[str]:
        cleaned = sorted({r.strip().lower() for r in roles if r.strip()})
        if not cleaned:
            raise ValueError("allowed_roles must contain at least one non-empty role")
        return cleaned

    @property
    def content_hash(self) -> str:
        return compute_sha256(self.raw_text)


class ChunkRecord(BaseModel):
    """Chunk ready for persistence into PostgreSQL `chunks`."""

    chunk_id: UUID = Field(default_factory=uuid4)
    tenant_id: str
    document_id: UUID | None = None
    parent_chunk_id: UUID | None = None
    chunk_index: int = Field(ge=0)
    heading_breadcrumb: str = ""
    section_title: str = ""
    content: str = Field(min_length=1)
    content_hash: str
    token_count: int = Field(ge=1)
    created_at: datetime = Field(default_factory=lambda: datetime.now(timezone.utc))