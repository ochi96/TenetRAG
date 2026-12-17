from __future__ import annotations

import hashlib
import json
import math
from typing import Protocol, Sequence
from uuid import UUID

import boto3


class EmbeddingProvider(Protocol):
    """Interface for generating dense vectors from chunk text."""

    @property
    def dimensions(self) -> int: ...

    def embed_texts(self, texts: Sequence[str]) -> list[list[float]]: ...


class DeterministicLocalEmbedder:
    """Zero-cost local embedder useful for smoke tests without external API calls."""

    def __init__(self, dimensions: int = 1024) -> None:
        if dimensions < 1:
            raise ValueError("dimensions must be >= 1")
        self._dimensions = dimensions

    @property
    def dimensions(self) -> int:
        return self._dimensions

    def embed_texts(self, texts: Sequence[str]) -> list[list[float]]:
        vectors: list[list[float]] = []
        for text in texts:
            vec = [0.0] * self._dimensions
            tokens = text.lower().split() or ["empty"]
            for idx, tok in enumerate(tokens):
                digest = hashlib.blake2b(f"{idx}:{tok}".encode("utf-8"), digest_size=16).digest()
                slot = int.from_bytes(digest[:8], "big") % self._dimensions
                sign = 1.0 if (digest[8] & 1) == 0 else -1.0
                vec[slot] += sign
            norm = math.sqrt(sum(v * v for v in vec)) or 1.0
            vectors.append([v / norm for v in vec])
        return vectors


class BedrockTitanV2Embedder:
    """Amazon Bedrock Titan Text Embeddings v2 provider."""

    def __init__(
        self,
        model_id: str = "amazon.titan-embed-text-v2:0",
        region_name: str = "us-east-1",
        dimensions: int = 1024,
        normalize: bool = True,
    ) -> None:
        self.model_id = model_id
        self._dimensions = dimensions
        self.normalize = normalize
        self._client = boto3.client("bedrock-runtime", region_name=region_name)

    @property
    def dimensions(self) -> int:
        return self._dimensions

    def embed_texts(self, texts: Sequence[str]) -> list[list[float]]:
        embeddings: list[list[float]] = []
        for text in texts:
            body = json.dumps({
                "inputText": text,
                "dimensions": self._dimensions,
                "normalize": self.normalize,
            })
            resp = self._client.invoke_model(
                modelId=self.model_id,
                body=body,
                contentType="application/json",
                accept="application/json",
            )
            payload = json.loads(resp["body"].read().decode("utf-8"))
            embeddings.append([float(x) for x in payload["embedding"]])
        return embeddings


def _format_pg_vector(values: Sequence[float]) -> str:
    return "[" + ",".join(f"{v:.8f}" for v in values) + "]"


def backfill_missing_embeddings(
    conn,
    *,
    tenant_id: str,
    document_id: UUID,
    embedder: EmbeddingProvider,
    batch_size: int = 32,
) -> int:
    """Populate `embedding` for chunks of a document where `embedding IS NULL`."""
    rows = conn.execute(
        """
        SELECT chunk_id, content
        FROM chunks
        WHERE tenant_id = %s
          AND document_id = %s
          AND embedding IS NULL
        ORDER BY chunk_index ASC
        """,
        (tenant_id, str(document_id)),
    ).fetchall()

    if not rows:
        return 0

    updated_count = 0
    for start in range(0, len(rows), batch_size):
        batch = rows[start : start + batch_size]
        chunk_ids = [UUID(str(r[0])) for r in batch]
        contents = [str(r[1]) for r in batch]
        vectors = embedder.embed_texts(contents)

        if len(vectors) != len(batch):
            raise RuntimeError("Embedding count mismatch with batch size")

        for cid, vec in zip(chunk_ids, vectors):
            if len(vec) != embedder.dimensions:
                raise ValueError(
                    f"Expected {embedder.dimensions} dimensions, got {len(vec)}"
                )
            conn.execute(
                """
                UPDATE chunks
                SET embedding = %s::vector,
                    updated_at = NOW()
                WHERE tenant_id = %s
                  AND document_id = %s
                  AND chunk_id = %s
                """,
                (_format_pg_vector(vec), tenant_id, str(document_id), str(cid)),
            )
            updated_count += 1

    conn.commit()
    return updated_count