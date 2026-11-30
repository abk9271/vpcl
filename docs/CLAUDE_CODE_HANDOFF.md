# AI coding assistant handoff

Use this prompt with Claude Code or Codex from the repository root. The assistant must work on this repository, not generate a replacement project.

```text
You are continuing an existing Uniswap v4 Solidity hackathon project named VPCL.
Read README.md, docs/ARCHITECTURE.md, docs/THREAT_MODEL.md, docs/AUDIT_REMEDIATION.md,
test/README.md and every Solidity file before editing.

Do not redesign the protocol. Preserve the single-position MVP and token-specific
PositionManager NFT approval model. Do not add setApprovalForAll support. The manager
must remain restricted to the configured VPCLHook and the hook must validate its own
PoolKey.hooks address.

First install/use the exact dependency revisions stated in README.md. Run
./scripts/verify.sh and report the baseline. Then add Foundry tests for VPCLManager
and VPCLHook using the real pinned Uniswap v4 dependencies wherever possible.
Prioritise tests for PositionManager sender and salt semantics, PoolKey hook identity,
NFT ownership and approval, exact liquidity delta, operation quota/nonce, rollback,
settlement, refunds, expiry/revocation, and owner exit.

Fix only confirmed defects. After every change run relevant tests. Finish with
forge clean, forge build, forge test -vvv, forge fmt --check. Do not invent test
results, deployment addresses, or security claims. Update documentation and provide
a precise list of remaining unverified risks. Do not claim production readiness.
```

## Codex / Claude Code workflow

1. Open this repository folder in the coding assistant, not just an individual Solidity file.
2. Let it inspect the repository and dependencies before accepting edits.
3. Ask it to implement one finding at a time and run the verification script after each change.
4. Review the diff before accepting it. Never paste a private key into the assistant or commit `.env`.
5. Do not deploy to mainnet or use real funds. Use a test network only after local tests pass.
