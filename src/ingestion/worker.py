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


def _handle_signal(signum: int, _frame: Any) -> None:
    global _SHUTDOWN_REQUESTED
    logger.info("Received signal %s; finishing active work before shutdown.", signum)
    _SHUTDOWN_REQUESTED = True


@dataclass(frozen=True)
class WorkerConfig:
    aws_region: str
    ingestion_queue_url: str
    default_bucket: str | None
    db_host: str
    db_port: int
    db_name: str
    db_secret_arn: str | None
    fallback_db_url: str | None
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
    def from_env(cls) -> WorkerConfig:
        roles_raw = os.getenv("DEFAULT_ALLOWED_ROLES", "member")
        roles = [r.strip() for r in roles_raw.split(",") if r.strip()] or ["member"]
        return cls(
            aws_region=os.getenv("AWS_REGION", "us-east-1"),
            ingestion_queue_url=os.environ["INGESTION_QUEUE_URL"],
            default_bucket=os.getenv("INGESTION_BUCKET"),
            db_host=os.getenv("DB_HOST", "localhost"),
            db_port=int(os.getenv("DB_PORT", "5432")),
            db_name=os.getenv("DB_NAME", "tenetrag"),
            db_secret_arn=os.getenv("DB_SECRET_ARN"),
            fallback_db_url=os.getenv("DATABASE_URL"),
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


def resolve_db_conninfo(cfg: WorkerConfig, secrets_client: Any) -> str:
    """Resolve PostgreSQL connection string from Secrets Manager or fallback env var."""
    if cfg.db_secret_arn:
        resp = secrets_client.get_secret_value(SecretId=cfg.db_secret_arn)
        secret_data = json.loads(resp["SecretString"])
        host = secret_data.get("host") or cfg.db_host
        port = secret_data.get("port") or cfg.db_port
        dbname = secret_data.get("dbname") or cfg.db_name
        user = secret_data["username"]
        password = secret_data["password"]
        return f"postgresql://{user}:{password}@{host}:{port}/{dbname}"
    if cfg.fallback_db_url:
        return cfg.fallback_db_url
    raise RuntimeError("Neither DB_SECRET_ARN nor DATABASE_URL is configured.")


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

    if isinstance(payload, dict) and "Records" in payload:
        jobs: list[dict[str, Any]] = []
        for record in payload["Records"]:
            if record.get("eventSource") != "aws:s3" and "s3" not in record:
                continue
            bucket = record["s3"]["bucket"]["name"]
            key = urllib.parse.unquote_plus(record["s3"]["object"]["key"])
            # Optional convention: uploads/<tenant_id>/<filename>
            parts = key.split("/")
            tenant_id = (
                parts[1]
                if len(parts) >= 3 and parts[0] == "uploads" and parts[1]
                else cfg.default_tenant_id
            )
            jobs.append({
                "bucket": bucket,
                "key": key,
                "tenant_id": tenant_id,
                "allowed_roles": cfg.default_allowed_roles,
            })
        return jobs

    if isinstance(payload, dict):
        bucket = payload.get("bucket") or cfg.default_bucket
        key = payload.get("key")
        if not bucket or not key:
            raise ValueError("Custom SQS message missing 'bucket' or 'key'")
        return [{
            "bucket": bucket,
            "key": key,
            "tenant_id": payload.get("tenant_id") or cfg.default_tenant_id,
            "allowed_roles": payload.get("allowed_roles") or cfg.default_allowed_roles,
        }]

    raise ValueError("Unrecognized SQS message body format")


def process_message(
    *,
    message: dict[str, Any],
    cfg: WorkerConfig,
    s3_client: Any,
    embedder: EmbeddingProvider,
    conninfo: str,
) -> None:
    jobs = extract_jobs_from_sqs_body(message["Body"], cfg)
    chunker_cfg = ChunkerConfig(
        max_tokens=cfg.max_chunk_tokens,
        overlap_tokens=cfg.chunk_overlap_tokens,
    )

    with psycopg.connect(conninfo) as conn:
        for job in jobs:
            s3_obj = s3_client.get_object(Bucket=job["bucket"], Key=job["key"])
            raw_bytes = s3_obj["Body"].read()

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

    conninfo = resolve_db_conninfo(cfg, secrets_client)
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
                    conninfo=conninfo,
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
        run_worker(WorkerConfig.from_env())
    except Exception:
        logger.exception("Fatal worker startup/runtime error.")
        sys.exit(1)