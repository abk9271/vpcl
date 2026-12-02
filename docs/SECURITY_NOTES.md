# Security notes

Status: hackathon MVP, **not audited**. The tests below are evidence, not proof.

## Roles and trust

- **Provider / NFT owner**: creates the policy, mints the position through the manager, approves the manager on the NFT.
  Can revoke the policy and exit at any time.
- **Curator**: can only call `executeLiquidityChange` on the manager, inside the policy (tick range, max liquidity,
  max operations, expiry). Cannot transfer the NFT, burn it, change the policy, or receive funds.
- **Deployer**: wires the hook into the manager once (`setHook`, cannot be replaced). No other privileges.
- **Trusted external code**: Uniswap v4 PoolManager, PositionManager and Permit2.

## How the hook enforces the policy

The pool's hook (`beforeAddLiquidity` / `beforeRemoveLiquidity`, address bits `0x0A00`) rejects every liquidity
change unless the manager opened an execution context for exactly that operation: callback sender, pool, tick
range, salt (the NFT id) and signed liquidity delta must match. A context is consumed once, and the manager cannot
close it unless the callback happened. Because the hook rejects all other liquidity changes in that pool, the
manager is the only way to modify positions there.

## Threats considered and where they are tested

| Threat | Mitigation | Test |
|---|---|---|
| Curator exceeds policy size / quota / expiry | Checked in manager and again in hook | `test_cannotExceedLiquidityCap`, `testFuzz_operationLimit`, `testFuzz_expiryBoundary`, `test_expiredPolicyBlocksCurator` |
| Someone calls the hook or opens a context directly | Caller restrictions | `test_hookCallerRestrictions` |
| Wrong sender, salt, ticks, delta or direction in a callback | Exact-match validation | `test_hookRejectsAnyMismatch` |
| Replay of a context | Single use | `test_contextCannotBeConsumedTwice` |
| Callback never happened but manager closes anyway | `endExecution` reverts | `test_endExecutionRevertsIfCallbackDidNotHappen` |
| Provider locked out by curator or policy state | Exit depends only on current NFT ownership | `test_ownerCanExitAfterRevocation`, `test_ownerCanExitAfterExpiry`, `testFuzz_randomSequenceKeepsInvariants` |
| NFT sold or transferred | Exit rights and proceeds follow the new owner; policy ends on exit | `test_exitAfterNftTransferPaysNewOwnerAndRevokesPolicy` |
| Fee-on-transfer, false-returning or reentrant tokens | Exact-balance checks, return-value checks, reentrancy guard | `test_feeOnTransferTokenRejected`, `test_tokenReturningFalseRejected`, `test_reentrancyDuringFundingBlocked` |
| Partial failure leaves funds or state behind | Whole transaction reverts; Permit2 allowance matches manager balance and resets | `test_failedExecutionRollsBackEverything`, `test_mintAndRegisterFailureRollsBack`, `test_permit2AllowanceTracksBalanceAndResets` |
| Misconfigured wiring | `setHook` verifies manager, registry and PositionManager match | `test_setHookRejectsMismatchedWiring` |

## Known limitations

- **Execution price is not constrained.** The policy bounds size, ticks, number of operations and time, but not the
  market price at which the curator acts. A malicious curator could time operations unfavourably (for example
  around a price move or sandwich). Mitigations: small operation quota, short expiry, low cap, revoke at any time.
  Price/slippage bounds would be a natural next policy field.
- **The owner's exit goes through the manager** (the hook blocks direct liquidity changes in this pool). The owner
  must keep the manager approved on the NFT; a new owner must re-approve after a transfer.
- One registered position per manager deployment; fixed tick range; ERC20 pairs only (native ETH is rejected).
- Tests are local and fuzz tests sample inputs; no formal verification and no external audit.
- The testnet demo uses `DemoToken` (public mint). It is for demonstration only.
