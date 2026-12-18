#!/usr/bin/env python3
"""Apply a SQL schema file located in the same directory as this script."""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path
from typing import Any

import boto3
import psycopg


def env_or_ssm(
    ssm_client: Any,
    env_name: str,
    ssm_name: str,
    default: str | None = None,
) -> str:
    val = os.getenv(env_name)
    if val:
        return val.strip()
    try:
        resp = ssm_client.get_parameter(Name=ssm_name)
        return resp["Parameter"]["Value"].strip()
    except Exception as exc:
        if default is not None:
            return default
        raise RuntimeError(f"Failed to resolve {env_name} or SSM {ssm_name}: {exc}") from exc


def load_db_credentials(
    secrets_client: Any,
    ssm_client: Any,
    ssm_prefix: str,
) -> tuple[str, str]:
    secret_id = os.getenv("DB_SECRET_ID")
    if not secret_id:
        secret_id = env_or_ssm(
            ssm_client,
            env_name="DB_SECRET_ARN",
            ssm_name=f"{ssm_prefix}/db/secret_arn",
        )

    resp = secrets_client.get_secret_value(SecretId=secret_id)
    secret_str = resp.get("SecretString")
    if not secret_str:
        raise RuntimeError(f"Secret {secret_id} has no SecretString")

    payload = json.loads(secret_str)
    username = payload.get("username") or payload.get("DB_USER")
    password = payload.get("password") or payload.get("DB_PASSWORD")
    if not username or not password:
        raise RuntimeError(f"Secret {secret_id} is missing username/password keys")
    return str(username), str(password)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Apply SQL schema from script directory.")
    parser.add_argument(
        "--file",
        default="schema.sql",
        help="SQL filename in the same directory as apply_schema.py (default: schema.sql)",
    )
    parser.add_argument(
        "--region",
        default=os.getenv("AWS_REGION") or os.getenv("AWS_DEFAULT_REGION") or "us-east-1",
        help="AWS region (default: AWS_REGION or us-east-1)",
    )
    parser.add_argument(
        "--ssm-prefix",
        default=os.getenv("SSM_PARAM_PREFIX", "/tenetrag/dev"),
        help="SSM prefix (default: /tenetrag/dev)",
    )
    parser.add_argument(
        "--sslmode",
        default=os.getenv("DB_SSLMODE", "require"),
        help="PostgreSQL sslmode (default: require)",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Validate SQL file and connection config without executing changes.",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    prefix = args.ssm_prefix.rstrip("/")
    script_dir = Path(__file__).resolve().parent
    sql_path = (script_dir / args.file).resolve()

    # Guard against path traversal outside the script directory
    if script_dir not in sql_path.parents and sql_path != script_dir:
        print(f"Refusing path outside script directory: {sql_path}", file=sys.stderr)
        return 2

    if not sql_path.is_file():
        print(f"SQL file not found: {sql_path}", file=sys.stderr)
        return 2

    sql_text = sql_path.read_text(encoding="utf-8")
    if not sql_text.strip():
        print(f"SQL file is empty: {sql_path}", file=sys.stderr)
        return 2

    ssm = boto3.client("ssm", region_name=args.region)
    secrets = boto3.client("secretsmanager", region_name=args.region)

    host = env_or_ssm(ssm, "DB_HOST", f"{prefix}/db/host")
    port = env_or_ssm(ssm, "DB_PORT", f"{prefix}/db/port", default="5432")
    dbname = env_or_ssm(ssm, "DB_NAME", f"{prefix}/db/name")
    user, password = load_db_credentials(secrets, ssm, prefix)

    print(f"Target: {user}@{host}:{port}/{dbname} (sslmode={args.sslmode})")
    print(f"Schema: {sql_path} ({len(sql_text)} bytes)")

    if args.dry_run:
        print("Dry run complete; no SQL executed.")
        return 0

    conninfo = (
        f"host={host} port={port} dbname={dbname} "
        f"user={user} password={password} sslmode={args.sslmode}"
    )

    try:
        with psycopg.connect(conninfo, autocommit=False) as conn:
            with conn.cursor() as cur:
                cur.execute(sql_text)
            conn.commit()
    except Exception as exc:
        print(f"Schema apply failed: {exc}", file=sys.stderr)
        return 1

    print("Schema applied successfully.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())