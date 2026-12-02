// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import { Script, console2 } from "forge-std/Script.sol";
import { Hooks } from "@uniswap/v4-core/src/libraries/Hooks.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId, PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";

import { PolicyRegistry } from "../src/PolicyRegistry.sol";
import { VPCLManager } from "../src/VPCLManager.sol";
import { VPCLHook } from "../src/VPCLHook.sol";
import { IVPCLExecutionGate } from "../src/interfaces/IVPCLExecutionGate.sol";
import { IVPCLPolicyRegistry } from "../src/interfaces/IVPCLPolicyRegistry.sol";
import { HookMiner } from "../src/libraries/HookMiner.sol";
import { DemoToken } from "./mocks/DemoToken.sol";

interface IERC721Approve {
    function approve(address to, uint256 tokenId) external;
}

/// @notice Deploys and wires the whole VPCL system against an existing Uniswap v4 deployment,
///         creates a demo pool + policy, and mints the first registered position.
/// @dev `deployAll` is separate from `run` so the same logic is exercised by test/DeployScript.t.sol.
contract DeployVPCL is Script {
    using PoolIdLibrary for PoolKey;

    /// @dev Foundry routes CREATE2 through this deterministic deployer when broadcasting.
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    uint160 internal constant SQRT_PRICE_1_1 = 79228162514264337593543950336;

    struct Config {
        address poolManager;
        address positionManager;
        address create2Deployer; // address that performs the CREATE2 for the hook
        address self; // msg.sender of the calls below (the broadcaster; the script itself in tests)
        address curator;
        uint128 liquidity; // liquidity minted into the first position
    }

    struct Deployment {
        PolicyRegistry registry;
        VPCLManager manager;
        VPCLHook hook;
        DemoToken token0;
        DemoToken token1;
        PoolKey key;
        uint256 policyId;
        uint256 tokenId;
    }

    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address self = vm.addr(pk);
        Config memory c = Config({
            poolManager: vm.envAddress("POOL_MANAGER"),
            positionManager: vm.envAddress("POSITION_MANAGER"),
            create2Deployer: CREATE2_DEPLOYER,
            self: self,
            curator: vm.envOr("CURATOR", self),
            liquidity: 1e18
        });

        vm.startBroadcast(pk);
        Deployment memory d = deployAll(c);
        vm.stopBroadcast();

        console2.log("=== VPCL deployment ===");
        console2.log("chainid         :", block.chainid);
        console2.log("provider/owner  :", self);
        console2.log("curator         :", c.curator);
        console2.log("PolicyRegistry  :", address(d.registry));
        console2.log("VPCLManager     :", address(d.manager));
        console2.log("VPCLHook        :", address(d.hook));
        console2.log("token0          :", address(d.token0));
        console2.log("token1          :", address(d.token1));
        console2.log("policyId        :", d.policyId);
        console2.log("position tokenId:", d.tokenId);
    }

    function deployAll(Config memory c) public returns (Deployment memory d) {
        // 1. Registry and manager (the hook needs both addresses before it can be mined).
        d.registry = new PolicyRegistry();
        d.manager = new VPCLManager(d.registry, c.positionManager);
        d.registry.setManager(address(d.manager));

        // 2. Mine a CREATE2 salt so the hook address has exactly the 0x0A00 permission bits
        //    (beforeAddLiquidity | beforeRemoveLiquidity), then deploy and wire it.
        uint160 flags =
            uint160(Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG);
        bytes memory args =
            abi.encode(c.poolManager, address(d.registry), address(d.manager), c.positionManager);
        (address hookAddr, bytes32 salt) =
            HookMiner.find(c.create2Deployer, flags, type(VPCLHook).creationCode, args);
        d.hook = new VPCLHook{ salt: salt }(
            IPoolManager(c.poolManager),
            IVPCLPolicyRegistry(address(d.registry)),
            address(d.manager),
            c.positionManager
        );
        require(address(d.hook) == hookAddr, "hook address mismatch");
        d.manager.setHook(IVPCLExecutionGate(address(d.hook)));

        // 3. Two demo tokens, sorted so currency0 < currency1.
        DemoToken a = new DemoToken("VPCL Demo A", "VDA");
        DemoToken b = new DemoToken("VPCL Demo B", "VDB");
        if (address(a) < address(b)) {
            d.token0 = a;
            d.token1 = b;
        } else {
            d.token0 = b;
            d.token1 = a;
        }
        d.token0.mint(c.self, 1_000_000 ether);
        d.token1.mint(c.self, 1_000_000 ether);

        // 4. Pool that uses the hook, at price 1:1.
        d.key = PoolKey({
            currency0: Currency.wrap(address(d.token0)),
            currency1: Currency.wrap(address(d.token1)),
            fee: 3000,
            tickSpacing: 60,
            hooks: IHooks(address(d.hook))
        });
        IPoolManager(c.poolManager).initialize(d.key, SQRT_PRICE_1_1);

        // 5. Policy for the curator: ticks -600..600, 10e18 max liquidity, 20 operations, 30 days.
        d.policyId = d.manager
            .createPolicy(
                c.curator,
                PoolId.unwrap(d.key.toId()),
                -600,
                600,
                10e18,
                20,
                uint64(block.timestamp + 30 days)
            );

        // 6. Provider mints and registers the first position through the manager, then approves
        //    the manager on the NFT (needed for curator operations and for owner exit).
        d.token0.approve(address(d.manager), type(uint256).max);
        d.token1.approve(address(d.manager), type(uint256).max);
        d.tokenId = d.manager
            .mintAndRegister(
                d.policyId,
                d.key,
                -120,
                120,
                c.liquidity,
                1 ether,
                1 ether,
                block.timestamp + 1 hours
            );
        IERC721Approve(c.positionManager).approve(address(d.manager), d.tokenId);
    }
}
