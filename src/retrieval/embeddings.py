from __future__ import annotations

import hashlib
import json
import math
import os
from dataclasses import dataclass
from typing import Protocol, Sequence

from src.ingestion.pipeline import DBConnection


class EmbeddingProvider(Protocol):
    """Vendor-agnostic embedding interface."""

    @property
    def dimensions(self) -> int: ...

    def embed_texts(self, texts: Sequence[str]) -> list[list[float]]: ...

    def embed_query(self, text: str) -> list[float]: ...


def format_pgvector(embedding: Sequence[float]) -> str:
    """Serialize a float vector into pgvector literal syntax '[0.1,0.2,...]'."""
    return "[" + ",".join(f"{val:.8f}" for val in embedding) + "]"


@dataclass(frozen=True)
class DeterministicLocalEmbedder:
    """Zero-cost, offline 1024-d embedder for local testing without AWS calls.

    Uses token n-gram hashing + L2 normalization so lexically overlapping texts
    yield higher cosine similarity than unrelated texts.
    """

    dimensions: int = 1024

    def _embed_one(self, text: str) -> list[float]:
        vec = [0.0] * self.dimensions
        tokens = [tok.strip(".,:;!?()[]{}\"'").lower() for tok in text.split()]
        tokens = [t for t in tokens if t]
        if not tokens:
            vec[0] = 1.0
            return vec

        features = list(tokens) + [
            f"{tokens[i]}_{tokens[i + 1]}" for i in range(len(tokens) - 1)
        ]
        for feat in features:
            digest = hashlib.blake2b(feat.encode("utf-8"), digest_size=8).digest()
            raw_int = int.from_bytes(digest, "big")
            idx = raw_int % self.dimensions
            sign = 1.0 if ((raw_int >> 63) & 1) == 0 else -1.0
            vec[idx] += sign

        norm = math.sqrt(sum(v * v for v in vec))
        if norm == 0.0:
            vec[0] = 1.0
            return vec
        return [v / norm for v in vec]

    def embed_texts(self, texts: Sequence[str]) -> list[list[float]]:
        return [self._embed_one(t) for t in texts]

    def embed_query(self, text: str) -> list[float]:
        return self._embed_one(text)


class BedrockTitanEmbedder:
    """Amazon Bedrock Titan Text Embeddings v2 provider (1024-d by default)."""

    def __init__(
        self,
        model_id: str = "amazon.titan-embed-text-v2:0",
        region_name: str | None = None,
        dimensions: int = 1024,
        normalize: bool = True,
        client: object | None = None,
    ) -> None:
        self.model_id = model_id
        self._dimensions = dimensions
        self.normalize = normalize
        if client is not None:
            self._client = client
        else:
            import boto3

            self._client = boto3.client(
                "bedrock-runtime",
                region_name=region_name or os.getenv("AWS_REGION", "us-east-1"),
            )

    @property
    def dimensions(self) -> int:
        return self._dimensions

    def _invoke(self, text: str) -> list[float]:
        payload = json.dumps(
            {
                "inputText": text,
                "dimensions": self._dimensions,
                "normalize": self.normalize,
            }
        )
        response = self._client.invoke_model(  # type: ignore[attr-defined]
            modelId=self.model_id,
            contentType="application/json",
            accept="application/json",
            body=payload,
        )
        body = json.loads(response["body"].read())
        return [float(x) for x in body["embedding"]]

    def embed_texts(self, texts: Sequence[str]) -> list[list[float]]:
        return [self._invoke(t) for t in texts]

    def embed_query(self, text: str) -> list[float]:
        return self._invoke(text)


def build_embedder_from_env() -> EmbeddingProvider:
    """Select embedding backend via EMBEDDING_PROVIDER ('local' default, or 'bedrock')."""
    provider = os.getenv("EMBEDDING_PROVIDER", "local").strip().lower()
    if provider == "bedrock":
        return BedrockTitanEmbedder(
            model_id=os.getenv("BEDROCK_EMBED_MODEL_ID", "amazon.titan-embed-text-v2:0"),
            dimensions=int(os.getenv("EMBEDDING_DIMENSIONS", "1024")),
        )
    return DeterministicLocalEmbedder(
        dimensions=int(os.getenv("EMBEDDING_DIMENSIONS", "1024"))
    )


def backfill_missing_embeddings(
    conn: DBConnection,
    embedder: EmbeddingProvider,
    *,
    tenant_id: str | None = None,
    batch_size: int = 32,
) -> int:
    """Populate `chunks.embedding` only for rows where `embedding IS NULL`."""
    updated_total = 0
    try:
        while True:
            if tenant_id is not None:
                rows = conn.execute(
                    """
                    SELECT chunk_id, content
                    FROM chunks
                    WHERE tenant_id = %s AND embedding IS NULL
                    ORDER BY created_at ASC
                    LIMIT %s
                    """,
                    (tenant_id, batch_size),
                ).fetchall()
            else:
                rows = conn.execute(
                    """
                    SELECT chunk_id, content
                    FROM chunks
                    WHERE embedding IS NULL
                    ORDER BY created_at ASC
                    LIMIT %s
                    """,
                    (batch_size,),
                ).fetchall()

            if not rows:
                break

            chunk_ids = [str(r[0]) for r in rows]
            texts = [str(r[1]) for r in rows]
            vectors = embedder.embed_texts(texts)

            for cid, vec in zip(chunk_ids, vectors, strict=True):
                if len(vec) != embedder.dimensions:
                    raise ValueError(
                        f"Expected {embedder.dimensions}-d vector, got {len(vec)}"
                    )
                conn.execute(
                    """
                    UPDATE chunks
                    SET embedding = %s::vector, updated_at = NOW()
                    WHERE chunk_id = %s
                    """,
                    (format_pgvector(vec), cid),
                )
                updated_total += 1

        conn.commit()
        return updated_total
    except Exception:
        conn.rollback()
        raise