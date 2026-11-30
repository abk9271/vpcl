#!/usr/bin/env bash
set -euo pipefail

if ! command -v forge >/dev/null 2>&1; then
  echo "ERROR: Foundry (forge) is not installed. Install Foundry before verification." >&2
  exit 127
fi

if [[ ! -d lib/v4-core/src ]] || [[ ! -d lib/v4-periphery/src ]]; then
  cat >&2 <<'MSG'
ERROR: Required pinned Uniswap dependencies are missing.
From the repository root, run:
  forge install Uniswap/v4-core@59d3ecf53afa9264a16bba0e38f4c5d2231f80bc --no-commit
  forge install Uniswap/v4-periphery@3779387e5d296f39df543d23524b050f89a62917 --no-commit
Then rerun: ./scripts/verify.sh
MSG
  exit 2
fi

forge clean
forge build
forge test -vvv
forge fmt --check
