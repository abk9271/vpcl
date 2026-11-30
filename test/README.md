# Test status and required integration matrix

`PolicyRegistry.t.sol` now contains focused tests for policy creation, invalid inputs, provider-only revocation, manager-only wrappers, expiry, tick bounds, operation quota, and nonce accounting. These tests have not been run in this preparation environment.

The following tests are required before the MVP can be called functional:

## Hook and manager execution

- A real PositionManager call reaches the hook with `msg.sender == PoolManager` and callback `sender == PositionManager`.
- `params.salt == bytes32(tokenId)` for the registered PositionManager NFT.
- Correct increase and decrease operations consume exactly one execution context.
- `endExecution` reverts if the expected callback did not occur.
- Wrong sender, pool ID, tick lower, tick upper, salt, delta or callback direction reverts.
- A second callback cannot consume the same context.
- All state changes roll back if any later action, quota update or context close fails.

## Policy and liquidity

- Wrong curator, revoked policy, expired policy and exhausted quota cannot execute.
- Addition resulting liquidity cannot exceed `maxLiquidityPerPosition`.
- Removal cannot exceed current liquidity.
- Registration rejects wrong owner, wrong pool, disallowed ticks, zero liquidity, liquidity already above cap, missing token-specific approval and a second registered position.
- `setHook` rejects a hook wired to a different manager, registry or PositionManager.
- Registration, funding, curator execution verification and exit reject a PositionManager NFT whose PoolKey.hooks does not match the configured VPCLHook.

## Settlement

- Manager is the Permit2 payer/owner for `SETTLE_PAIR` in the actual PositionManager locker flow.
- ERC20 funding exact-balance checks reject fee-on-transfer tokens.
- Permit2 allowance is limited to manager-held balance and reset after refund.
- Unspent funds are returned to the provider.
- Failed PositionManager execution does not lose provider funds.

## Exit

- Current owner can fully exit after expiry and revocation.
- Exit proceeds are sent to the current NFT owner, including after NFT transfer and fresh token approval.
- Owner exit revokes the curator policy.
- Curator cannot execute after owner exit.

## Adversarial testing

- Fuzz tick bounds, liquidity deltas, operation counts, nonce and expiry boundaries.
- Test malicious ERC20 return values and reentrancy attempts.
- Invariant: successful curator operations never exceed policy limits.
- Invariant: a context is consumed at most once.
- Invariant: provider/owner exit cannot be blocked by curator state.

No test result should be reported until `forge test -vvv` is run against the pinned dependencies.
