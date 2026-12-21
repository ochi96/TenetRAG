from __future__ import annotations

import json
import logging
import os
import signal
import sys
import urllib.parse
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import boto3
import psycopg

from src.ingestion.chunker import ChunkerConfig
from src.ingestion.embeddings import (
    BedrockTitanV2Embedder,
    DeterministicLocalEmbedder,
    EmbeddingProvider,
    backfill_missing_embeddings,
)
from src.ingestion.models import ParsedDocument
from src.ingestion.parsers import parse_html, parse_markdown, parse_pdf_bytes
from src.ingestion.pipeline import ingest_document

logging.basicConfig(
    level=os.getenv("LOG_LEVEL", "INFO"),
    format="%(asctime)s %(levelname)s [%(name)s] %(message)s",
)
logger = logging.getLogger("tenetrag.worker")

_SHUTDOWN_REQUESTED = False


SUPPORTED_EXTS = {".pdf", ".html", ".htm", ".md", ".markdown", ".txt"}

def should_skip_key(key: str) -> bool:
    if not key or key.endswith("/"):
        return True
    ext = Path(key).suffix.lower()
    return ext not in SUPPORTED_EXTS


def _handle_signal(signum: int, _frame: Any) -> None:
    global _SHUTDOWN_REQUESTED
    logger.info("Received signal %s; finishing active work before shutdown.", signum)
    _SHUTDOWN_REQUESTED = True


def _get_ssm_param(ssm_client: Any, name: str, *, required: bool = True) -> str | None:
    """Fetch a single parameter from AWS SSM Parameter Store."""
    try:
        resp = ssm_client.get_parameter(Name=name, WithDecryption=True)
        return str(resp["Parameter"]["Value"]).strip()
    except ssm_client.exceptions.ParameterNotFound:
        if required:
            raise RuntimeError(f"Required SSM parameter not found: {name}")
        return None


@dataclass(frozen=True)
class WorkerConfig:
    aws_region: str
    ssm_param_prefix: str
    db_secret_id: str
    ingestion_queue_url: str
    default_bucket: str | None
    db_host: str
    db_port: int
    db_name: str
    db_sslmode: str
    default_tenant_id: str
    default_allowed_roles: list[str]
    embedding_provider_type: str
    embedding_dimensions: int
    bedrock_embedding_model_id: str
    sqs_wait_time_seconds: int
    sqs_max_messages: int
    max_chunk_tokens: int
    chunk_overlap_tokens: int

    @classmethod
    def load_from_aws(cls) -> WorkerConfig:
        region = os.getenv("AWS_REGION", "us-east-1")
        prefix = os.getenv("SSM_PARAM_PREFIX", "/tenetrag/dev").rstrip("/")
        db_secret_id = os.getenv("DB_SECRET_ID") or os.getenv("DB_SECRET_ARN")
        if not db_secret_id:
            raise RuntimeError("Set DB_SECRET_ID (or DB_SECRET_ARN) to your Secrets Manager secret name/ARN.")

        ssm_client = boto3.client("ssm", region_name=region)

        db_host = _get_ssm_param(ssm_client, f"{prefix}/db/host")
        db_port_str = _get_ssm_param(ssm_client, f"{prefix}/db/port", required=False) or "5432"
        db_name = _get_ssm_param(ssm_client, f"{prefix}/db/name", required=False) or "tenetrag"
        queue_url = _get_ssm_param(ssm_client, f"{prefix}/ingestion/queue_url")
        bucket = _get_ssm_param(ssm_client, f"{prefix}/ingestion/bucket", required=False)

        roles_raw = os.getenv("DEFAULT_ALLOWED_ROLES", "member")
        roles = [r.strip() for r in roles_raw.split(",") if r.strip()] or ["member"]

        return cls(
            aws_region=region,
            ssm_param_prefix=prefix,
            db_secret_id=db_secret_id,
            ingestion_queue_url=str(queue_url),
            default_bucket=bucket,
            db_host=str(db_host),
            db_port=int(db_port_str),
            db_name=str(db_name),
            db_sslmode=os.getenv("DB_SSLMODE", "require"),
            default_tenant_id=os.getenv("DEFAULT_TENANT_ID", "default_tenant"),
            default_allowed_roles=roles,
            embedding_provider_type=os.getenv("EMBEDDING_PROVIDER", "bedrock").lower(),
            embedding_dimensions=int(os.getenv("EMBEDDING_DIMENSIONS", "1024")),
            bedrock_embedding_model_id=os.getenv(
                "BEDROCK_EMBEDDING_MODEL_ID", "amazon.titan-embed-text-v2:0"
            ),
            sqs_wait_time_seconds=int(os.getenv("SQS_WAIT_TIME_SECONDS", "20")),
            sqs_max_messages=int(os.getenv("SQS_MAX_MESSAGES", "5")),
            max_chunk_tokens=int(os.getenv("MAX_CHUNK_TOKENS", "300")),
            chunk_overlap_tokens=int(os.getenv("CHUNK_OVERLAP_TOKENS", "40")),
        )


def resolve_db_conn_kwargs(cfg: WorkerConfig, secrets_client: Any) -> dict[str, Any]:
    """Fetch database credentials from AWS Secrets Manager and return psycopg kwargs."""
    resp = secrets_client.get_secret_value(SecretId=cfg.db_secret_id)
    secret_data = json.loads(resp["SecretString"])

    return {
        "host": cfg.db_host,
        "port": cfg.db_port,
        "dbname": cfg.db_name,
        "user": str(secret_data["username"]),
        "password": str(secret_data["password"]),
        "sslmode": cfg.db_sslmode,
        "connect_timeout": 10,
    }


def verify_db_connection(conn_kwargs: dict[str, Any]) -> None:
    """Verify DB connectivity, TLS, and log visible tables on startup."""
    with psycopg.connect(**conn_kwargs) as conn:
        conn.execute("SELECT 1;")
        rows = conn.execute(
            """
            SELECT table_name
            FROM information_schema.tables
            WHERE table_schema = 'public' AND table_type = 'BASE TABLE'
            ORDER BY table_name;
            """
        ).fetchall()
    table_names = [r[0] for r in rows]
    logger.info(
        "Database connection OK (%s:%s/%s). Public tables: %s",
        conn_kwargs["host"],
        conn_kwargs["port"],
        conn_kwargs["dbname"],
        table_names,
    )


def build_embedder(cfg: WorkerConfig) -> EmbeddingProvider:
    if cfg.embedding_provider_type == "local":
        return DeterministicLocalEmbedder(dimensions=cfg.embedding_dimensions)
    if cfg.embedding_provider_type == "bedrock":
        return BedrockTitanV2Embedder(
            model_id=cfg.bedrock_embedding_model_id,
            region_name=cfg.aws_region,
            dimensions=cfg.embedding_dimensions,
        )
    raise ValueError(f"Unsupported EMBEDDING_PROVIDER: {cfg.embedding_provider_type}")


def parse_s3_object(
    *,
    bucket: str,
    key: str,
    raw_bytes: bytes,
    tenant_id: str,
    allowed_roles: list[str],
) -> ParsedDocument:
    """Dispatch parsing based on file extension."""
    source_uri = f"s3://{bucket}/{key}"
    path_obj = Path(key)
    title = path_obj.stem.replace("_", " ").replace("-", " ").title() or path_obj.name
    suffix = path_obj.suffix.lower()

    if suffix == ".pdf":
        return parse_pdf_bytes(
            tenant_id=tenant_id,
            source_uri=source_uri,
            pdf_bytes=raw_bytes,
            allowed_roles=allowed_roles,
            title=title,
        )
    if suffix in {".html", ".htm"}:
        return parse_html(
            tenant_id=tenant_id,
            source_uri=source_uri,
            html_text=raw_bytes.decode("utf-8"),
            allowed_roles=allowed_roles,
            title=title,
        )
    if suffix in {".md", ".markdown", ".txt"}:
        return parse_markdown(
            tenant_id=tenant_id,
            source_uri=source_uri,
            markdown_text=raw_bytes.decode("utf-8"),
            allowed_roles=allowed_roles,
            title=title,
        )
    raise ValueError(f"Unsupported document extension '{suffix}' for key '{key}'")


def extract_jobs_from_sqs_body(body_str: str, cfg: WorkerConfig) -> list[dict[str, Any]]:
    """Extract normalized job dicts from an S3 event notification or direct JSON message."""
    payload = json.loads(body_str)

    if isinstance(payload, dict) and payload.get("Event") == "s3:TestEvent":
        logger.info("Ignoring S3 TestEvent notification.")
        return []

    if isinstance(payload, dict) and "Records" in payload:
        jobs: list[dict[str, Any]] = []
        for record in payload["Records"]:
            s3_info = record.get("s3") or {}
            bucket = (s3_info.get("bucket") or {}).get("name")
            raw_key = (s3_info.get("object") or {}).get("key")
            if not bucket or not raw_key:
                logger.warning("Skipping S3 event record missing bucket or key: %s", record)
                continue
            key = urllib.parse.unquote_plus(raw_key)
            parts = key.split("/")
            tenant_id = (
                parts[1]
                if len(parts) >= 3 and parts[0] == "uploads" and parts[1]
                else cfg.default_tenant_id
            )
            jobs.append(
                {
                    "bucket": bucket,
                    "key": key,
                    "tenant_id": tenant_id,
                    "allowed_roles": cfg.default_allowed_roles,
                }
            )
        return jobs

    if isinstance(payload, dict):
        bucket = payload.get("bucket") or cfg.default_bucket
        key = payload.get("key")
        if not bucket or not key:
            raise ValueError("Custom SQS message missing 'bucket' or 'key'")
        return [
            {
                "bucket": bucket,
                "key": key,
                "tenant_id": payload.get("tenant_id") or cfg.default_tenant_id,
                "allowed_roles": payload.get("allowed_roles") or cfg.default_allowed_roles,
            }
        ]

    raise ValueError("Unrecognized SQS message body format")


def process_message(
    *,
    message: dict[str, Any],
    cfg: WorkerConfig,
    s3_client: Any,
    embedder: EmbeddingProvider,
    conn_kwargs: dict[str, Any],
) -> None:
    jobs = extract_jobs_from_sqs_body(message["Body"], cfg)
    chunker_cfg = ChunkerConfig(
        max_tokens=cfg.max_chunk_tokens,
        overlap_tokens=cfg.chunk_overlap_tokens,
    )

    with psycopg.connect(**conn_kwargs) as conn:
        for job in jobs:
            s3_obj = s3_client.get_object(Bucket=job["bucket"], Key=job["key"])
            raw_bytes = s3_obj["Body"].read()
            
            if should_skip_key(job['key']):
                continue
                

            parsed_doc = parse_s3_object(
                bucket=job["bucket"],
                key=job["key"],
                raw_bytes=raw_bytes,
                tenant_id=job["tenant_id"],
                allowed_roles=job["allowed_roles"],
            )

            summary = ingest_document(conn, parsed_doc, chunker_config=chunker_cfg)
            embedded_chunks = backfill_missing_embeddings(
                conn,
                tenant_id=summary.tenant_id,
                document_id=summary.document_id,
                embedder=embedder,
            )
            logger.info(
                "Ingested doc=%s tenant=%s status=%s chunks=%s upserted=%s embedded=%s",
                summary.document_id,
                summary.tenant_id,
                summary.status,
                summary.total_chunks,
                summary.upserted_chunks,
                embedded_chunks,
            )


def run_worker(cfg: WorkerConfig) -> None:
    signal.signal(signal.SIGTERM, _handle_signal)
    signal.signal(signal.SIGINT, _handle_signal)

    session = boto3.session.Session(region_name=cfg.aws_region)
    sqs_client = session.client("sqs")
    s3_client = session.client("s3")
    secrets_client = session.client("secretsmanager")

    conn_kwargs = resolve_db_conn_kwargs(cfg, secrets_client)
    verify_db_connection(conn_kwargs)

    embedder = build_embedder(cfg)

    logger.info(
        "Starting ingestion worker on queue=%s db=%s:%s/%s embedder=%s",
        cfg.ingestion_queue_url,
        cfg.db_host,
        cfg.db_port,
        cfg.db_name,
        cfg.embedding_provider_type,
    )

    while not _SHUTDOWN_REQUESTED:
        resp = sqs_client.receive_message(
            QueueUrl=cfg.ingestion_queue_url,
            MaxNumberOfMessages=cfg.sqs_max_messages,
            WaitTimeSeconds=cfg.sqs_wait_time_seconds,
        )
        messages = resp.get("Messages", [])
        if not messages:
            continue

        for msg in messages:
            msg_id = msg.get("MessageId", "unknown")
            try:
                process_message(
                    message=msg,
                    cfg=cfg,
                    s3_client=s3_client,
                    embedder=embedder,
                    conn_kwargs=conn_kwargs,
                )
                sqs_client.delete_message(
                    QueueUrl=cfg.ingestion_queue_url,
                    ReceiptHandle=msg["ReceiptHandle"],
                )
                logger.info("Deleted SQS message %s after successful commit.", msg_id)
            except Exception:
                logger.exception(
                    "Failed processing SQS message %s; leaving for retry/DLQ.", msg_id
                )

    logger.info("Worker stopped cleanly.")


if __name__ == "__main__":
    try:
        run_worker(WorkerConfig.load_from_aws())
    except Exception:
        logger.exception("Fatal worker startup/runtime error.")
        sys.exit(1)