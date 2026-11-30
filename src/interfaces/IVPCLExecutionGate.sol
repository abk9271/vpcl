// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice Manager-to-hook execution handshake. Calls must be synchronous and atomic.
interface IVPCLExecutionGate {
    function vpclManager() external view returns (address);
    function positionManager() external view returns (address);
    function registry() external view returns (address);

    function beginExecution(
        uint256 policyId,
        bytes32 poolId,
        int24 tickLower,
        int24 tickUpper,
        bytes32 positionSalt,
        int256 liquidityDelta,
        uint64 nonce
    ) external;

    /// @notice Opens a withdrawal-only context for the current NFT owner, even after policy expiry/revocation.
    function beginExitExecution(
        uint256 policyId,
        address exitOwner,
        bytes32 poolId,
        int24 tickLower,
        int24 tickUpper,
        bytes32 positionSalt,
        int256 liquidityDelta,
        uint64 nonce
    ) external;

    /// @notice Must only succeed after exactly one matching liquidity callback consumed the context.
    function endExecution() external;
}
