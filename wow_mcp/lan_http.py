"""Serve the existing WoW tools over authenticated Streamable HTTP on the game PC."""
import argparse
from ipaddress import IPv4Address
from pathlib import Path
import secrets
from tempfile import NamedTemporaryFile

from mcp.server.transport_security import TransportSecuritySettings
from starlette.datastructures import Headers
from starlette.responses import PlainTextResponse
import uvicorn

from server import sampling_runtime, server


def load_token(path):
    if not path.exists():
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        # Publish a complete 0600 file even if two listeners start together.
        with NamedTemporaryFile(dir=path.parent) as temp:
            temp.write(secrets.token_urlsafe(32).encode("ascii") + b"\n")
            temp.flush()
            try:
                path.hardlink_to(temp.name)
            except FileExistsError:
                pass
    token = path.read_bytes().strip()
    if len(token) < 32 or not token.isascii() or any(not 33 <= c <= 126 for c in token):
        raise ValueError(f"Invalid bearer token in {path}")
    return token


def http_app(host, port, token):
    authority = f"{host}:{port}"
    security = TransportSecuritySettings(
        allowed_hosts=[authority], allowed_origins=[f"http://{authority}"]
    )
    app = server.streamable_http_app(host=host, transport_security=security,
                                     stateless_http=True, json_response=True)

    async def authenticated(scope, receive, send):
        if scope["type"] == "http":
            header = Headers(scope=scope).get("authorization", "").encode("latin-1")
            scheme, _, supplied = header.partition(b" ")
            if scheme.lower() != b"bearer" or not secrets.compare_digest(supplied, token):
                response = PlainTextResponse("Bearer token required", status_code=401,
                                             headers={"WWW-Authenticate": "Bearer"})
                await response(scope, receive, send)
                return
        await app(scope, receive, send)

    return authenticated


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", type=IPv4Address, required=True, help="IPv4 address of the game PC")
    parser.add_argument("--port", type=int, default=8765)
    args = parser.parse_args()
    if args.host.is_unspecified or not 1 <= args.port <= 65535:
        parser.error("Specify one interface address and a port between 1 and 65535")
    token_path = Path.home() / ".config" / "wow-mcp" / "http-token"
    host = str(args.host)
    app = http_app(host, args.port, load_token(token_path))
    with sampling_runtime():
        uvicorn.run(app, host=host, port=args.port, access_log=False, proxy_headers=False)
