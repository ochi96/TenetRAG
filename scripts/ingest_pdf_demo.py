
from pathlib import Path
import psycopg

from src.ingestion.chunker import ChunkerConfig
from src.ingestion.parsers import parse_pdf_bytes
from src.ingestion.pipeline import ingest_document

# from ..src.

DB_URL = "postgresql://tenetrag:tenetrag_dev_password@localhost:5432/tenetrag"
pdf_path = Path("documents/sample_doc.pdf")  # <-- change to your PDF path

pdf_bytes = pdf_path.read_bytes()

parsed_doc = parse_pdf_bytes(
    tenant_id="acme_corp",
    source_uri=f"file://{pdf_path.resolve()}",
    pdf_bytes=pdf_bytes,
    allowed_roles=["engineer", "admin"],
    title="SOC2 Access & KMS Runbook",
)

with psycopg.connect(DB_URL) as conn:
    summary = ingest_document(
        conn,
        parsed_doc,
        chunker_config=ChunkerConfig(max_tokens=300, overlap_tokens=40),
    )

print("Ingestion summary:", summary)