// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

interface IVPCLPolicyRegistry {
    struct PolicyView {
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

    function getPolicy(uint256 policyId) external view returns (PolicyView memory);
    function isPolicyActive(uint256 policyId) external view returns (bool);
    function isTickRangeAllowed(uint256 policyId, int24 tickLower, int24 tickUpper)
        external
        view
        returns (bool);
}
