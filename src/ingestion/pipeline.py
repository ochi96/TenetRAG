from __future__ import annotations

from dataclasses import dataclass
from typing import Protocol
from uuid import UUID, uuid4

from src.ingestion.chunker import ChunkerConfig, chunk_document
from src.ingestion.models import ChunkRecord, ParsedDocument


class DBConnection(Protocol):
    """Minimal protocol compatible with psycopg connections and test doubles."""

    def execute(self, query: str, params: tuple | None = None): ...
    def commit(self) -> None: ...
    def rollback(self) -> None: ...


@dataclass(frozen=True)
class IngestionSummary:
    document_id: UUID
    tenant_id: str
    content_hash: str
    status: str  # "unchanged" | "inserted" | "updated"
    total_chunks: int
    upserted_chunks: int
    deleted_stale_chunks: int


def _resolve_document_id(conn: DBConnection, tenant_id: str, source_uri: str) -> tuple[UUID, str | None, int]:
    """Return existing (document_id, content_hash, version) or allocate a new UUID."""
    row = conn.execute(
        """
        SELECT document_id, content_hash, version
        FROM documents
        WHERE tenant_id = %s AND source_uri = %s
        """,
        (tenant_id, source_uri),
    ).fetchone()
    if row is None:
        return uuid4(), None, 0
    return UUID(str(row[0])), str(row[1]), int(row[2])


def _upsert_document(
    conn: DBConnection,
    *,
    document_id: UUID,
    doc: ParsedDocument,
    next_version: int,
) -> None:
    conn.execute(
        """
        INSERT INTO documents (
            document_id, tenant_id, source_uri, title, doc_type, content_hash, version
        )
        VALUES (%s, %s, %s, %s, %s, %s, %s)
        ON CONFLICT (tenant_id, source_uri) DO UPDATE SET
            title = EXCLUDED.title,
            doc_type = EXCLUDED.doc_type,
            content_hash = EXCLUDED.content_hash,
            version = EXCLUDED.version,
            updated_at = NOW()
        """,
        (
            str(document_id),
            doc.tenant_id,
            doc.source_uri,
            doc.title,
            doc.doc_type.value,
            doc.content_hash,
            next_version,
        ),
    )


def _upsert_tenant_acl(
    conn: DBConnection,
    *,
    tenant_id: str,
    document_id: UUID,
    allowed_roles: list[str],
) -> None:
    conn.execute(
        """
        INSERT INTO tenant_acls (acl_id, tenant_id, document_id, allowed_roles)
        VALUES (%s, %s, %s, %s)
        ON CONFLICT (tenant_id, document_id) DO UPDATE SET
            allowed_roles = EXCLUDED.allowed_roles
        """,
        (str(uuid4()), tenant_id, str(document_id), allowed_roles),
    )


def _sync_chunks(
    conn: DBConnection,
    *,
    tenant_id: str,
    document_id: UUID,
    chunks: list[ChunkRecord],
) -> tuple[int, int]:
    """Upsert current chunks and delete stale chunks for this document; return (upserted, deleted)."""
    existing_rows = conn.execute(
        """
        SELECT chunk_index, content_hash
        FROM chunks
        WHERE tenant_id = %s AND document_id = %s
        """,
        (tenant_id, str(document_id)),
    ).fetchall()
    existing_by_index = {int(r[0]): str(r[1]) for r in existing_rows}

    upserted = 0
    active_indices: list[int] = []

    for chunk in chunks:
        active_indices.append(chunk.chunk_index)
        prev_hash = existing_by_index.get(chunk.chunk_index)
        if prev_hash == chunk.content_hash:
            # Chunk content and position are unchanged; keep existing row/embedding
            continue

        conn.execute(
            """
            INSERT INTO chunks (
                chunk_id,
                tenant_id,
                document_id,
                parent_chunk_id,
                chunk_index,
                heading_breadcrumb,
                section_title,
                content,
                content_hash,
                token_count
            )
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
            ON CONFLICT (tenant_id, document_id, chunk_index) DO UPDATE SET
                parent_chunk_id = EXCLUDED.parent_chunk_id,
                heading_breadcrumb = EXCLUDED.heading_breadcrumb,
                section_title = EXCLUDED.section_title,
                content = EXCLUDED.content,
                content_hash = EXCLUDED.content_hash,
                token_count = EXCLUDED.token_count,
                embedding = NULL,
                updated_at = NOW()
            """,
            (
                str(chunk.chunk_id),
                tenant_id,
                str(document_id),
                str(chunk.parent_chunk_id) if chunk.parent_chunk_id else None,
                chunk.chunk_index,
                chunk.heading_breadcrumb,
                chunk.section_title,
                chunk.content,
                chunk.content_hash,
                chunk.token_count,
            ),
        )
        upserted += 1

    if active_indices:
        deleted_cursor = conn.execute(
            """
            DELETE FROM chunks
            WHERE tenant_id = %s
              AND document_id = %s
              AND NOT (chunk_index = ANY(%s))
            """,
            (tenant_id, str(document_id), active_indices),
        )
        deleted = max(0, getattr(deleted_cursor, "rowcount", 0) or 0)
    else:
        deleted_cursor = conn.execute(
            """
            DELETE FROM chunks
            WHERE tenant_id = %s AND document_id = %s
            """,
            (tenant_id, str(document_id)),
        )
        deleted = max(0, getattr(deleted_cursor, "rowcount", 0) or 0)

    return upserted, deleted


def ingest_document(
    conn: DBConnection,
    doc: ParsedDocument,
    chunker_config: ChunkerConfig | None = None,
) -> IngestionSummary:
    """Idempotently ingest or update a ParsedDocument and its chunks inside a transaction."""
    try:
        doc_id, prev_doc_hash, prev_version = _resolve_document_id(
            conn, doc.tenant_id, doc.source_uri
        )
        chunks = chunk_document(doc, config=chunker_config)

        if prev_doc_hash is None:
            status = "inserted"
            next_version = 1
        elif prev_doc_hash == doc.content_hash:
            status = "unchanged"
            next_version = prev_version
        else:
            status = "updated"
            next_version = prev_version + 1

        _upsert_document(conn, document_id=doc_id, doc=doc, next_version=next_version)
        _upsert_tenant_acl(
            conn,
            tenant_id=doc.tenant_id,
            document_id=doc_id,
            allowed_roles=doc.allowed_roles,
        )

        if status == "unchanged":
            # Still verify chunk sync in case an earlier run stopped mid-way
            upserted, deleted = _sync_chunks(
                conn, tenant_id=doc.tenant_id, document_id=doc_id, chunks=chunks
            )
        else:
            upserted, deleted = _sync_chunks(
                conn, tenant_id=doc.tenant_id, document_id=doc_id, chunks=chunks
            )

        conn.commit()
        return IngestionSummary(
            document_id=doc_id,
            tenant_id=doc.tenant_id,
            content_hash=doc.content_hash,
            status=status,
            total_chunks=len(chunks),
            upserted_chunks=upserted,
            deleted_stale_chunks=deleted,
        )
    except Exception:
        conn.rollback()
        raise