// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title PolicyRegistry
/// @notice Stores provider-authored mandates. This contract does not execute liquidity operations.
/// @dev Pool identity is stored as PoolId (bytes32) to avoid duplicating PoolKey storage.
contract PolicyRegistry {
    struct Policy {
        address provider;
        address curator;
        bytes32 poolId;
        int24 minAllowedTick;
        int24 maxAllowedTick;
        uint128 maxLiquidityPerPosition;
        uint32 maxOperations;
        uint32 operationsUsed;
        uint64 expiresAt;
        uint64 nonce;
        bool revoked;
        bool exists;
    }

    error ZeroAddress();
    error InvalidPolicyBounds();
    error InvalidExpiry();
    error InvalidOperationLimit();
    error UnknownPolicy();
    error NotProvider();
    error NotManager();
    error PolicyInactive();
    error OperationLimitReached();
    error NotDeployer();
    error ManagerAlreadySet();

    address public immutable deployer;
    address public manager;
    uint256 public nextPolicyId = 1;
    mapping(uint256 policyId => Policy policy) private _policies;

    event PolicyCreated(
        uint256 indexed policyId,
        address indexed provider,
        address indexed curator,
        bytes32 poolId,
        uint64 expiresAt
    );
    event PolicyRevoked(uint256 indexed policyId, address indexed provider);
    event OperationConsumed(uint256 indexed policyId, uint64 nonce, uint32 operationsUsed);

    constructor() {
        deployer = msg.sender;
    }

    /// @notice One-time wiring avoids a circular deployment dependency with VPCLManager.
    function setManager(address manager_) external {
        if (msg.sender != deployer) revert NotDeployer();
        if (manager != address(0)) revert ManagerAlreadySet();
        if (manager_ == address(0)) revert ZeroAddress();
        manager = manager_;
    }

    /// @notice Creates a policy. The caller is permanently recorded as its provider.
    /// @dev MVP supports one pool and one curator per policy. Tick bounds are inclusive.
    function createPolicy(
        address curator,
        bytes32 poolId,
        int24 minAllowedTick,
        int24 maxAllowedTick,
        uint128 maxLiquidityPerPosition,
        uint32 maxOperations,
        uint64 expiresAt
    ) external returns (uint256 policyId) {
        return _createPolicy(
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

    /// @notice Manager wrapper preserves the provider identity of the external caller.
    function createPolicyFor(
        address provider,
        address curator,
        bytes32 poolId,
        int24 minAllowedTick,
        int24 maxAllowedTick,
        uint128 maxLiquidityPerPosition,
        uint32 maxOperations,
        uint64 expiresAt
    ) external returns (uint256 policyId) {
        if (msg.sender != manager) revert NotManager();
        if (provider == address(0)) revert ZeroAddress();
        return _createPolicy(
            provider,
            curator,
            poolId,
            minAllowedTick,
            maxAllowedTick,
            maxLiquidityPerPosition,
            maxOperations,
            expiresAt
        );
    }

    function _createPolicy(
        address provider,
        address curator,
        bytes32 poolId,
        int24 minAllowedTick,
        int24 maxAllowedTick,
        uint128 maxLiquidityPerPosition,
        uint32 maxOperations,
        uint64 expiresAt
    ) private returns (uint256 policyId) {
        if (curator == address(0) || poolId == bytes32(0)) revert ZeroAddress();
        if (minAllowedTick >= maxAllowedTick || maxLiquidityPerPosition == 0) {
            revert InvalidPolicyBounds();
        }
        if (expiresAt <= block.timestamp) revert InvalidExpiry();
        if (maxOperations == 0) revert InvalidOperationLimit();

        policyId = nextPolicyId++;
        _policies[policyId] = Policy({
            provider: provider,
            curator: curator,
            poolId: poolId,
            minAllowedTick: minAllowedTick,
            maxAllowedTick: maxAllowedTick,
            maxLiquidityPerPosition: maxLiquidityPerPosition,
            maxOperations: maxOperations,
            operationsUsed: 0,
            expiresAt: expiresAt,
            nonce: 0,
            revoked: false,
            exists: true
        });

        emit PolicyCreated(policyId, provider, curator, poolId, expiresAt);
    }

    /// @notice Provider can revoke without curator cooperation.
    function revokePolicy(uint256 policyId) external {
        Policy storage policy = _requirePolicy(policyId);
        if (msg.sender != policy.provider) revert NotProvider();
        if (!policy.revoked) {
            policy.revoked = true;
            emit PolicyRevoked(policyId, msg.sender);
        }
    }

    /// @notice Manager wrapper preserves provider-only revocation semantics.
    function revokePolicyFor(uint256 policyId, address provider) external {
        if (msg.sender != manager) revert NotManager();
        Policy storage policy = _requirePolicy(policyId);
        if (provider != policy.provider) revert NotProvider();
        if (!policy.revoked) {
            policy.revoked = true;
            emit PolicyRevoked(policyId, provider);
        }
    }

    /// @notice Manager-only accounting hook for a successfully executed operation.
    /// @dev NOT WIRED to PositionManager in this foundation. Do not call independently in production.
    function consumeOperation(uint256 policyId) external returns (uint64 newNonce) {
        if (msg.sender != manager) revert NotManager();
        Policy storage policy = _requirePolicy(policyId);
        _requireActive(policy);
        if (policy.operationsUsed >= policy.maxOperations) revert OperationLimitReached();
        policy.operationsUsed++;
        newNonce = ++policy.nonce;
        emit OperationConsumed(policyId, newNonce, policy.operationsUsed);
    }

    function getPolicy(uint256 policyId) external view returns (Policy memory) {
        return _requirePolicyView(policyId);
    }

    function isPolicyActive(uint256 policyId) external view returns (bool) {
        Policy storage policy = _policies[policyId];
        return policy.exists && !policy.revoked && block.timestamp < policy.expiresAt
            && policy.operationsUsed < policy.maxOperations;
    }

    function isTickRangeAllowed(uint256 policyId, int24 tickLower, int24 tickUpper)
        external
        view
        returns (bool)
    {
        Policy storage policy = _requirePolicyView(policyId);
        return tickLower < tickUpper && tickLower >= policy.minAllowedTick
            && tickUpper <= policy.maxAllowedTick;
    }

    function _requirePolicy(uint256 policyId) private view returns (Policy storage policy) {
        policy = _policies[policyId];
        if (!policy.exists) revert UnknownPolicy();
    }

    function _requirePolicyView(uint256 policyId) private view returns (Policy storage policy) {
        policy = _policies[policyId];
        if (!policy.exists) revert UnknownPolicy();
    }

    function _requireActive(Policy storage policy) private view {
        if (policy.revoked || block.timestamp >= policy.expiresAt) revert PolicyInactive();
    }
}
