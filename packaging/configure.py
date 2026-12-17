"""Add public, host-scoped Gitea client IDs to a private copy of the app."""
import hashlib
import json
import pathlib
import plistlib
import re
import sys
import uuid


def client_map(mapping):
    if not isinstance(mapping, dict) or not mapping:
        raise ValueError("Expected a non-empty server to client ID mapping")
    result = {}
    for host, client in mapping.items():
        domain, sep, port = host.lower().partition(":")
        if (domain in ("github.com", "api.github.com") or len(domain) > 253 or
                not all(re.fullmatch(r"[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?", label)
                        for label in domain.split(".")) or
                (sep and not (re.fullmatch(r"[1-9][0-9]{0,4}", port) and int(port) <= 65535))):
            raise ValueError("Expected a hostname with an optional HTTPS port")
        if not isinstance(client, str) or str(uuid.UUID(client)) != client.lower():
            raise ValueError("Expected a public Gitea client ID in UUID format")
        server = domain if port in ("", "443") else domain + ":" + port
        digest = hashlib.sha256(server.encode()).hexdigest()
        if digest in result:
            raise ValueError("Duplicate server")
        result[digest] = client
    return result


if __name__ == "__main__":
    source, target = map(pathlib.Path, sys.argv[1:])
    info = plistlib.loads(target.read_bytes())
    info["GiteaPublicClients"] = client_map(json.loads(source.read_text()))
    target.write_bytes(plistlib.dumps(info))
