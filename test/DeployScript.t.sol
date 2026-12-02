// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import { PosmTestSetup } from "@uniswap/v4-periphery/test/shared/PosmTestSetup.sol";
import { PositionManager } from "@uniswap/v4-periphery/src/PositionManager.sol";
import { IPositionManager } from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import { IPositionDescriptor } from "@uniswap/v4-periphery/src/interfaces/IPositionDescriptor.sol";
import { IAllowanceTransfer } from "permit2/src/interfaces/IAllowanceTransfer.sol";

import { DeployVPCL } from "../script/Deploy.s.sol";

interface IERC721Owner {
    function ownerOf(uint256 tokenId) external view returns (address);
}

/// @notice Runs the deployment script's logic against a local Uniswap v4 stack, then drives the
///         same actions that script/Interact.s.sol performs on a live network.
contract DeployScriptTest is PosmTestSetup {
    address constant CURATOR = address(0xB0B);

    function setUp() public {
        deployFreshManagerAndRouters();
        permit2 = IAllowanceTransfer(deployPermit2());
        _WETH9 = deployWETH();
        lpm = IPositionManager(
            address(
                new PositionManager(
                    manager, permit2, 100_000, IPositionDescriptor(address(0)), _WETH9
                )
            )
        );
    }

    function _deploy() internal returns (DeployVPCL script, DeployVPCL.Deployment memory d) {
        script = new DeployVPCL();
        d = script.deployAll(
            DeployVPCL.Config({
                poolManager: address(manager),
                positionManager: address(lpm),
                create2Deployer: address(script),
                self: address(script),
                curator: CURATOR,
                liquidity: 1e18
            })
        );
    }

    function test_deployAllWiresSystemAndMintsPosition() public {
        (DeployVPCL script, DeployVPCL.Deployment memory d) = _deploy();
        assertEq(uint256(uint160(address(d.hook)) & 0x3FFF), uint256(0x0A00));
        assertEq(IERC721Owner(address(lpm)).ownerOf(d.tokenId), address(script));
        assertEq(uint256(lpm.getPositionLiquidity(d.tokenId)), 1e18);
        assertEq(d.manager.getRegisteredPosition(d.policyId).tokenId, d.tokenId);
        assertTrue(d.registry.isPolicyActive(d.policyId));
    }

    function test_deployedSystemSupportsFundIncreaseAndExit() public {
        (DeployVPCL script, DeployVPCL.Deployment memory d) = _deploy();

        vm.prank(address(script));
        d.manager.fundPosition(d.policyId, 1 ether, 1 ether);

        vm.prank(CURATOR);
        d.manager
            .executeLiquidityChange(
                d.policyId,
                int256(1e18),
                type(uint128).max,
                type(uint128).max,
                block.timestamp + 1 hours
            );
        assertEq(uint256(lpm.getPositionLiquidity(d.tokenId)), 2e18);

        vm.prank(address(script));
        d.manager.ownerExit(d.policyId, 0, 0, block.timestamp + 1 hours);
        assertEq(uint256(lpm.getPositionLiquidity(d.tokenId)), 0);
    }
}
