CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS pg_trgm;

-- 1. Documents table: tracks source files, versions, and document-level hashes
CREATE TABLE IF NOT EXISTS documents (
    document_id     UUID PRIMARY KEY,
    tenant_id       TEXT NOT NULL,
    source_uri      TEXT NOT NULL,
    title           TEXT NOT NULL,
    doc_type        TEXT NOT NULL CHECK (doc_type IN ('markdown', 'html', 'pdf')),
    content_hash    TEXT NOT NULL,
    version         INTEGER NOT NULL DEFAULT 1,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (tenant_id, source_uri)
);

CREATE INDEX IF NOT EXISTS idx_documents_tenant ON documents (tenant_id);

-- 2. Tenant ACLs table: maps documents/sections to permitted roles within a tenant
CREATE TABLE IF NOT EXISTS tenant_acls (
    acl_id          UUID PRIMARY KEY,
    tenant_id       TEXT NOT NULL,
    document_id     UUID NOT NULL REFERENCES documents (document_id) ON DELETE CASCADE,
    allowed_roles   TEXT[] NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (tenant_id, document_id)
);

CREATE INDEX IF NOT EXISTS idx_tenant_acls_tenant ON tenant_acls (tenant_id);
CREATE INDEX IF NOT EXISTS idx_tenant_acls_roles_gin ON tenant_acls USING GIN (allowed_roles);

-- 3. Chunks table: stores structured chunks, breadcrumbs, hashes, vectors, and tsvector
CREATE TABLE IF NOT EXISTS chunks (
    chunk_id          UUID PRIMARY KEY,
    tenant_id         TEXT NOT NULL,
    document_id       UUID NOT NULL REFERENCES documents (document_id) ON DELETE CASCADE,
    parent_chunk_id   UUID REFERENCES chunks (chunk_id) ON DELETE SET NULL,
    chunk_index       INTEGER NOT NULL,
    heading_breadcrumb TEXT NOT NULL DEFAULT '',
    section_title     TEXT NOT NULL DEFAULT '',
    content           TEXT NOT NULL,
    content_hash      TEXT NOT NULL,
    token_count       INTEGER NOT NULL DEFAULT 0,
    embedding         VECTOR(1024),
    search_tsv        TSVECTOR GENERATED ALWAYS AS (
        setweight(to_tsvector('english', coalesce(heading_breadcrumb, '')), 'A') ||
        setweight(to_tsvector('english', coalesce(section_title, '')), 'B') ||
        setweight(to_tsvector('english', coalesce(content, '')), 'C')
    ) STORED,
    created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (tenant_id, document_id, chunk_index)
);

CREATE INDEX IF NOT EXISTS idx_chunks_tenant_doc ON chunks (tenant_id, document_id);
CREATE INDEX IF NOT EXISTS idx_chunks_content_hash ON chunks (tenant_id, content_hash);
CREATE INDEX IF NOT EXISTS idx_chunks_tsv_gin ON chunks USING GIN (search_tsv);
CREATE INDEX IF NOT EXISTS idx_chunks_embedding_hnsw ON chunks USING HNSW (embedding vector_cosine_ops);