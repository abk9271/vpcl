# Deployment notes

No production deployment script is supplied yet. The hook constructor now calls `Hooks.validateHookPermissions`, so it will revert unless deployed at an address with the exact enabled low bits.

For this hook:

- `BEFORE_ADD_LIQUIDITY_FLAG = 1 << 11 = 0x0800`
- `BEFORE_REMOVE_LIQUIDITY_FLAG = 1 << 9 = 0x0200`
- Combined required mask: `0x0A00`

Use `src/libraries/HookMiner.sol` to mine a CREATE2 salt from the exact hook creation code and constructor arguments. The CREATE2 deployer used for mining must be the same deployer that actually executes the CREATE2 deployment. Assert the deployed address equals the mined address.

Recommended wiring order:

1. Deploy PolicyRegistry.
2. Deploy VPCLManager with the pinned PositionManager address.
3. Set the registry manager once.
4. Mine and deploy VPCLHook with PoolManager, registry, manager and PositionManager addresses.
5. Set the hook on VPCLManager once.
6. Create a new pool whose PoolKey contains this hook address.

Do not use an existing pool with a different hook. The hook address is part of PoolKey and cannot be changed after pool initialization.
