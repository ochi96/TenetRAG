from __future__ import annotations

import os
from uuid import uuid4

import psycopg
import pytest

from src.ingestion.chunker import ChunkerConfig
from src.ingestion.models import DocType, ParsedDocument, SectionNode
from src.ingestion.pipeline import ingest_document
from src.retrieval.acl import AccessContext
from src.retrieval.embeddings import DeterministicLocalEmbedder, backfill_missing_embeddings
from src.retrieval.hybrid import retrieve_hybrid, search_dense, search_lexical

DB_URL = os.getenv(
    "TENETRAG_TEST_DB_URL",
    "postgresql://tenetrag:tenetrag_dev_password@localhost:5432/tenetrag",
)


def _make_doc(
    *,
    tenant_id: str,
    slug: str,
    title: str,
    allowed_roles: list[str],
    body: str,
) -> ParsedDocument:
    return ParsedDocument(
        tenant_id=tenant_id,
        source_uri=f"s3://tenetrag-test-bucket/{tenant_id}/{slug}.md",
        title=title,
        doc_type=DocType.MARKDOWN,
        allowed_roles=allowed_roles,
        raw_text=f"# {title}\n\n{body}",
        sections=[
            SectionNode(
                title=title,
                breadcrumb=["Runbooks", title],
                level=2,
                content=body,
            )
        ],
    )


@pytest.fixture()
def seeded_db():
    """Seed isolated test records for acme_corp and globex_inc and clean up afterward."""
    run_tag = uuid4().hex[:8]
    acme_tenant = f"acme_corp_{run_tag}"
    globex_tenant = f"globex_inc_{run_tag}"
    embedder = DeterministicLocalEmbedder()

    secret_admin_text = (
        "CRITICAL-SECRET-KMS-9941: Master KMS root key rotation override procedure "
        "and HSM quorum recovery token for admin operators only."
    )
    eng_runbook_text = (
        "Engineering deployment runbook: blue-green ECS rollout health checks, "
        "pgvector HNSW index vacuuming, and staging rollback steps."
    )
    intern_onboarding_text = (
        "Intern onboarding guide: setting up local Docker Compose, running unit tests, "
        "and requesting sandbox credentials."
    )
    globex_admin_text = (
        "CRITICAL-SECRET-KMS-9941: Globex master KMS root key rotation override "
        "procedure and HSM quorum recovery token for globex admins."
    )

    docs = [
        _make_doc(
            tenant_id=acme_tenant,
            slug="admin-kms-override",
            title="KMS Root Override",
            allowed_roles=["admin"],
            body=secret_admin_text,
        ),
        _make_doc(
            tenant_id=acme_tenant,
            slug="eng-deploy-runbook",
            title="ECS Deployment Runbook",
            allowed_roles=["engineer", "admin"],
            body=eng_runbook_text,
        ),
        _make_doc(
            tenant_id=acme_tenant,
            slug="intern-onboarding",
            title="Intern Sandbox Guide",
            allowed_roles=["intern", "engineer", "admin"],
            body=intern_onboarding_text,
        ),
        _make_doc(
            tenant_id=globex_tenant,
            slug="globex-kms-override",
            title="Globex KMS Root Override",
            allowed_roles=["admin"],
            body=globex_admin_text,
        ),
    ]

    with psycopg.connect(DB_URL) as conn:
        for doc in docs:
            ingest_document(
                conn,
                doc,
                chunker_config=ChunkerConfig(max_tokens=200, overlap_tokens=20),
            )
        backfill_missing_embeddings(conn, embedder, tenant_id=acme_tenant)
        backfill_missing_embeddings(conn, embedder, tenant_id=globex_tenant)

        try:
            yield {
                "conn": conn,
                "embedder": embedder,
                "acme_tenant": acme_tenant,
                "globex_tenant": globex_tenant,
                "secret_admin_text": secret_admin_text,
            }
        finally:
            conn.execute(
                "DELETE FROM documents WHERE tenant_id = ANY(%s)",
                ([acme_tenant, globex_tenant],),
            )
            conn.commit()


def test_intern_cannot_retrieve_admin_doc_even_with_near_identical_query(seeded_db):
    conn = seeded_db["conn"]
    embedder = seeded_db["embedder"]
    acme = seeded_db["acme_tenant"]

    # Query intentionally mirrors the admin-only chunk almost word-for-word
    high_sim_query = (
        "CRITICAL-SECRET-KMS-9941: Master KMS root key rotation override procedure "
        "and HSM quorum recovery token for admin operators"
    )
    ctx = AccessContext(tenant_id=acme, roles=["intern"])

    hits = retrieve_hybrid(conn, ctx, high_sim_query, embedder, top_n=10)
    combined_text = "\n".join(h.content for h in hits)

    assert "CRITICAL-SECRET-KMS-9941" not in combined_text
    assert "ECS Deployment Runbook" not in combined_text
    assert all("Intern Sandbox Guide" in h.heading_breadcrumb for h in hits)


def test_cross_tenant_isolation_blocks_other_org_even_for_admin(seeded_db):
    conn = seeded_db["conn"]
    embedder = seeded_db["embedder"]
    acme = seeded_db["acme_tenant"]
    globex = seeded_db["globex_tenant"]

    globex_admin_ctx = AccessContext(tenant_id=globex, roles=["admin", "engineer", "intern"])
    query_vec = embedder.embed_query(seeded_db["secret_admin_text"])

    dense_hits = search_dense(conn, globex_admin_ctx, query_vec, limit=10)
    lex_hits = search_lexical(conn, globex_admin_ctx, "CRITICAL-SECRET-KMS-9941", limit=10)
    hybrid_hits = retrieve_hybrid(
        conn, globex_admin_ctx, seeded_db["secret_admin_text"], embedder, top_n=10
    )

    # Verify none of the returned chunk IDs belong to acme_corp
    acme_chunk_ids = {
        str(r[0])
        for r in conn.execute(
            "SELECT chunk_id FROM chunks WHERE tenant_id = %s", (acme,)
        ).fetchall()
    }
    returned_ids = {
        str(h.chunk_id) for h in (*dense_hits, *lex_hits, *hybrid_hits)
    }
    assert returned_ids.isdisjoint(acme_chunk_ids)


def test_engineer_sees_eng_and_intern_docs_but_not_admin_only_doc(seeded_db):
    conn = seeded_db["conn"]
    embedder = seeded_db["embedder"]
    acme = seeded_db["acme_tenant"]

    eng_ctx = AccessContext(tenant_id=acme, roles=["engineer"])
    hits = retrieve_hybrid(
        conn, eng_ctx, "ECS rollout runbook KMS override intern guide", embedder, top_n=10
    )
    breadcrumbs = {h.heading_breadcrumb for h in hits}
    combined_text = "\n".join(h.content for h in hits)

    assert "CRITICAL-SECRET-KMS-9941" not in combined_text
    assert any("ECS Deployment Runbook" in b for b in breadcrumbs)
    assert any("Intern Sandbox Guide" in b for b in breadcrumbs)


def test_admin_can_retrieve_admin_only_doc_within_own_tenant(seeded_db):
    conn = seeded_db["conn"]
    embedder = seeded_db["embedder"]
    acme = seeded_db["acme_tenant"]

    admin_ctx = AccessContext(tenant_id=acme, roles=["admin"])
    hits = retrieve_hybrid(
        conn, admin_ctx, "CRITICAL-SECRET-KMS-9941 HSM quorum recovery", embedder, top_n=5
    )

    assert len(hits) >= 1
    assert "CRITICAL-SECRET-KMS-9941" in hits[0].content