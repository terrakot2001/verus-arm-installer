#!/usr/bin/env bash
set -Eeuo pipefail
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/terrakot2001/verus-arm-installer/main/install.sh -o "$tmp"
bash -n "$tmp"
bash "$tmp" RDhezf1xGKWWG8dxMKRcUhF6E5JZe2Erox
