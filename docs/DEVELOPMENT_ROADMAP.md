# Development roadmap

## Sprint 1: Typed single-position execution (current)

- [x] Pin v4-core and v4-periphery source revisions.
- [x] Implement manager-only hook context with callback consumption check.
- [x] Validate hook permission bits in the constructor.
- [x] Add token-specific NFT ownership/approval checks at registration.
- [x] Add fixed PositionManager increase/decrease action encoding.
- [x] Add curator authentication and operation quota/nonce consumption.
- [x] Add live liquidity cap and over-removal checks in the hook.
- [x] Add ERC20 funding and manager-owned Permit2 settlement allowance.
- [x] Add current-owner manager-mediated full exit after policy expiry/revocation.
- [x] Compile against the pinned dependencies in WSL.
- [x] Add real PositionManager + PoolManager integration tests.

**Exit criteria:** a real local v4 test demonstrates increase, decrease, callback identity, tokenId salt, settlement, refund, cap enforcement, revocation and owner exit.

## Sprint 2: Integration hardening

- [x] Test the exact pinned `IPositionManager` ABI and `Actions` decoder.
- [x] Test manager-as-unlock-locker and manager-as-Permit2-payer semantics.
- [x] Test token-specific approval and approval revocation/reapproval.
- [x] Test exact Permit2 allowance setup/reset and refund behavior.
- [x] Test callback consumed-state, mismatch reverts and transaction atomicity.
- [x] Test owner exit after expiry and revocation, including proceeds recipient.
- [ ] Add malicious ERC20 tests for false return, no return, fee-on-transfer and reentrancy.

## Sprint 3: Adversarial tests

- [x] Fuzz liquidity deltas, tick bounds, expiry, operation count and nonce.
- [x] Invariants: curator operations require active policy; resulting liquidity never exceeds cap; no removal exceeds current liquidity; no callback can reuse a context; owner exit routes proceeds to current owner; quota changes only with successful curator execution.
- [x] Test direct PositionManager calls without manager context always fail.
- [ ] Add Slither/static analysis if available.

## Sprint 4: Actual range migration

Only after the fixed-range integration is secure:

- [x] Design a two-callback execution context for old NFT decrease and new NFT mint.
- [x] Validate the new pool/tick range against policy.
- [x] Keep both callbacks in one PositionManager unlock and one atomic transaction.
- [x] Ensure new NFT is minted to provider, update registered token ID and ensure old NFT is empty/burned only through a fixed action.
- [x] Handle intermediate PoolManager deltas and Permit2 settlement safely.

## Sprint 5: Deployment and competition demo

- [x] Add HookMiner and deterministic deployment script.
- [x] Deploy to local Anvil first, then a supported testnet.
- [x] Verify exact PoolManager/PositionManager/Permit2 addresses.
- [x] Produce reproducible logs and transaction traces.
- [ ] Frontend only after all core tests pass.

## Non-negotiable

No test-pass, coverage, deployment or security claims until the exact code and dependencies have been run and the evidence is saved.
