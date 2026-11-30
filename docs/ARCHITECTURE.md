# VPCL architecture and feasibility

## Status

The repository now contains a typed PositionManager execution path for a single registered NFT. The manager and hook code has been written against the pinned Uniswap v4 interfaces and action definitions, but compilation and real integration tests have NOT been run. Treat the implementation as UNVERIFIED until it passes the WSL test plan.

## MVP boundary

One manager deployment supports one registered NFT, one provider, one curator, one pool and one fixed tick range. Curator operations can increase or decrease liquidity in that NFT. This does not move liquidity to a different range. A range migration needs a separate multi-operation context that authorizes the old NFT decrease and new NFT mint, handles intermediate PoolManager deltas, creates a new NFT owned by the provider and atomically updates registration.

## Actual v4 execution facts

1. PoolManager calls the hook. Inside the hook, `msg.sender` is PoolManager.
2. The hook callback `sender` is the contract that called PoolManager's liquidity function. Through the standard PositionManager path this is PositionManager, not the EOA curator.
3. PositionManager's action router decodes fixed actions such as `INCREASE_LIQUIDITY`, `DECREASE_LIQUIDITY`, `MINT_POSITION`, `BURN_POSITION`, `SETTLE_PAIR` and `TAKE_PAIR`.
4. For an existing PositionManager NFT, PositionManager uses `bytes32(tokenId)` as the PoolManager position salt.
5. Positive `liquidityDelta` adds liquidity; negative `liquidityDelta` removes liquidity.
6. PositionManager's NFT authorization uses its unlock locker (`msgSender()`). When VPCLManager calls `modifyLiquidities`, VPCLManager is the locker and must be approved for the token ID.
7. In that same flow, VPCLManager is also the Permit2 payer for `SETTLE_PAIR`. Provider tokens are transferred into the manager first, then the manager grants exact Permit2 allowance to PositionManager for the manager's own balance.
8. `hookData` is caller-supplied. VPCL does not treat it as identity. The hook compares actual callback values with a manager-opened storage context.

## Sequence

```mermaid
flowchart TD
    A[Curator calls typed VPCLManager function] --> B[Manager authenticates curator]
    B --> C[Manager checks policy, expiry, quota and NFT]
    C --> D[Manager checks owner, exact approval, pool, ticks and live liquidity]
    D --> E[Manager opens exact hook context]
    E --> F[Manager calls fixed PositionManager actions]
    F --> G[PositionManager calls PoolManager.modifyLiquidity]
    G --> H[Hook checks PositionManager sender]
    H --> I[Hook checks pool, ticks, salt, delta and current owner]
    I --> J[Hook checks live liquidity and policy cap]
    J --> K[Hook marks context consumed]
    K --> L[PositionManager settles tokens / routes proceeds]
    L --> M[Manager consumes policy quota and nonce]
    M --> N[Manager closes consumed context]
    N --> O[Atomic success]
```

## Contracts

### PolicyRegistry

Stores provider, curator, pool ID, tick envelope, max liquidity, maximum operations, expiry, nonce and revocation state. It is the authoritative policy source read by both manager and hook.

### VPCLManager

A non-upgradeable restricted router. It supports only fixed increase/decrease action pairs. It never accepts arbitrary targets or calldata, and it has no NFT transfer, mint or burn method. It verifies exact token-specific NFT approval. A single-position global guard prevents manager-held settlement funds from being mixed across unrelated policies.

`fundPosition` pulls exact ERC20 amounts from the provider and sets Permit2 allowance from VPCLManager (the PositionManager locker/payer) to PositionManager. Fee-on-transfer behavior is rejected by checking the actual balance increase. `executeLiquidityChange` refunds any unspent manager token balances to the provider and resets ERC20/Permit2 allowances.

`ownerExit` is callable by the current NFT owner even after expiry/revocation. It removes all remaining liquidity, routes `TAKE_PAIR` proceeds to the current owner, closes the hook context, and revokes the policy. It is curator-independent but still manager-mediated and requires the current owner to approve the manager for that token ID.

### VPCLHook

Implements the pinned IHooks interface. Only before-add and before-remove are enabled. The constructor invokes `Hooks.validateHookPermissions`, so a CREATE2 address with incorrect low bits will revert. The required low 14-bit flag mask is `0x0A00`.

The hook validates callback sender, PoolId, ticks, position salt, signed liquidity delta, current NFT owner and live liquidity. Additions must keep total position liquidity at or below `maxLiquidityPerPosition`. Removals cannot exceed current liquidity. A manager context is marked consumed by the callback and is deleted only by `endExecution`, which requires consumption.

## Trust and security assumptions

- The manager is privileged because the NFT owner approves it. The manager must remain immutable and have no arbitrary call path.
- NFT approval is token-specific. `setApprovalForAll` is not supported by the intended flow.
- Curator identity is authenticated by manager `msg.sender`; the hook cannot see the original curator through PositionManager.
- Provider exit does not depend on curator cooperation but depends on the immutable manager and token-specific approval. This is not a trustless direct-to-PositionManager exit.
- Only standard ERC20 tokens are in scope. Native currency, rebasing tokens, fee-on-transfer tokens and callback-heavy tokens are unsupported pending dedicated tests.
- A policy's tick envelope is checked against the registered NFT's fixed tick range. The curator cannot alter tick boundaries in this MVP.

## Known unresolved risks

- New manager/hook code is not compiled or integration-tested yet.
- No full Foundry deployment fixture for PoolManager + PositionManager + real hook.
- No CREATE2 HookMiner deployment script, despite constructor permission validation.
- No test of Permit2 settlement, exact allowance reset, refunds or fee-on-transfer rejection.
- No fuzz/invariant tests for callback consumption, quota, ownership, cap and exit.
- A malicious or incompatible ERC20 may still have unusual behavior beyond the explicit balance-delta check; token allowlisting is needed.
- The manager's one-position guard is permanent for this deployment. No unregister/replacement flow exists.
- Fixed-range adjustment is not cross-range active rebalancing.
