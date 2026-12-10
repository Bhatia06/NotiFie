#!/usr/bin/env python3
"""Send a test alert. Set ALERT_BASE_URL and ALERT_SEND_KEY in the environment."""
import argparse
import json
import os
import urllib.error
import urllib.parse
import urllib.request
import uuid

parser = argparse.ArgumentParser()
parser.add_argument("kind", choices=("phones", "topics"))
parser.add_argument("destination")
parser.add_argument("--title", default="Test alert")
parser.add_argument("--body", default="Hello from the alert relay.")
parser.add_argument("--ttl", type=int, default=120)
args = parser.parse_args()
base = os.environ["ALERT_BASE_URL"].rstrip("/")
key = os.environ["ALERT_SEND_KEY"]
destination = urllib.parse.quote(args.destination, safe="")
payload = json.dumps({"title": args.title, "body": args.body, "ttl_seconds": args.ttl}).encode()
request = urllib.request.Request(
    f"{base}/v1/{args.kind}/{destination}/alerts",
    data=payload,
    headers={
        "Authorization": f"Bearer {key}",
        "Content-Type": "application/json",
        "Idempotency-Key": str(uuid.uuid4()),
    },
    method="POST",
)
try:
    with urllib.request.urlopen(request, timeout=10) as response:
        print(response.read().decode())
except urllib.error.HTTPError as error:
    raise SystemExit(f"Relay rejected request: HTTP {error.code}") from error
