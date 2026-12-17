from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess

import boto3
import psycopg

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SCHEMA_PATH = REPO_ROOT / "deployment" / "db_schema" / "schema.sql"
DEFAULT_DATABASE_DIR = REPO_ROOT / "infra" / "terraform" / "database"


def load_db_outputs(database_dir: Path) -> dict[str, object]:
    proc = subprocess.run(
        ["terraform", f"-chdir={database_dir}", "output", "-json"],
        check=True,
        capture_output=True,
        text=True,
    )
    raw_outputs = json.loads(proc.stdout)

    def get_val(key: str, required: bool = True) -> object:
        entry = raw_outputs.get(key)
        if not entry or "value" not in entry or entry["value"] in (None, ""):
            if required:
                raise RuntimeError(f"Missing required Terraform output '{key}' in {database_dir}")
            return None
        return entry["value"]

    return {
        "db_secret_arn": str(get_val("db_secret_arn", required=True)),
        "db_proxy_endpoint": get_val("db_proxy_endpoint", required=False),
        "db_cluster_endpoint": get_val("db_cluster_endpoint", required=False),
        "db_port": get_val("db_port", required=False),
        "db_name": get_val("db_name", required=False),
    }


def get_connection_params() -> dict[str, object]:
    database_url = os.getenv("DATABASE_URL")
    if database_url:
        return {"conninfo": database_url}

    database_dir = Path(os.getenv("DATABASE_DIR", str(DEFAULT_DATABASE_DIR)))
    tf_outputs = load_db_outputs(database_dir) if not os.getenv("DB_SECRET_ARN") else {}

    secret_arn = os.getenv("DB_SECRET_ARN") or str(tf_outputs["db_secret_arn"])
    region = os.getenv("AWS_REGION", "us-east-1")

    client = boto3.client("secretsmanager", region_name=region)
    secret = json.loads(client.get_secret_value(SecretId=secret_arn)["SecretString"])

    host = (
        os.getenv("DB_HOST")
        or (str(tf_outputs.get("db_proxy_endpoint")) if tf_outputs.get("db_proxy_endpoint") else None)
        or (str(tf_outputs.get("db_cluster_endpoint")) if tf_outputs.get("db_cluster_endpoint") else None)
        or secret.get("host")
    )
    if not host:
        raise RuntimeError("Could not determine database host from DB_HOST, database Terraform outputs, or secret.")

    port = int(
        os.getenv("DB_PORT")
        or (str(tf_outputs.get("db_port")) if tf_outputs.get("db_port") else None)
        or str(secret.get("port") or 5432)
    )
    dbname = (
        os.getenv("DB_NAME")
        or (str(tf_outputs.get("db_name")) if tf_outputs.get("db_name") else None)
        or str(secret.get("dbname") or "tenetrag")
    )

    return {
        "host": str(host),
        "port": port,
        "dbname": str(dbname),
        "user": str(secret["username"]),
        "password": str(secret["password"]),
    }


def apply_schema(schema_path: Path = DEFAULT_SCHEMA_PATH) -> None:
    if not schema_path.exists():
        raise FileNotFoundError(f"Schema file not found at {schema_path}")

    sql_text = schema_path.read_text(encoding="utf-8")
    conn_params = get_connection_params()
    
    print(conn_params)

    if "conninfo" in conn_params:
        conn_ctx = psycopg.connect(conn_params["conninfo"], autocommit=True)
    else:
        conn_ctx = psycopg.connect(
            host=conn_params["host"],
            port=conn_params["port"],
            dbname=conn_params["dbname"],
            user=conn_params["user"],
            password=conn_params["password"],
            autocommit=True,
        )

    with conn_ctx as conn:
        conn.execute(sql_text)

    print(f"Successfully applied schema from {schema_path}")


if __name__ == "__main__":
    custom_path = os.getenv("SCHEMA_PATH")
    apply_schema(Path(custom_path) if custom_path else DEFAULT_SCHEMA_PATH)