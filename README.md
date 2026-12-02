# VPCL: Verifiable Policy-Controlled Liquidity

VPCL is a Uniswap v4 hook project exploring how liquidity providers can allow another party to manage their liquidity positions without giving up ownership of those positions.

The idea is simple: a liquidity provider should be able to choose who manages their position and define exactly what that person or automated agent is allowed to do.

## Why I Am Building This

Liquidity providers may want someone with more experience, or an automated strategy, to manage their positions.

However, delegating that responsibility can introduce risks. Transferring custody or granting broad NFT approval can give another party more control than the provider intended.

I wanted to explore whether this could be handled differently using Uniswap v4 hooks and onchain permissions.

## How VPCL Works

A provider creates a policy that defines:

- The authorised curator.
- The pool and permitted tick range.
- The maximum liquidity allowed.
- The number of operations permitted.
- The policy expiry and revocation conditions.

The curator can then perform permitted liquidity changes through the VPCL Manager.

The hook checks that each liquidity operation matches an execution context authorised by the manager. If the operation does not satisfy the policy, it is rejected.

The provider retains ownership of the position NFT.

## Main Contracts

### `PolicyRegistry.sol`

Stores the policies and tracks their status, operation count and nonce. It checks whether a policy is still valid.

### `VPCLManager.sol`

Coordinates position registration, funding and authorised liquidity operations. It also provides the exit and refund functions.

### `VPCLHook.sol`

Checks liquidity callbacks before allowing liquidity changes. It verifies the execution context created by the manager.

### `HookMiner.sol`

Used to find a CREATE2 salt that produces a hook address with the required permission bits.

## Current Implementation

The current implementation supports:

- Policy creation and revocation.
- Curator-restricted liquidity increases and decreases.
- Tick-range and liquidity limits.
- Operation limits and policy expiry.
- Position ownership remaining with the provider.
- Position exit by the current NFT owner through the manager.
- Refund of unused funds.

The current MVP supports one registered position per manager deployment and one fixed tick range.

## Testing

The project has two main test files:

- `PolicyRegistry.t.sol`: Unit tests for policy creation, validation, expiry, revocation and operation limits.
- `VPCLIntegration.t.sol`: Integration tests covering the manager, hook and Uniswap v4 infrastructure.

The latest test run on my development environment reported:

- **21 passing PolicyRegistry tests.**
- **41 passing integration tests.**
- **62 passing tests in total.**

The integration tests use Uniswap v4's PoolManager, PositionManager and Permit2 test infrastructure. They also include fuzz tests for several policy constraints.

Passing tests do not guarantee that a smart contract is secure. The project has not undergone an independent security audit.

## Current Limitations

This is an MVP, not a production-ready liquidity-management system.

Current limitations include:

- One registered position per manager deployment.
- One fixed tick range per policy.
- ERC20 pairs only. Native ETH is not supported.
- The current NFT owner must approve the manager for that specific NFT before exiting.
- No public testnet deployment yet.
- No frontend yet.
- No independent security audit.

## Development Status

The smart contracts and initial test suite are implemented. My next priorities are further security review, testnet deployment and a simple interface for providers and curators.

## Dependencies

The project uses:

- Uniswap v4-core
- Uniswap v4-periphery
- Permit2
- Foundry and forge-std

The Uniswap dependencies are pinned to specific commits in the repository.

## Credits and Development Tools

AI assistants, including ChatGPT and Claude, were used as development and review aids. The implementation and test results are being checked in the development environment.

## License

MIT