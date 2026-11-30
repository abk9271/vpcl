// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice Minimal CREATE2 hook address miner compatible with the Uniswap v4 14-bit permission mask.
/// @dev Adapted from the public Uniswap v4 hook-mining pattern; keep this implementation reviewed.
library HookMiner {
    uint160 internal constant FLAG_MASK = (1 << 14) - 1;
    uint256 internal constant MAX_LOOP = 200_000;

    error SaltNotFound();

    function find(
        address create2Deployer,
        uint160 flags,
        bytes memory creationCode,
        bytes memory constructorArgs
    ) internal view returns (address hookAddress, bytes32 salt) {
        bytes32 initCodeHash = keccak256(abi.encodePacked(creationCode, constructorArgs));
        for (uint256 i; i < MAX_LOOP; ++i) {
            salt = bytes32(i);
            hookAddress = computeAddress(create2Deployer, salt, initCodeHash);
            if ((uint160(hookAddress) & FLAG_MASK) == flags && hookAddress.code.length == 0) {
                return (hookAddress, salt);
            }
        }
        revert SaltNotFound();
    }

    function computeAddress(address create2Deployer, bytes32 salt, bytes32 initCodeHash)
        internal
        pure
        returns (address)
    {
        return address(
            uint160(
                uint256(
                    keccak256(abi.encodePacked(bytes1(0xff), create2Deployer, salt, initCodeHash))
                )
            )
        );
    }
}
