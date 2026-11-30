// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { Hooks } from "@uniswap/v4-core/src/libraries/Hooks.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { BeforeSwapDelta } from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { PoolId, PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { IVPCLPolicyRegistry } from "./interfaces/IVPCLPolicyRegistry.sol";
import { IVPCLExecutionGate } from "./interfaces/IVPCLExecutionGate.sol";

interface IVPCLPositionManagerView {
    function ownerOf(uint256 tokenId) external view returns (address);
    function getPositionLiquidity(uint256 tokenId) external view returns (uint128);
}

/// @title VPCLHook
/// @notice Real Uniswap v4 IHooks implementation enforcing a manager-authenticated one-operation context.
/// @dev The manager is trusted to authenticate the curator. hookData is deliberately not treated as identity.
contract VPCLHook is IHooks {
    using PoolIdLibrary for PoolKey;

    struct ExecutionContext {
        uint256 policyId;
        bytes32 poolId;
        int24 tickLower;
        int24 tickUpper;
        bytes32 positionSalt;
        int256 liquidityDelta;
        uint64 nonce;
        address authorizedOwner;
        bool active;
        bool exitMode;
        bool consumed;
    }

    error NotPoolManager();
    error NotVPCLManager();
    error ContextAlreadyActive();
    error NoActiveContext();
    error ContextNotConsumed();
    error PolicyRejected();
    error OperationMismatch();
    error UnsupportedCallback();
    error LiquidityLimitExceeded();
    error PositionOwnerMismatch();

    IPoolManager public immutable poolManager;
    IVPCLPolicyRegistry public immutable registry;
    address public immutable vpclManager;
    address public immutable positionManager;
    ExecutionContext private _context;

    event ExecutionContextOpened(
        uint256 indexed policyId, uint64 indexed nonce, bytes32 positionSalt, bool exitMode
    );
    event ExecutionContextConsumed(uint256 indexed policyId, uint64 indexed nonce);

    constructor(
        IPoolManager poolManager_,
        IVPCLPolicyRegistry registry_,
        address vpclManager_,
        address positionManager_
    ) {
        require(address(poolManager_) != address(0), "zero pool manager");
        require(address(registry_) != address(0), "zero registry");
        require(vpclManager_ != address(0) && positionManager_ != address(0), "zero router");
        poolManager = poolManager_;
        registry = registry_;
        vpclManager = vpclManager_;
        positionManager = positionManager_;
        // Revert unless CREATE2 mining produced the exact address permission bits required by v4.
        Hooks.validateHookPermissions(IHooks(address(this)), _getHookPermissions());
    }

    modifier onlyPoolManager() {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        _;
    }

    function getHookPermissions() external pure returns (Hooks.Permissions memory permissions) {
        return _getHookPermissions();
    }

    function _getHookPermissions() private pure returns (Hooks.Permissions memory permissions) {
        permissions = Hooks.Permissions({
            beforeInitialize: false,
            afterInitialize: false,
            beforeAddLiquidity: true,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: true,
            afterRemoveLiquidity: false,
            beforeSwap: false,
            afterSwap: false,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    function beginExecution(
        uint256 policyId,
        bytes32 poolId,
        int24 tickLower,
        int24 tickUpper,
        bytes32 positionSalt,
        int256 liquidityDelta,
        uint64 nonce
    ) external {
        if (msg.sender != vpclManager) revert NotVPCLManager();
        if (_context.active) revert ContextAlreadyActive();
        if (liquidityDelta == 0 || positionSalt == bytes32(0)) revert PolicyRejected();
        if (!registry.isPolicyActive(policyId)) revert PolicyRejected();
        if (!registry.isTickRangeAllowed(policyId, tickLower, tickUpper)) revert PolicyRejected();

        IVPCLPolicyRegistry.PolicyView memory policy = registry.getPolicy(policyId);
        if (policy.poolId != poolId || nonce != policy.nonce + 1) revert PolicyRejected();
        _openContext(
            policyId,
            poolId,
            tickLower,
            tickUpper,
            positionSalt,
            liquidityDelta,
            nonce,
            policy.provider,
            false
        );
    }

    /// @notice Withdrawal authorization is based on the current NFT owner, not the curator or policy status.
    function beginExitExecution(
        uint256 policyId,
        address exitOwner,
        bytes32 poolId,
        int24 tickLower,
        int24 tickUpper,
        bytes32 positionSalt,
        int256 liquidityDelta,
        uint64 nonce
    ) external {
        if (msg.sender != vpclManager) revert NotVPCLManager();
        if (_context.active) revert ContextAlreadyActive();
        if (exitOwner == address(0) || liquidityDelta >= 0 || positionSalt == bytes32(0)) {
            revert PolicyRejected();
        }
        IVPCLPolicyRegistry.PolicyView memory policy = registry.getPolicy(policyId);
        if (policy.poolId != poolId) revert PolicyRejected();
        _openContext(
            policyId,
            poolId,
            tickLower,
            tickUpper,
            positionSalt,
            liquidityDelta,
            nonce,
            exitOwner,
            true
        );
    }

    function _openContext(
        uint256 policyId,
        bytes32 poolId,
        int24 tickLower,
        int24 tickUpper,
        bytes32 positionSalt,
        int256 liquidityDelta,
        uint64 nonce,
        address authorizedOwner,
        bool exitMode
    ) private {
        _context = ExecutionContext({
            policyId: policyId,
            poolId: poolId,
            tickLower: tickLower,
            tickUpper: tickUpper,
            positionSalt: positionSalt,
            liquidityDelta: liquidityDelta,
            nonce: nonce,
            authorizedOwner: authorizedOwner,
            active: true,
            exitMode: exitMode,
            consumed: false
        });
        emit ExecutionContextOpened(policyId, nonce, positionSalt, exitMode);
    }

    /// @notice Context is only cleared after the manager confirms the PositionManager call returned.
    function endExecution() external {
        if (msg.sender != vpclManager) revert NotVPCLManager();
        if (!_context.active) revert NoActiveContext();
        if (!_context.consumed) revert ContextNotConsumed();
        uint256 policyId = _context.policyId;
        uint64 nonce = _context.nonce;
        delete _context;
        emit ExecutionContextConsumed(policyId, nonce);
    }

    function activeContext() external view returns (ExecutionContext memory) {
        return _context;
    }

    function _validate(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        bool adding
    ) private {
        ExecutionContext storage ctx = _context;
        if (!ctx.active || ctx.consumed) revert NoActiveContext();
        if (address(key.hooks) != address(this)) revert OperationMismatch();
        if (sender != positionManager) revert OperationMismatch();
        if (PoolId.unwrap(key.toId()) != ctx.poolId) revert OperationMismatch();
        if (params.tickLower != ctx.tickLower || params.tickUpper != ctx.tickUpper) {
            revert OperationMismatch();
        }
        if (params.salt != ctx.positionSalt || params.liquidityDelta != ctx.liquidityDelta) {
            revert OperationMismatch();
        }
        if (adding != (params.liquidityDelta > 0) || (ctx.exitMode && adding)) {
            revert OperationMismatch();
        }

        uint256 tokenId = uint256(params.salt);
        if (IVPCLPositionManagerView(positionManager).ownerOf(tokenId) != ctx.authorizedOwner) {
            revert PositionOwnerMismatch();
        }

        uint128 currentLiquidity =
            IVPCLPositionManagerView(positionManager).getPositionLiquidity(tokenId);
        if (params.liquidityDelta > 0) {
            IVPCLPolicyRegistry.PolicyView memory policy = registry.getPolicy(ctx.policyId);
            if (!registry.isPolicyActive(ctx.policyId)) revert PolicyRejected();
            if (!registry.isTickRangeAllowed(ctx.policyId, params.tickLower, params.tickUpper)) {
                revert PolicyRejected();
            }
            uint256 resultingLiquidity = uint256(currentLiquidity) + uint256(params.liquidityDelta);
            if (resultingLiquidity > policy.maxLiquidityPerPosition) {
                revert LiquidityLimitExceeded();
            }
        } else {
            if (!ctx.exitMode && !registry.isPolicyActive(ctx.policyId)) revert PolicyRejected();
            if (params.liquidityDelta == type(int256).min) revert LiquidityLimitExceeded();
            if (uint256(-params.liquidityDelta) > currentLiquidity) {
                revert LiquidityLimitExceeded();
            }
        }

        // Do not delete the context here. endExecution() must verify that the callback was consumed.
        ctx.consumed = true;
    }

    function beforeAddLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        bytes calldata
    ) external onlyPoolManager returns (bytes4) {
        if (params.liquidityDelta <= 0) revert OperationMismatch();
        _validate(sender, key, params, true);
        return IHooks.beforeAddLiquidity.selector;
    }

    function beforeRemoveLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        bytes calldata
    ) external onlyPoolManager returns (bytes4) {
        if (params.liquidityDelta >= 0) revert OperationMismatch();
        _validate(sender, key, params, false);
        return IHooks.beforeRemoveLiquidity.selector;
    }

    function beforeInitialize(address, PoolKey calldata, uint160) external pure returns (bytes4) {
        revert UnsupportedCallback();
    }

    function afterInitialize(address, PoolKey calldata, uint160, int24)
        external
        pure
        returns (bytes4)
    {
        revert UnsupportedCallback();
    }

    function afterAddLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) external pure returns (bytes4, BalanceDelta) {
        revert UnsupportedCallback();
    }

    function afterRemoveLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) external pure returns (bytes4, BalanceDelta) {
        revert UnsupportedCallback();
    }

    function beforeSwap(address, PoolKey calldata, SwapParams calldata, bytes calldata)
        external
        pure
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        revert UnsupportedCallback();
    }

    function afterSwap(address, PoolKey calldata, SwapParams calldata, BalanceDelta, bytes calldata)
        external
        pure
        returns (bytes4, int128)
    {
        revert UnsupportedCallback();
    }

    function beforeDonate(address, PoolKey calldata, uint256, uint256, bytes calldata)
        external
        pure
        returns (bytes4)
    {
        revert UnsupportedCallback();
    }

    function afterDonate(address, PoolKey calldata, uint256, uint256, bytes calldata)
        external
        pure
        returns (bytes4)
    {
        revert UnsupportedCallback();
    }
}
