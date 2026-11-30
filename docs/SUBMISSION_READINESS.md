# Submission readiness report

## Changes in this revision

- Enabled Foundry `via_ir = true` to address the previously observed stack-too-deep compiler failure. This configuration change is not proof that the project compiles.
- Added explicit PoolKey hook identity checks in VPCLManager during position registration, funding, execution verification and owner exit.
- Added a corresponding PoolKey hook identity check in VPCLHook callback validation.
- Kept token-specific NFT approval only. `setApprovalForAll` is deliberately not accepted because it grants broader authority over the owner's PositionManager NFTs.
- Clarified that `hasRegisteredPosition` enforces one registered NFT across the entire manager deployment.
- Expanded PolicyRegistry unit tests for invalid inputs, provider/manager authorization, nonce progression and quota boundaries.
- Added `scripts/verify.sh` and an AI coding assistant handoff guide.

## Verification actually performed in this preparation environment

- Archive integrity and file listing: inspected.
- Source edits and structural brace checks: performed.
- Foundry compilation: NOT RUN. `forge` is not installed in this environment.
- Foundry tests: NOT RUN.
- `forge fmt --check`: NOT RUN.
- Real Uniswap v4 PositionManager/PoolManager integration: NOT RUN.
- CREATE2 hook deployment and permission-bit validation on a test chain: NOT RUN.

## Remaining blockers before calling this hackathon demo verified

1. Install the exact pinned Uniswap dependencies and run `./scripts/verify.sh`.
2. Add and pass VPCLManager and VPCLHook integration tests against the pinned PositionManager and PoolManager.
3. Prove the callback sender and `params.salt == bytes32(tokenId)` assumptions from the actual pinned implementation in executable tests.
4. Test ERC20/Permit2 settlement and refund paths, including rollback and malicious token behaviour.
5. Mine/deploy the hook with the exact required permission bits and verify all deployment wiring.
6. Test the complete provider and curator flow on a test network.

## Verdict

This archive is a patched submission candidate, not a verified submission-ready or production-ready release. The most important new hook-identity guard is implemented, but no compiler or test result is claimed. Submit only after the listed verification gates pass, or disclose the remaining gaps accurately in the hackathon submission.
