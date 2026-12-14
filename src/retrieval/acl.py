from __future__ import annotations

from pydantic import BaseModel, Field, field_validator


class AccessContext(BaseModel):
    """Authenticated caller security context injected into all retrieval queries."""

    tenant_id: str = Field(min_length=1)
    roles: list[str] = Field(min_length=1)

    @field_validator("tenant_id")
    @classmethod
    def clean_tenant(cls, value: str) -> str:
        cleaned = value.strip()
        if not cleaned:
            raise ValueError("tenant_id cannot be blank")
        return cleaned

    @field_validator("roles")
    @classmethod
    def normalize_roles(cls, values: list[str]) -> list[str]:
        cleaned = sorted({r.strip().lower() for r in values if r.strip()})
        if not cleaned:
            raise ValueError("At least one non-empty role is required")
        return cleaned


def build_acl_filter_sql(
    ctx: AccessContext,
    *,
    chunk_alias: str = "c",
    acl_alias: str = "a",
) -> tuple[str, tuple[str, list[str]]]:
    """Return parameterized SQL join + WHERE predicates enforcing tenant & role isolation.

    Always filters rows *before* top-k vector or full-text ranking.
    """
    join_and_where = f"""
        JOIN tenant_acls {acl_alias}
          ON {acl_alias}.document_id = {chunk_alias}.document_id
         AND {acl_alias}.tenant_id = {chunk_alias}.tenant_id
        WHERE {chunk_alias}.tenant_id = %s
          AND {acl_alias}.allowed_roles && %s::text[]
    """
    params: tuple[str, list[str]] = (ctx.tenant_id, ctx.roles)
    return join_and_where, params