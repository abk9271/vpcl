# Contract-by-contract teaching guide

This guide describes the current source implementation. New manager and hook execution code remains UNVERIFIED until compiled and integration-tested against the pinned dependencies.

## 1. PolicyRegistry.sol

### Problem

Stores the provider's management mandate as a shared onchain source of truth.

### Why it exists

The manager checks policy before routing a request, and the hook independently rechecks policy during the actual PoolManager callback. This avoids making the manager the only enforcement layer.

### Who calls it

- Provider through VPCLManager: create and revoke policy.
- VPCLManager: consume operation quota and nonce after a successful PositionManager call.
- VPCLHook: read policy, active state and tick envelope.
- Deployer: one-time `setManager` wiring.

### Important functions

- `setManager`: one-time authorization of the manager contract. A wrong address breaks the protocol's trust boundary.
- `createPolicyFor`: stores provider, curator, pool, tick envelope, liquidity cap, operation limit and expiry.
- `revokePolicyFor`: manager wrapper that verifies the supplied provider against the policy.
- `consumeOperation`: manager-only operation quota and nonce update. It must execute in the same transaction as the PositionManager action.
- `isPolicyActive`: false for unknown, revoked, expired or quota-exhausted policies.
- `isTickRangeAllowed`: ensures lower < upper and both ticks remain inside the mandate envelope.

### What can go wrong

If manager wiring is wrong, the manager-only methods become unusable or controlled by the wrong address. If operation accounting is not atomic with PositionManager execution, quotas can desynchronize.

### How to test

The existing registry test checks provider identity, revocation, expiry, tick bounds and quota. These tests have NOT been run in this environment. Add unauthorized caller, zero bounds, expiry edge and fuzz tests.

## 2. VPCLManager.sol

### Problem

Provides the only supported route for curator liquidity operations. It authenticates the curator and translates a typed request into a fixed PositionManager action sequence.

### Why it exists

The curator should not receive NFT approval. The provider gives token-specific approval to the immutable manager, which exposes no arbitrary calls, delegatecall, NFT transfer, mint or burn methods.

### Who calls it

- Provider: `createPolicy`, `revokePolicy`, `registerPosition`, `fundPosition`, `refundUnusedFunds`, `ownerExit`.
- Curator: `executeLiquidityChange`.
- Deployer: one-time `setHook`.

### Important functions

- `registerPosition`: checks provider identity, one-position global MVP limit, policy active state, `ownerOf(tokenId)`, exact token approval, pool ID, tick envelope, nonzero live liquidity and initial liquidity cap.
- `fundPosition`: pulls exact ERC20 amounts from provider into manager, rejects native currency and fee-on-transfer receipt, then approves Permit2 for the manager's own balance with PositionManager as spender. Why? When manager calls PositionManager, manager is the unlock locker and settlement payer.
- `executeLiquidityChange`: authenticates curator, checks active policy, verifies NFT ownership/approval/pool/ticks/current liquidity, checks max liquidity or over-removal, opens hook context, executes either `INCREASE_LIQUIDITY + SETTLE_PAIR` or `DECREASE_LIQUIDITY + TAKE_PAIR`, consumes quota/nonce, closes consumed context and refunds unused token balances after an increase.
- `ownerExit`: callable by current NFT owner after expiry/revocation. It opens a separate exit context, removes all remaining liquidity, routes proceeds to the current owner, closes context and revokes the policy. It is independent of curator cooperation, but still depends on manager code and token-specific manager approval.
- `refundUnusedFunds`: returns unused manager-held pool tokens to the registered provider and resets ERC20/Permit2 allowances.
- `_executePositionAction`: constructs only the two supported action sequences. It does not accept arbitrary calldata.
- `_pullExact`, `_safeApprove`, `_safeTransfer`: low-level ERC20 calls support tokens returning bool or no data; exact balance increase rejects fee-on-transfer tokens.

### What can go wrong

- A wrong PositionManager or Permit2 deployment address breaks execution.
- Provider must approve the manager for the exact token ID. If approval is revoked, the owner must reapprove before manager execution or exit.
- The manager is privileged and therefore must remain immutable and must never gain arbitrary-call functionality.
- Only one registered NFT is supported. No policy migration, NFT replacement or cross-range rebalance exists.
- Native currency and unusual ERC20 behaviors are unsupported.
- The current source has not been compiled or integration-tested.

### How to test

Use a real pinned PositionManager and PoolManager. Verify callback sender, locker identity, tokenId salt, action decoding, Permit2 payer, amount limits, refunds, exact approval, reentrancy and owner exit recipient.

## 3. VPCLHook.sol

### Problem

Independently enforces the exact liquidity modification the manager authorized.

### Why it exists

A manager check alone can be bypassed by a manager bug. The hook sees the actual operation at PoolManager's liquidity modification boundary.

### Who calls it

- VPCLManager: `beginExecution`, `beginExitExecution`, `endExecution`.
- PoolManager: `beforeAddLiquidity`, `beforeRemoveLiquidity`.
- Anyone: read-only `activeContext`.

### Important functions

- `getHookPermissions`: enables only before-add and before-remove.
- Constructor: calls `Hooks.validateHookPermissions`. Deployment reverts unless the address low bits match the required `0x0A00` mask.
- `beginExecution`: manager-only curator context. Requires active policy, allowed ticks, correct pool, expected next nonce, nonzero salt and nonzero delta.
- `beginExitExecution`: manager-only exit context. It intentionally does not require an active policy, so the current NFT owner can exit after expiry or revocation. Only negative liquidity delta is accepted.
- `_validate`: checks callback sender is PositionManager; compares actual pool, ticks, salt and exact signed delta; verifies current NFT owner; reads live position liquidity; checks addition cap or removal bound; rechecks policy for curator operations; marks the context consumed without deleting it.
- `endExecution`: manager-only. Reverts unless the callback consumed the context, then deletes it. This prevents the earlier lifecycle bug where the callback deleted context before manager cleanup.
- Other IHooks callbacks: revert and must remain disabled in address permission bits.

### What can go wrong

If PositionManager address is misconfigured, the callback sender check rejects legitimate operations or trusts the wrong contract. If the hook address flags are wrong, deployment reverts. If the manager opens a context but PositionManager does not make the exact expected callback, `endExecution` reverts the whole transaction.

### How to test

Deploy at a mined address and use real PoolManager/PositionManager. Assert actual callback sender, current NFT owner, tokenId salt, ticks, delta, current liquidity, cap, context consumption and rollback.

## 4. Interfaces and libraries

- `IVPCLPolicyRegistry`: read-only policy ABI used by the hook. Its tuple must remain ABI-compatible with `PolicyRegistry.Policy`.
- `IVPCLExecutionGate`: exact manager-to-hook handshake, including a separate owner-exit context.
- `Actions`, `IPositionManager`, `PositionInfoLibrary`: imported from the pinned v4-periphery revision, not locally re-invented.

## 5. Glossary

- **Unlock locker:** the caller that opened PoolManager's unlock through PositionManager. In VPCL's route, it is VPCLManager.
- **Position salt:** bytes32 identifier used in PoolManager position accounting. PositionManager uses bytes32(tokenId) for its NFT positions.
- **Permit2 payer:** the account whose tokens Permit2 transfers to PoolManager during settlement. Here it is VPCLManager, not the curator or provider.
- **Execution context:** temporary manager-authorized expectation stored in the hook and consumed by one matching callback.
- **Atomicity:** all state changes in a transaction succeed together or revert together.
- **Tick range:** the lower and upper price boundaries of a concentrated-liquidity position. A PositionManager NFT's tick range is fixed after minting.
