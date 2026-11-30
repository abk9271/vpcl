# Audit remediation log

This log tracks the findings raised during the initial source review and the changes made in this sprint. It is not a formal audit attestation.

| Finding | Remediation in source | Remaining verification |
|---|---|---|
| Hook deleted execution context inside callback, then manager attempted to close it | Callback now sets `consumed = true`; `endExecution` requires consumed state and then deletes context | Add integration test for successful and missing callback paths |
| Position registration trusted provider assertion | Registration now checks `ownerOf(tokenId) == provider` | Test wrong owner and nonexistent token |
| NFT approval risk was not scoped | Registration and execution require token-specific `getApproved(tokenId) == VPCLManager`; no `setApprovalForAll` fallback | Test approval revocation and reapproval |
| Position pool/ticks were not checked | Registration and each curator execution read actual PositionManager pool key and packed PositionInfo | Test wrong pool/ticks |
| Max liquidity was stored but not enforced | Manager and hook read live position liquidity; additions must stay under cap | Test cap edge and fuzz deltas |
| Curator execution absent | Added `executeLiquidityChange` with curator authentication and fixed PositionManager action sequences | Compile and real PM/PoolManager integration required |
| Permit2 payer not designed | Provider funds manager; manager approves Permit2 for manager balance; PM is spender; unused balances are refunded | Prove actual Permit2 payer and allowance behavior in integration tests |
| Provider exit absent | Added `ownerExit`, a current-owner-only manager route that removes all liquidity and routes proceeds to that owner after expiry/revocation | Test actual settlement recipient and approval lifecycle |
| Hook permission bits not checked | Hook constructor calls `Hooks.validateHookPermissions` | CREATE2 miner and deployment test required |
| Reentrancy not guarded in token paths | Added non-reentrant guard to registration, funding, execution, exit and refund | Malicious token callback tests required |
| Multiple positions could mix manager token balances | Added one-position global MVP guard | Verify intended deployment constraint in tests/docs |
| Position could be registered from a pool with a different hook | Manager now checks `PoolKey.hooks` against the configured VPCLHook during registration, funding, execution verification and exit; hook callback also checks its own address in the PoolKey | Compile and test against pinned v4 structs; add real PositionManager integration test |

## Explicitly not solved

- Full cross-range migration to a newly minted NFT.
- Direct owner-to-PositionManager withdrawal without manager approval. Current exit is curator-independent but manager-mediated.
- Native currency, rebasing, fee-on-transfer or callback-heavy token support.
- Real local integration tests, fuzz/invariant tests, deployment scripts and independent security review.
- `setApprovalForAll` support is intentionally excluded. Token-specific NFT approval is a deliberate least-privilege control, not a missing feature.

## Verification status

The source changes have not been compiled or executed with Foundry in the preparation environment. All implementation claims above describe code paths present in source, not tested behavior.
