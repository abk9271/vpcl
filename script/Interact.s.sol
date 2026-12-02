// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import { Script, console2 } from "forge-std/Script.sol";
import { PolicyRegistry } from "../src/PolicyRegistry.sol";
import { VPCLManager } from "../src/VPCLManager.sol";

/// @notice Small helpers to drive a deployed VPCL system from the command line (see docs/DEPLOYMENT.md).
/// Required env: MANAGER, POLICY_ID, PRIVATE_KEY (provider/owner). Optional: CURATOR_PRIVATE_KEY.
contract Interact is Script {
    function _mgr() internal view returns (VPCLManager) {
        return VPCLManager(vm.envAddress("MANAGER"));
    }

    function _pid() internal view returns (uint256) {
        return vm.envUint("POLICY_ID");
    }

    function _curatorKey() internal view returns (uint256) {
        return vm.envOr("CURATOR_PRIVATE_KEY", vm.envUint("PRIVATE_KEY"));
    }

    /// @notice Provider moves `amount` of each token into the manager so the curator can increase liquidity.
    function fund(uint256 amount) external {
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        _mgr().fundPosition(_pid(), amount, amount);
        vm.stopBroadcast();
    }

    /// @notice Curator increases liquidity by `liquidity`.
    function increase(uint256 liquidity) external {
        vm.startBroadcast(_curatorKey());
        _mgr()
            .executeLiquidityChange(
                _pid(),
                int256(liquidity),
                type(uint128).max,
                type(uint128).max,
                block.timestamp + 1 hours
            );
        vm.stopBroadcast();
    }

    /// @notice Curator decreases liquidity by `liquidity`; proceeds go to the provider.
    function decrease(uint256 liquidity) external {
        vm.startBroadcast(_curatorKey());
        _mgr().executeLiquidityChange(_pid(), -int256(liquidity), 0, 0, block.timestamp + 1 hours);
        vm.stopBroadcast();
    }

    /// @notice Provider revokes the policy (the curator is blocked, the owner can still exit).
    function revoke() external {
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        _mgr().revokePolicy(_pid());
        vm.stopBroadcast();
    }

    /// @notice Current NFT owner withdraws the whole position.
    function exit() external {
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        _mgr().ownerExit(_pid(), 0, 0, block.timestamp + 1 hours);
        vm.stopBroadcast();
    }

    function status() external view {
        VPCLManager m = _mgr();
        uint256 pid = _pid();
        PolicyRegistry r = m.registry();
        PolicyRegistry.Policy memory p = r.getPolicy(pid);
        uint256 tokenId = m.getRegisteredPosition(pid).tokenId;
        console2.log("provider          :", p.provider);
        console2.log("curator           :", p.curator);
        console2.log("policy active     :", r.isPolicyActive(pid));
        console2.log("operations used   :", uint256(p.operationsUsed));
        console2.log("max liquidity     :", uint256(p.maxLiquidityPerPosition));
        console2.log("position tokenId  :", tokenId);
        console2.log(
            "position liquidity:", uint256(m.positionManager().getPositionLiquidity(tokenId))
        );
    }
}
