// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import { PolicyRegistry } from "./PolicyRegistry.sol";
import { IVPCLExecutionGate } from "./interfaces/IVPCLExecutionGate.sol";
import { IPositionManager } from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import { Actions } from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {
    PositionInfo,
    PositionInfoLibrary
} from "@uniswap/v4-periphery/src/libraries/PositionInfoLibrary.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId, PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";

interface IERC721PositionApproval {
    function ownerOf(uint256 tokenId) external view returns (address);
    function getApproved(uint256 tokenId) external view returns (address);
}

interface IERC20VPCL {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
}

interface IPositionManagerPermit2 {
    function permit2() external view returns (address);
}

interface IPermit2Approval {
    function approve(address token, address spender, uint160 amount, uint48 expiration) external;
}

/// @title VPCLManager
/// @notice Restricted execution router for one registered Uniswap v4 PositionManager NFT per deployment.
/// @dev No arbitrary calldata, arbitrary target calls, delegatecall, NFT transfer, mint or burn actions.
///      MVP limitation: manages liquidity in the registered NFT's fixed tick range; range migration is a later phase.
contract VPCLManager {
    using PoolIdLibrary for PoolKey;
    using PositionInfoLibrary for PositionInfo;

    error ZeroAddress();
    error NotPolicyProvider();
    error NotCurator();
    error AlreadyRegistered();
    error UnknownPosition();
    error NotDeployer();
    error HookAlreadySet();
    error PositionOwnerMismatch();
    error PositionNotApproved();
    error PositionPolicyMismatch();
    error InvalidLiquidityDelta();
    error LiquidityLimitExceeded();
    error NativeCurrencyUnsupported();
    error TokenTransferFailed();
    error TokenAmountTooLarge();
    error DeadlineExpired();
    error PolicyInactive();
    error Reentrancy();
    error HookConfigurationMismatch();
    error HookNotConfigured();

    struct RegisteredPosition {
        address provider;
        uint256 tokenId;
        uint256 policyId;
        bool exists;
    }

    PolicyRegistry public immutable registry;
    IVPCLExecutionGate public hook;
    address public immutable deployer;
    IPositionManager public immutable positionManager;
    mapping(uint256 policyId => RegisteredPosition position) public positions;
    mapping(uint256 policyId => uint64 nonce) public exitNonces;
    bool public hasRegisteredPosition;
    uint256 private _lock = 1;

    modifier hookConfigured() {
        if (address(hook) == address(0)) revert HookNotConfigured();
        _;
    }

    modifier nonReentrant() {
        if (_lock != 1) revert Reentrancy();
        _lock = 2;
        _;
        _lock = 1;
    }

    event PositionRegistered(
        uint256 indexed policyId, uint256 indexed tokenId, address indexed provider
    );
    event LiquidityChanged(
        uint256 indexed policyId,
        uint256 indexed tokenId,
        int256 liquidityDelta,
        address indexed caller
    );
    event ProviderExit(
        uint256 indexed policyId,
        uint256 indexed tokenId,
        uint256 liquidityRemoved,
        address indexed owner
    );
    event PositionFunded(
        uint256 indexed policyId,
        address indexed token0,
        uint256 amount0,
        address indexed token1,
        uint256 amount1
    );
    event UnusedFundsRefunded(uint256 indexed policyId, address indexed provider);

    constructor(PolicyRegistry registry_, address positionManager_) {
        if (address(registry_) == address(0) || positionManager_ == address(0)) {
            revert ZeroAddress();
        }
        registry = registry_;
        positionManager = IPositionManager(positionManager_);
        deployer = msg.sender;
    }

    function setHook(IVPCLExecutionGate hook_) external {
        if (msg.sender != deployer) revert NotDeployer();
        if (address(hook) != address(0)) revert HookAlreadySet();
        if (address(hook_) == address(0)) revert ZeroAddress();
        if (
            hook_.vpclManager() != address(this)
                || hook_.positionManager() != address(positionManager)
                || hook_.registry() != address(registry)
        ) revert HookConfigurationMismatch();
        hook = hook_;
    }

    function createPolicy(
        address curator,
        bytes32 poolId,
        int24 minAllowedTick,
        int24 maxAllowedTick,
        uint128 maxLiquidityPerPosition,
        uint32 maxOperations,
        uint64 expiresAt
    ) external returns (uint256) {
        return registry.createPolicyFor(
            msg.sender,
            curator,
            poolId,
            minAllowedTick,
            maxAllowedTick,
            maxLiquidityPerPosition,
            maxOperations,
            expiresAt
        );
    }

    function revokePolicy(uint256 policyId) external {
        registry.revokePolicyFor(policyId, msg.sender);
    }

    /// @notice Registers the deployment's single NFT after verifying owner, pool, hook, ticks, liquidity and token-specific approval.
    function registerPosition(uint256 policyId, uint256 tokenId)
        external
        hookConfigured
        nonReentrant
    {
        PolicyRegistry.Policy memory policy = registry.getPolicy(policyId);
        if (policy.provider != msg.sender) revert NotPolicyProvider();
        if (positions[policyId].exists || hasRegisteredPosition) revert AlreadyRegistered();
        if (!registry.isPolicyActive(policyId)) revert PositionPolicyMismatch();
        if (IERC721PositionApproval(address(positionManager)).ownerOf(tokenId) != msg.sender) {
            revert PositionOwnerMismatch();
        }
        _requireManagerApproval(tokenId);
        (PoolKey memory key, PositionInfo info) = positionManager.getPoolAndPositionInfo(tokenId);
        _requireExpectedHook(key);
        if (PoolId.unwrap(key.toId()) != policy.poolId) revert PositionPolicyMismatch();
        int24 lower = info.tickLower();
        int24 upper = info.tickUpper();
        if (!registry.isTickRangeAllowed(policyId, lower, upper)) revert PositionPolicyMismatch();
        uint128 initialLiquidity = positionManager.getPositionLiquidity(tokenId);
        if (initialLiquidity == 0) revert InvalidLiquidityDelta();
        if (initialLiquidity > policy.maxLiquidityPerPosition) revert LiquidityLimitExceeded();
        positions[policyId] = RegisteredPosition(msg.sender, tokenId, policyId, true);
        hasRegisteredPosition = true;
        emit PositionRegistered(policyId, tokenId, msg.sender);
    }

    /// @notice Provider funds manager-owned settlement balance for an increase. ERC20-only MVP.
    /// @dev PositionManager uses the manager as the unlock locker/payer; Permit2 allowance is therefore from this manager.
    function fundPosition(uint256 policyId, uint256 amount0, uint256 amount1)
        external
        nonReentrant
    {
        RegisteredPosition memory position = _requirePosition(policyId);
        if (msg.sender != position.provider) revert NotPolicyProvider();
        (PoolKey memory key,) = positionManager.getPoolAndPositionInfo(position.tokenId);
        _requireExpectedHook(key);
        address token0 = Currency.unwrap(key.currency0);
        address token1 = Currency.unwrap(key.currency1);
        if (token0 == address(0) || token1 == address(0)) revert NativeCurrencyUnsupported();
        _pullExact(token0, msg.sender, amount0);
        _pullExact(token1, msg.sender, amount1);
        address permit2 = IPositionManagerPermit2(address(positionManager)).permit2();
        if (permit2 == address(0)) revert ZeroAddress();
        uint256 balance0 = IERC20VPCL(token0).balanceOf(address(this));
        uint256 balance1 = IERC20VPCL(token1).balanceOf(address(this));
        if (balance0 > type(uint160).max || balance1 > type(uint160).max) {
            revert TokenAmountTooLarge();
        }
        _safeApprove(token0, permit2, 0);
        _safeApprove(token1, permit2, 0);
        _safeApprove(token0, permit2, balance0);
        _safeApprove(token1, permit2, balance1);
        uint48 expiration = uint48(block.timestamp + 1 days);
        IPermit2Approval(permit2)
            .approve(token0, address(positionManager), uint160(balance0), expiration);
        IPermit2Approval(permit2)
            .approve(token1, address(positionManager), uint160(balance1), expiration);
        emit PositionFunded(policyId, token0, amount0, token1, amount1);
    }

    /// @notice Curator may increase or decrease liquidity only within the registered NFT's fixed range.
    function executeLiquidityChange(
        uint256 policyId,
        int256 liquidityDelta,
        uint128 amount0Limit,
        uint128 amount1Limit,
        uint256 deadline
    ) external hookConfigured nonReentrant {
        if (deadline < block.timestamp) revert DeadlineExpired();
        if (liquidityDelta == 0 || liquidityDelta == type(int256).min) {
            revert InvalidLiquidityDelta();
        }
        PolicyRegistry.Policy memory policy = registry.getPolicy(policyId);
        if (msg.sender != policy.curator) revert NotCurator();
        if (!registry.isPolicyActive(policyId)) revert PolicyInactive();
        RegisteredPosition memory position = _requirePosition(policyId);
        _verifyRegisteredPosition(policy, position, true);

        (PoolKey memory key, PositionInfo info) =
            positionManager.getPoolAndPositionInfo(position.tokenId);
        uint128 currentLiquidity = positionManager.getPositionLiquidity(position.tokenId);
        if (liquidityDelta > 0) {
            if (
                uint256(currentLiquidity) + uint256(liquidityDelta) > policy.maxLiquidityPerPosition
            ) {
                revert LiquidityLimitExceeded();
            }
        } else if (uint256(-liquidityDelta) > currentLiquidity) {
            revert LiquidityLimitExceeded();
        }

        uint64 nextNonce = policy.nonce + 1;
        hook.beginExecution(
            policyId,
            PoolId.unwrap(key.toId()),
            info.tickLower(),
            info.tickUpper(),
            bytes32(position.tokenId),
            liquidityDelta,
            nextNonce
        );
        _executePositionAction(
            position, key, liquidityDelta, amount0Limit, amount1Limit, deadline, position.provider
        );
        uint64 consumedNonce = registry.consumeOperation(policyId);
        if (consumedNonce != nextNonce) revert PositionPolicyMismatch();
        hook.endExecution();
        emit LiquidityChanged(policyId, position.tokenId, liquidityDelta, msg.sender);

        if (liquidityDelta > 0) _refundTokenBalances(policyId, key, position.provider);
    }

    /// @notice Current NFT owner can withdraw without curator cooperation, even after policy expiry or revocation.
    function ownerExit(uint256 policyId, uint128 amount0Min, uint128 amount1Min, uint256 deadline)
        external
        hookConfigured
        nonReentrant
    {
        if (deadline < block.timestamp) revert DeadlineExpired();
        RegisteredPosition memory position = _requirePosition(policyId);
        address currentOwner =
            IERC721PositionApproval(address(positionManager)).ownerOf(position.tokenId);
        if (msg.sender != currentOwner) revert PositionOwnerMismatch();
        _requireManagerApproval(position.tokenId);
        uint128 currentLiquidity = positionManager.getPositionLiquidity(position.tokenId);
        if (currentLiquidity == 0) revert InvalidLiquidityDelta();
        (PoolKey memory key, PositionInfo info) =
            positionManager.getPoolAndPositionInfo(position.tokenId);
        _requireExpectedHook(key);
        uint64 nonce = ++exitNonces[policyId];
        hook.beginExitExecution(
            policyId,
            currentOwner,
            PoolId.unwrap(key.toId()),
            info.tickLower(),
            info.tickUpper(),
            bytes32(position.tokenId),
            -int256(uint256(currentLiquidity)),
            nonce
        );
        _executePositionAction(
            position,
            key,
            -int256(uint256(currentLiquidity)),
            amount0Min,
            amount1Min,
            deadline,
            currentOwner
        );
        hook.endExecution();
        PolicyRegistry.Policy memory exitPolicy = registry.getPolicy(policyId);
        registry.revokePolicyFor(policyId, exitPolicy.provider);
        emit ProviderExit(policyId, position.tokenId, currentLiquidity, currentOwner);
    }

    /// @notice Returns any unspent ERC20 settlement balance to the registered provider.
    function refundUnusedFunds(uint256 policyId) external nonReentrant {
        RegisteredPosition memory position = _requirePosition(policyId);
        if (msg.sender != position.provider) revert NotPolicyProvider();
        (PoolKey memory key,) = positionManager.getPoolAndPositionInfo(position.tokenId);
        _refundTokenBalances(policyId, key, position.provider);
    }

    function getRegisteredPosition(uint256 policyId)
        external
        view
        returns (RegisteredPosition memory)
    {
        RegisteredPosition memory position = positions[policyId];
        if (!position.exists) revert UnknownPosition();
        return position;
    }

    function _executePositionAction(
        RegisteredPosition memory position,
        PoolKey memory key,
        int256 liquidityDelta,
        uint128 amount0Limit,
        uint128 amount1Limit,
        uint256 deadline,
        address proceedsRecipient
    ) private {
        bytes memory actions;
        bytes[] memory params = new bytes[](2);
        if (liquidityDelta > 0) {
            actions =
                abi.encodePacked(uint8(Actions.INCREASE_LIQUIDITY), uint8(Actions.SETTLE_PAIR));
            params[0] = abi.encode(
                position.tokenId, uint256(liquidityDelta), amount0Limit, amount1Limit, bytes("")
            );
            params[1] = abi.encode(key.currency0, key.currency1);
        } else {
            actions = abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY), uint8(Actions.TAKE_PAIR));
            params[0] = abi.encode(
                position.tokenId, uint256(-liquidityDelta), amount0Limit, amount1Limit, bytes("")
            );
            params[1] = abi.encode(key.currency0, key.currency1, proceedsRecipient);
        }
        positionManager.modifyLiquidities(abi.encode(actions, params), deadline);
    }

    function _verifyRegisteredPosition(
        PolicyRegistry.Policy memory policy,
        RegisteredPosition memory position,
        bool requireApproval
    ) private view {
        if (
            IERC721PositionApproval(address(positionManager)).ownerOf(position.tokenId)
                != policy.provider
        ) {
            revert PositionOwnerMismatch();
        }
        if (requireApproval) _requireManagerApproval(position.tokenId);
        (PoolKey memory key, PositionInfo info) =
            positionManager.getPoolAndPositionInfo(position.tokenId);
        _requireExpectedHook(key);
        if (PoolId.unwrap(key.toId()) != policy.poolId) revert PositionPolicyMismatch();
        if (!registry.isTickRangeAllowed(position.policyId, info.tickLower(), info.tickUpper())) {
            revert PositionPolicyMismatch();
        }
    }

    function _requireManagerApproval(uint256 tokenId) private view {
        IERC721PositionApproval nft = IERC721PositionApproval(address(positionManager));
        // Deliberately require token-specific approval. setApprovalForAll would grant
        // this manager authority over every PositionManager NFT owned by the provider.
        if (nft.getApproved(tokenId) != address(this)) {
            revert PositionNotApproved();
        }
    }

    function _requireExpectedHook(PoolKey memory key) private view {
        if (address(key.hooks) != address(hook)) revert PositionPolicyMismatch();
    }

    function _requirePosition(uint256 policyId)
        private
        view
        returns (RegisteredPosition memory position)
    {
        position = positions[policyId];
        if (!position.exists) revert UnknownPosition();
    }

    function _pullExact(address token, address from, uint256 amount) private {
        if (amount == 0) return;
        uint256 beforeBalance = IERC20VPCL(token).balanceOf(address(this));
        (bool ok, bytes memory data) =
            token.call(abi.encodeCall(IERC20VPCL.transferFrom, (from, address(this), amount)));
        if (!ok || (data.length != 0 && !abi.decode(data, (bool)))) revert TokenTransferFailed();
        if (IERC20VPCL(token).balanceOf(address(this)) - beforeBalance != amount) {
            revert TokenTransferFailed();
        }
    }

    function _safeApprove(address token, address spender, uint256 amount) private {
        (bool ok, bytes memory data) =
            token.call(abi.encodeCall(IERC20VPCL.approve, (spender, amount)));
        if (!ok || (data.length != 0 && !abi.decode(data, (bool)))) revert TokenTransferFailed();
    }

    function _refundTokenBalances(uint256 policyId, PoolKey memory key, address recipient) private {
        address token0 = Currency.unwrap(key.currency0);
        address token1 = Currency.unwrap(key.currency1);
        if (token0 == address(0) || token1 == address(0)) revert NativeCurrencyUnsupported();
        uint256 balance0 = IERC20VPCL(token0).balanceOf(address(this));
        uint256 balance1 = IERC20VPCL(token1).balanceOf(address(this));
        if (balance0 != 0) _safeTransfer(token0, recipient, balance0);
        if (balance1 != 0) _safeTransfer(token1, recipient, balance1);
        address permit2 = IPositionManagerPermit2(address(positionManager)).permit2();
        IPermit2Approval(permit2)
            .approve(token0, address(positionManager), 0, uint48(block.timestamp + 1 days));
        IPermit2Approval(permit2)
            .approve(token1, address(positionManager), 0, uint48(block.timestamp + 1 days));
        _safeApprove(token0, permit2, 0);
        _safeApprove(token1, permit2, 0);
        emit UnusedFundsRefunded(policyId, recipient);
    }

    function _safeTransfer(address token, address recipient, uint256 amount) private {
        (bool ok, bytes memory data) =
            token.call(abi.encodeCall(IERC20VPCL.transfer, (recipient, amount)));
        if (!ok || (data.length != 0 && !abi.decode(data, (bool)))) revert TokenTransferFailed();
    }

    /// @notice Provider creates the first position inside the hooked pool and registers it atomically.
    /// @dev The hook rejects any liquidity change without a manager-opened context, so minting must go
    ///      through the manager. The provider must approve this manager for the new tokenId afterwards.
    function mintAndRegister(
        uint256 policyId,
        PoolKey memory key,
        int24 tickLower,
        int24 tickUpper,
        uint128 liquidity,
        uint128 amount0Max,
        uint128 amount1Max,
        uint256 deadline
    ) external hookConfigured nonReentrant returns (uint256 tokenId) {
        if (deadline < block.timestamp) revert DeadlineExpired();
        (PolicyRegistry.Policy memory policy, bytes32 poolId) =
            _validateMint(policyId, key, tickLower, tickUpper, liquidity);
        _fundForMint(key, amount0Max, amount1Max);
        tokenId = positionManager.nextTokenId();
        hook.beginExecution(
            policyId,
            poolId,
            tickLower,
            tickUpper,
            bytes32(tokenId),
            int256(uint256(liquidity)),
            policy.nonce + 1
        );
        _runMint(key, tickLower, tickUpper, liquidity, amount0Max, amount1Max, deadline);
        hook.endExecution();
        if (IERC721PositionApproval(address(positionManager)).ownerOf(tokenId) != msg.sender) {
            revert PositionOwnerMismatch();
        }
        positions[policyId] = RegisteredPosition(msg.sender, tokenId, policyId, true);
        hasRegisteredPosition = true;
        emit PositionRegistered(policyId, tokenId, msg.sender);
        _refundTokenBalances(policyId, key, msg.sender);
    }

    function _validateMint(
        uint256 policyId,
        PoolKey memory key,
        int24 tickLower,
        int24 tickUpper,
        uint128 liquidity
    ) private view returns (PolicyRegistry.Policy memory policy, bytes32 poolId) {
        policy = registry.getPolicy(policyId);
        if (policy.provider != msg.sender) revert NotPolicyProvider();
        if (positions[policyId].exists || hasRegisteredPosition) revert AlreadyRegistered();
        if (!registry.isPolicyActive(policyId)) revert PolicyInactive();
        if (address(key.hooks) != address(hook)) revert PositionPolicyMismatch();
        poolId = PoolId.unwrap(key.toId());
        if (poolId != policy.poolId) revert PositionPolicyMismatch();
        if (!registry.isTickRangeAllowed(policyId, tickLower, tickUpper)) {
            revert PositionPolicyMismatch();
        }
        if (liquidity == 0) revert InvalidLiquidityDelta();
        if (liquidity > policy.maxLiquidityPerPosition) revert LiquidityLimitExceeded();
    }

    function _fundForMint(PoolKey memory key, uint128 amount0Max, uint128 amount1Max) private {
        address token0 = Currency.unwrap(key.currency0);
        address token1 = Currency.unwrap(key.currency1);
        if (token0 == address(0) || token1 == address(0)) revert NativeCurrencyUnsupported();
        _pullExact(token0, msg.sender, amount0Max);
        _pullExact(token1, msg.sender, amount1Max);
        address permit2 = IPositionManagerPermit2(address(positionManager)).permit2();
        if (permit2 == address(0)) revert ZeroAddress();
        uint256 balance0 = IERC20VPCL(token0).balanceOf(address(this));
        uint256 balance1 = IERC20VPCL(token1).balanceOf(address(this));
        if (balance0 > type(uint160).max || balance1 > type(uint160).max) {
            revert TokenAmountTooLarge();
        }
        _safeApprove(token0, permit2, 0);
        _safeApprove(token1, permit2, 0);
        _safeApprove(token0, permit2, balance0);
        _safeApprove(token1, permit2, balance1);
        uint48 expiration = uint48(block.timestamp + 1 days);
        IPermit2Approval(permit2)
            .approve(token0, address(positionManager), uint160(balance0), expiration);
        IPermit2Approval(permit2)
            .approve(token1, address(positionManager), uint160(balance1), expiration);
    }

    function _runMint(
        PoolKey memory key,
        int24 tickLower,
        int24 tickUpper,
        uint128 liquidity,
        uint128 amount0Max,
        uint128 amount1Max,
        uint256 deadline
    ) private {
        bytes memory actions = abi.encodePacked(
            uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR)
        );
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(
            key,
            tickLower,
            tickUpper,
            uint256(liquidity),
            amount0Max,
            amount1Max,
            msg.sender,
            bytes("")
        );
        params[1] = abi.encode(key.currency0, key.currency1);
        positionManager.modifyLiquidities(abi.encode(actions, params), deadline);
    }
}
