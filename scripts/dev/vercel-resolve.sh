#!/usr/bin/env bash
# vercel-resolve (INFRA-8174) — sanctioned Vercel target resolver; see vercel-resolve.py.
exec python3 -I "$(dirname "${BASH_SOURCE[0]}")/vercel-resolve.py" "$@"
