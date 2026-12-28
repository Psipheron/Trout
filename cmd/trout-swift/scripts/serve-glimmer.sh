#!/bin/bash
# Backwards-compatible wrapper; use scripts/inferrax.sh instead.
exec "$(dirname "$0")/inferrax.sh" "${1:-start}" glimmer
