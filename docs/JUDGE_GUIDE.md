# Judge guide: verify VPCL in 5 minutes

VPCL (Verifiable Policy-Controlled Liquidity) lets a liquidity provider delegate management of a Uniswap v4
position to a curator without giving up custody. A hook enforces the provider's policy on-chain, and the
owner can always exit.

## 1. Run the tests (about 3 minutes, mostly the first compile)

~~~bash
git clone --recurse-submodules https://github.com/abk9271/vpcl
cd vpcl
forge test
~~~

Expected: all tests pass (`test/VPCLIntegration.t.sol`, `test/PolicyRegistry.t.sol`, `test/DeployScript.t.sol`).
Dependencies are pinned git submodules (Uniswap v4-core `59d3ecf`, v4-periphery `3779387`).

## 2. What to look at

| If you want to check... | Look at |
|---|---|
| The hook gate (what is rejected and why) | `src/VPCLHook.sol`, function `_validate` |
| What the curator can and cannot do | `src/VPCLManager.sol` (fixed functions only; no arbitrary calldata, no NFT transfer, no burn) |
| Policy rules (ticks, size, quota, expiry, revoke) | `src/PolicyRegistry.sol` |
| End-to-end flow with real Uniswap contracts | `test_fullFlowWithoutWorkaround` in `test/VPCLIntegration.t.sol` |
| Owner can always exit | `test_ownerCanExitAfterRevocation`, `test_ownerCanExitAfterExpiry`, `test_exitAfterNftTransferPaysNewOwnerAndRevokesPolicy` |
| Adversarial cases | `test_hookRejectsAnyMismatch`, `test_contextCannotBeConsumedTwice`, `test_feeOnTransferTokenRejected`, `test_reentrancyDuringFundingBlocked`, `testFuzz_randomSequenceKeepsInvariants` |
| Deployment logic | `script/Deploy.s.sol` (mines the hook address with `0x0A00` flag bits), tested by `test/DeployScript.t.sol` |

## 3. Run one test with a call trace

~~~bash
forge test --match-test test_fullFlowWithoutWorkaround -vvvv
~~~

You will see: provider mints through the manager, the hook is called by the PoolManager with the PositionManager as
sender and the NFT id as salt, the curator increases liquidity, and the owner exits.

## 4. Live testnet deployment

See `docs/DEPLOYMENT.md` for the deployed addresses and the commands to drive the live instance.

## 5. Honest limits

See `docs/SECURITY_NOTES.md`. Not audited; MVP scope (one position per manager deployment, ERC20 pairs only).
