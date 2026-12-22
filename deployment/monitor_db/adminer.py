import json
import os
import signal
import socket
import subprocess
import sys
import time
import urllib.parse
import webbrowser
import boto3

REGION = os.getenv("AWS_REGION", "us-east-1")
SSM_PREFIX = os.getenv("SSM_PREFIX", "/tenetrag/dev").rstrip("/")
REMOTE_PORT = 8080
CONTAINER_NAME = "tenetrag-adminer"

ssm = boto3.client("ssm", region_name=REGION)
secrets = boto3.client("secretsmanager", region_name=REGION)


def get_param(suffix: str) -> str:
    name = f"{SSM_PREFIX}/{suffix.lstrip('/')}"
    return ssm.get_parameter(Name=name)["Parameter"]["Value"]


def find_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def wait_for_command(instance_id: str, command_id: str, timeout: int = 90) -> None:
    deadline = time.time() + timeout
    while time.time() < deadline:
        inv = ssm.get_command_invocation(CommandId=command_id, InstanceId=instance_id)
        status = inv["Status"]
        if status == "Success":
            return
        if status in {"Failed", "Cancelled", "TimedOut", "Cancelling"}:
            raise RuntimeError(f"SSM command {status}: {inv.get('StandardErrorContent', '')}")
        time.sleep(2)
    raise TimeoutError("Timed out waiting for Adminer container startup.")


def start_adminer_remote(instance_id: str, db_host: str, db_port: str, db_name: str, user: str, password: str) -> None:
    server = f"{db_host}:{db_port}" if db_port and db_port != "5432" else db_host
    # Write env file on host (mode 600) so credentials aren't visible in `ps aux`
    env_content = "\n".join([
        "ADMINER_DEFAULT_DRIVER=pgsql",
        f"ADMINER_DEFAULT_SERVER={server}",
        f"ADMINER_DEFAULT_USER={user}",
        f"ADMINER_DEFAULT_PASS={password}",
        f"ADMINER_DEFAULT_DB={db_name}",
    ])
    # Base64-encode to avoid shell quoting issues
    import base64
    env_b64 = base64.b64encode(env_content.encode()).decode()

    commands = [
        "set -euo pipefail",
        "sudo systemctl is-active --quiet docker || sudo systemctl start docker",
        f"echo '{env_b64}' | base64 -d > /tmp/adminer.env && chmod 600 /tmp/adminer.env",
        f"sudo docker rm -f {CONTAINER_NAME} >/dev/null 2>&1 || true",
        (
            f"sudo docker run -d --name {CONTAINER_NAME} "
            f"--env-file /tmp/adminer.env "
            f"-p 127.0.0.1:{REMOTE_PORT}:8080 "
            f"adminer:latest"
        ),
        "rm -f /tmp/adminer.env",
    ]
    resp = ssm.send_command(
        InstanceIds=[instance_id],
        DocumentName="AWS-RunShellScript",
        Parameters={"commands": commands},
    )
    wait_for_command(instance_id, resp["Command"]["CommandId"])


def stop_adminer_remote(instance_id: str) -> None:
    try:
        ssm.send_command(
            InstanceIds=[instance_id],
            DocumentName="AWS-RunShellScript",
            Parameters={"commands": [f"sudo docker rm -f {CONTAINER_NAME} >/dev/null 2>&1 || true"]},
        )
    except Exception:
        pass


def main() -> None:
    instance_id = get_param("utility/instance_id")
    db_host = get_param("db/host")
    db_port = get_param("db/port")
    db_name = get_param("db/name")
    secret_arn = get_param("db/secret_arn")

    secret_raw = secrets.get_secret_value(SecretId=secret_arn)["SecretString"]
    secret = json.loads(secret_raw)
    db_user = secret["username"]
    db_pass = secret["password"]

    print(f"Starting Adminer on {instance_id}...")
    print("Password: ", db_pass)
    start_adminer_remote(instance_id, db_host, db_port, db_name, db_user, db_pass)

    local_port = find_free_port()
    tunnel_cmd = [
        "aws", "ssm", "start-session",
        "--region", REGION,
        "--target", instance_id,
        "--document-name", "AWS-StartPortForwardingSession",
        "--parameters", json.dumps({
            "portNumber": [str(REMOTE_PORT)],
            "localPortNumber": [str(local_port)],
        }),
    ]

    tunnel = subprocess.Popen(tunnel_cmd)

    def cleanup(*_args):
        print("\nClosing tunnel and stopping Adminer...")
        if tunnel.poll() is None:
            tunnel.terminate()
            try:
                tunnel.wait(timeout=5)
            except subprocess.TimeoutExpired:
                tunnel.kill()
        if os.getenv("KEEP_ADMINER", "0") != "1":
            stop_adminer_remote(instance_id)
        sys.exit(0)

    signal.signal(signal.SIGINT, cleanup)
    signal.signal(signal.SIGTERM, cleanup)

    # Wait briefly for local port to accept connections
    deadline = time.time() + 20
    while time.time() < deadline:
        try:
            with socket.create_connection(("127.0.0.1", local_port), timeout=1):
                break
        except OSError:
            time.sleep(0.5)

    query = urllib.parse.urlencode({
        "pgsql": f"{db_host}:{db_port}" if db_port and db_port != "5432" else db_host,
        "username": db_user,
        "db": db_name,
    })
    url = f"http://127.0.0.1:{local_port}/?{query}"
    print(f"Opening {url} (Ctrl+C to stop)")
    webbrowser.open(url)

    tunnel.wait()
    cleanup()


if __name__ == "__main__":
    main()