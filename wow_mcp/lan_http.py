"""Serve the existing WoW tools over Streamable HTTP on the game PC."""
import argparse
from ipaddress import IPv4Address
from mcp.server.transport_security import TransportSecuritySettings
import uvicorn

from server import sampling_runtime, server


def http_app(host, port):
    authority = f"{host}:{port}"
    security = TransportSecuritySettings(
        allowed_hosts=[authority], allowed_origins=[f"http://{authority}"]
    )
    return server.streamable_http_app(
        host=host, transport_security=security, stateless_http=True, json_response=True
    )


def build_parser():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", type=IPv4Address, required=True, help="IPv4 address of the game PC")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument(
        "--allow-public",
        action="store_true",
        help="Explicitly allow binding to a non-private, non-loopback IPv4 address",
    )
    return parser


def parse_args(argv=None):
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.host.is_unspecified or not 1 <= args.port <= 65535:
        parser.error("Specify one interface address and a port between 1 and 65535")
    if not args.allow_public and not (args.host.is_private or args.host.is_loopback):
        parser.error(
            f"Refusing to bind unauthenticated HTTP server to non-private address {args.host}. "
            "Use a private/loopback IPv4 address or pass --allow-public to override."
        )
    return args


if __name__ == "__main__":
    args = parse_args()
    host = str(args.host)
    app = http_app(host, args.port)
    with sampling_runtime():
        uvicorn.run(app, host=host, port=args.port, access_log=False, proxy_headers=False)
