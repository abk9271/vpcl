# VPCL: Verifiable Policy-Controlled Liquidity

**Status: implementation sprint / integration unverified / not production-ready.**

VPCL explores provider-defined, onchain mandates for a curator managing a Uniswap v4 PositionManager NFT. The provider retains NFT ownership. The curator receives no NFT approval; a restricted VPCLManager receives token-specific approval and exposes only typed liquidity operations.

## Current MVP boundary

- One registered position NFT for the entire manager deployment. This is a global singleton restriction, not one position per policy.
- One provider and one curator per policy.
- One approved Uniswap v4 pool.
- One fixed tick range represented by the registered NFT.
- Curator can increase/decrease liquidity within that fixed range.
- Provider first approves the manager to pull ERC20s, then funds increases through ERC20 transferFrom; manager settles through its own Permit2 allowance.
- Current NFT owner can fully exit through a manager-only route, including after policy expiry/revocation. Exit proceeds are sent to the current NFT owner and the policy is revoked.
- Native currency, fee-on-transfer tokens, rebasing tokens, multi-position/range migration, mint/burn and arbitrary calls are excluded.

**Important scope correction:** this sprint implements liquidity adjustment for one existing NFT. It does not yet migrate liquidity to a different tick range. A true range rebalance requires a multi-callback old-position decrease/new-position mint flow and new NFT tracking. Do not describe fixed-range adjustment as full active range rebalancing.

## Contracts

- `PolicyRegistry.sol`: provider-created policy, expiry, revocation, tick envelope, liquidity cap and operation quota/nonce.
- `VPCLManager.sol`: verifies the registered NFT, authenticates curator/provider, performs fixed PositionManager actions, funds ERC20 settlement, enforces a one-position MVP and provides owner exit.
- `VPCLHook.sol`: implements the pinned real `IHooks` interface. It validates the actual callback sender, pool ID, ticks, NFT salt, owner and exact signed liquidity delta. It checks live liquidity against the policy cap and requires the context to be consumed before manager cleanup.
- `src/interfaces/`: manager-hook and registry ABI boundaries.
- `test/`: registry unit tests. Manager/hook/PositionManager integration tests remain to be added.
- `docs/`: architecture, contract teaching guide, threat model, roadmap, glossary and references.

## Execution flow

```mermaid
sequenceDiagram
    participant C as Curator
    participant M as VPCLManager
    participant R as PolicyRegistry
    participant H as VPCLHook
    participant PM as PositionManager
    participant P as PoolManager
    C->>M: executeLiquidityChange(policyId, delta, limits, deadline)
    M->>R: read policy and active status
    M->>PM: verify owner, NFT approval, pool, ticks, liquidity
    M->>H: beginExecution(exact expected operation)
    M->>PM: modifyLiquidities(fixed actions)
    PM->>P: modifyLiquidity
    P->>H: beforeAddLiquidity / beforeRemoveLiquidity
    H->>PM: verify ownerOf and live position liquidity
    H->>R: recheck policy and tick envelope
    H-->>P: accept exact operation and mark context consumed
    PM-->>M: return after settlement
    M->>R: consume operation and increment nonce
    M->>H: endExecution()
    M-->>C: success
```

## Security assumptions and limitations

1. The manager is a privileged contract because it is approved for the provider's NFT. It is deliberately non-upgradeable and has no arbitrary call, delegatecall, NFT transfer, mint or burn method.
2. The provider must approve the manager for the specific token ID before registration. Do not use `setApprovalForAll`.
3. Owner exit is independent of curator cooperation, but it is still manager-mediated and requires the current NFT owner to approve the manager for that token ID. If approval was revoked, the owner must reapprove before using `ownerExit`.
4. The hook can identify the PositionManager callback sender, not the original EOA curator. The manager authenticates the curator before opening the context.
5. The hook uses the manager's storage context, not hookData, as the operation authorization source.
6. Token settlement is ERC20-only. Only standard, non-rebasing, non-fee-on-transfer tokens should be used until token compatibility is explicitly tested.
7. The hook must be deployed at an address with exactly the `beforeAddLiquidity` and `beforeRemoveLiquidity` permission bits. Constructor validation now reverts if the address bits do not match. A CREATE2 miner/deployment script is still required.
8. The implementation has not been compiled or integration-tested in this environment. Treat all new manager execution code as **UNVERIFIED** until WSL Foundry tests pass.

## Dependency pins

- `Uniswap/v4-core`: `59d3ecf53afa9264a16bba0e38f4c5d2231f80bc`
- `Uniswap/v4-periphery`: `3779387e5d296f39df543d23524b050f89a62917`

Do not update these revisions during the implementation sprint without rechecking every interface and action decoder.

## Deployment wiring order

1. Deploy `PolicyRegistry()`.
2. Deploy `VPCLManager(registry, positionManagerAddress)`.
3. Call `PolicyRegistry.setManager(managerAddress)` once.
4. Mine a CREATE2 salt for hook flags `0x0A00` (before-add `0x0800` plus before-remove `0x0200`), then deploy `VPCLHook(poolManager, registry, manager, positionManager)`.
5. Call `VPCLManager.setHook(hookAddress)` once.
6. Create the pool using the mined hook address in its `PoolKey`.
7. Provider approves only the selected token ID to VPCLManager, then calls `registerPosition`. For increases, provider separately approves the pool ERC20 tokens to VPCLManager before calling `fundPosition`.

This is the wiring sequence, not a tested deployment script. Do not deploy to mainnet or use real funds.

## WSL installation and test commands

```bash
sudo apt update
sudo apt install -y build-essential curl git unzip

# Install Foundry if needed
curl -L https://foundry.paradigm.xyz | bash
source ~/.bashrc
foundryup

cd ~/vpcl
git init
mkdir -p lib
forge install Uniswap/v4-core@59d3ecf53afa9264a16bba0e38f4c5d2231f80bc --no-commit
forge install Uniswap/v4-periphery@3779387e5d296f39df543d23524b050f89a62917 --no-commit

forge build
forge test -vvv
```

If `forge build` fails, stop and capture the complete compiler output. Do not change Solidity versions, imports or dependency revisions randomly.

## Current verification status

- ZIP structure/integrity: verified when packaged.
- Pinned IHooks callback signatures and PositionManager action definitions: source-inspected against the pinned revisions.
- Solidity compilation: NOT RUN in the preparation environment. `via_ir = true` is enabled to address the previously observed stack-too-deep compiler failure; it still must be verified locally.
- Foundry tests: NOT RUN.
- Real PoolManager/PositionManager integration: NOT RUN.
- Fuzz/invariant tests: NOT IMPLEMENTED.
- CREATE2 deployment script: NOT IMPLEMENTED.
- Security audit by an independent auditor: NOT PERFORMED.

No deployment, coverage, test-pass or gas claims are made.

## Verification and handoff

Run `./scripts/verify.sh` after installing the exact dependency revisions above. The current patch and remaining verification gates are documented in `docs/SUBMISSION_READINESS.md`. For Claude Code or Codex continuation, use `docs/CLAUDE_CODE_HANDOFF.md`.
