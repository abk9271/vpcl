# VPCL threat model

## Assets

- Provider's PositionManager NFT and underlying liquidity.
- ERC20 balances temporarily held by VPCLManager for Permit2 settlement.
- Policy state, operation quota and nonce.
- Hook execution context.

## Trust boundaries

- Provider: creates/revokes policy, owns NFT, funds additions and can invoke owner exit.
- Curator: untrusted; may request only bounded changes through typed manager methods.
- VPCLManager: privileged because it has token-specific NFT approval and opens hook contexts. It is immutable and has no arbitrary call/delegatecall/NFT transfer/mint/burn methods.
- PolicyRegistry: authoritative policy state.
- VPCLHook: independently checks actual PoolManager callback parameters.
- PositionManager, PoolManager, Permit2 and ERC20 tokens: external dependencies.

## Threats and controls

| Threat | Control | Current status |
|---|---|---|
| Curator forges hookData | Hook ignores hookData for identity; requires manager storage context | Implemented in source, integration unverified |
| Callback sender confusion | Require callback sender equals configured PositionManager; manager authenticates EOA curator | Implemented in source, integration unverified |
| Replay a prior operation | Policy nonce increments atomically; context is one-shot and consumed only by exact callback | Implemented in source, tests missing |
| Substitute another position | Exact `bytes32(tokenId)` salt bound in context | Implemented in source, integration unverified |
| Substitute pool/ticks/delta | Exact PoolId, tickLower, tickUpper and signed delta checks | Implemented in source, integration unverified |
| Exceed liquidity cap | Hook reads live PositionManager liquidity before callback and checks resulting amount | Implemented in source, integration unverified |
| Remove more than current liquidity | Hook compares requested removal to live position liquidity | Implemented in source, integration unverified |
| Register someone else's NFT | Verify ownerOf equals policy provider before registration | Implemented in source, tests missing |
| Curator acts after expiry/revocation | Manager and hook both recheck active policy | Implemented in source, tests missing |
| Curator steals NFT | Curator never receives NFT approval; manager exposes no NFT transfer method | Design/code restriction, integration unverified |
| Manager uses broad NFT approval | Require token-specific `getApproved(tokenId) == manager`; do not use setApprovalForAll | Implemented in source |
| Manager abused through arbitrary call | No arbitrary target/calldata or delegatecall | Implemented in source |
| Provider cannot exit after revocation | `ownerExit` is separate from curator path and ignores active status | Implemented in source, integration unverified |
| Exit proceeds redirected | `TAKE_PAIR` recipient is hardcoded to current NFT owner in ownerExit path | Implemented in source, integration unverified |
| Manager approval revoked | Owner must reapprove manager for token-specific exit; this is a documented trust dependency | Residual risk |
| Permit2 payer mismatch | Manager funds itself and approves Permit2 as locker/payer; exact allowance reset after refund | Implemented in source, integration unverified |
| Fee-on-transfer token underfunds manager | Balance-delta check rejects non-exact receipt | Implemented in source, tests missing |
| Reentrancy via token callbacks | Non-reentrant guard on funding, execution, registration, exit and refund | Implemented in source, tests missing |
| Cross-policy token balance mixing | One registered position globally per manager deployment | Implemented in source |
| Wrong hook address flags | Constructor calls `Hooks.validateHookPermissions` | Implemented in source; CREATE2 deployment script missing |
| Range substitution / new NFT lifecycle | Fixed-range only; cross-range migration excluded | Not implemented |

## Important residual risk: manager-mediated exit

The hook cannot distinguish the original EOA caller from PositionManager in its callback. A direct provider call to PositionManager does not give the hook a reliable way to authenticate the locker or force the PositionManager's TAKE recipient. Therefore this implementation does not claim a direct-to-PositionManager exit. Instead, the current NFT owner calls a typed manager exit method; the manager hardcodes the proceeds recipient and the hook accepts a dedicated negative-liquidity exit context even after policy expiry or revocation.

This path still depends on the manager remaining correct and the owner retaining or restoring token-specific NFT approval. The manager is not upgradeable and exposes no arbitrary calls, but independent external review is still required.

## Token restrictions

The MVP rejects native currency and checks exact ERC20 receipt. It does not yet implement a token allowlist. Do not use rebasing, fee-on-transfer, ERC777-like callback tokens or tokens with nonstandard approval behavior in a real deployment until specifically tested.


## Additional implementation constraints (submission patch)

- The manager is intentionally approved for one specific PositionManager token ID only. Operator-wide `setApprovalForAll` approval is not accepted. This limits the blast radius if the manager has a defect.
- The manager checks `PoolKey.hooks` against its configured VPCLHook before registration, funding, curator execution verification and owner exit. The hook independently checks that callback PoolKey references itself.
- The manager has a global one-position restriction. It does not support one NFT per policy or concurrent provider positions.
- `via_ir = true` is enabled in Foundry configuration to address the previously observed stack-too-deep compilation failure. A successful build still needs to be demonstrated against the pinned dependencies.
