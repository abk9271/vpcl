// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PosmTestSetup} from "@uniswap/v4-periphery/test/shared/PosmTestSetup.sol";
import {PositionConfig} from "@uniswap/v4-periphery/test/shared/PositionConfig.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";

import {PolicyRegistry} from "../src/PolicyRegistry.sol";
import {VPCLManager} from "../src/VPCLManager.sol";
import {VPCLHook} from "../src/VPCLHook.sol";
import {IVPCLExecutionGate} from "../src/interfaces/IVPCLExecutionGate.sol";

import {PositionManager} from "@uniswap/v4-periphery/src/PositionManager.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {IPositionDescriptor} from "@uniswap/v4-periphery/src/interfaces/IPositionDescriptor.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";

import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

interface IERC721Min {
    function approve(address to, uint256 tokenId) external;
    function ownerOf(uint256 tokenId) external view returns (address);
    function transferFrom(address from, address to, uint256 tokenId) external;
}

contract VPCLIntegrationTest is PosmTestSetup {
    using PoolIdLibrary for PoolKey;

    address constant PROVIDER = address(0xA11CE);
    address constant CURATOR = address(0xB0B);
    int24 constant LOWER = -120; // multiples of tickSpacing (60)
    int24 constant UPPER = 120;
    uint256 constant INITIAL_LIQ = 1e18;

    PolicyRegistry registry;
    VPCLManager vpclManager;
    VPCLHook vpclHook;
    PositionConfig config;
    uint256 policyId;
    uint256 tokenId;

    function setUp() public {
        // 1. Real Uniswap v4 PoolManager, two tokens, real PositionManager + Permit2
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();
        // Deploy Permit2, WETH and PositionManager directly (avoids Uniswap's artifact-based helper)
        permit2 = IAllowanceTransfer(deployPermit2());
        _WETH9 = deployWETH();
        lpm = IPositionManager(
            address(
                new PositionManager(
                    manager, permit2, 100_000, IPositionDescriptor(address(0)), _WETH9
                )
            )
        );
        approvePosm();

        // 2. VPCL contracts, wired in the README order
        registry = new PolicyRegistry();
        vpclManager = new VPCLManager(registry, address(lpm));
        registry.setManager(address(vpclManager));

        // 3. Hook placed at an address whose low 14 bits are exactly 0x0A00
        address vpclHookAddr = address(
            uint160(Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG)
                ^ (uint160(0x4444) << 144)
        );
        deployCodeTo(
            "VPCLHook.sol:VPCLHook",
            abi.encode(address(manager), address(registry), address(vpclManager), address(lpm)),
            vpclHookAddr
        );
        vpclHook = VPCLHook(vpclHookAddr);
        vpclManager.setHook(IVPCLExecutionGate(vpclHookAddr));

        // 4. Pool whose key points at our hook
        key = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: 3000,
            tickSpacing: 60,
            hooks: IHooks(vpclHookAddr)
        });
        manager.initialize(key, SQRT_PRICE_1_1);
        config = PositionConfig({poolKey: key, tickLower: LOWER, tickUpper: UPPER});

        // 5. Provider gets tokens and lets the manager pull them
        IERC20(Currency.unwrap(currency0)).transfer(PROVIDER, 1_000 ether);
        IERC20(Currency.unwrap(currency1)).transfer(PROVIDER, 1_000 ether);
        vm.startPrank(PROVIDER);
        IERC20(Currency.unwrap(currency0)).approve(address(vpclManager), type(uint256).max);
        IERC20(Currency.unwrap(currency1)).approve(address(vpclManager), type(uint256).max);

        // 6. Provider creates the policy
        policyId = vpclManager.createPolicy(
            CURATOR, PoolId.unwrap(key.toId()), -600, 600, 10e18, 5, uint64(block.timestamp + 1 days)
        );
        vm.stopPrank();
    }

    /// TEST-ONLY workaround: act as the manager to open a hook context for the first mint.
    function _mintRegisteredPosition() internal {
        tokenId = lpm.nextTokenId();
        vm.prank(address(vpclManager));
        vpclHook.beginExecution(
            policyId, PoolId.unwrap(key.toId()), LOWER, UPPER, bytes32(tokenId), int256(INITIAL_LIQ), 1
        );
        mint(config, INITIAL_LIQ, PROVIDER, ZERO_BYTES);
        vm.prank(address(vpclManager));
        vpclHook.endExecution();
    }

    // Test 1: documents the design gap. A plain mint into the hooked pool is rejected.
    function test_directMintIsBlockedByHook() public {
        vm.expectRevert();
        mint(config, INITIAL_LIQ, PROVIDER, ZERO_BYTES);
    }

    // Test 2: the core assumption. A real PositionManager increase reaches the hook
    // (sender == PositionManager, salt == tokenId) and the whole flow settles.
    function test_curatorIncreaseReachesHookAndSettles() public {
        _mintRegisteredPosition();
        assertEq(IERC721Min(address(lpm)).ownerOf(tokenId), PROVIDER);

        vm.startPrank(PROVIDER);
        IERC721Min(address(lpm)).approve(address(vpclManager), tokenId);
        vpclManager.registerPosition(policyId, tokenId);
        vpclManager.fundPosition(policyId, 1 ether, 1 ether);
        vm.stopPrank();

        uint128 liqBefore = lpm.getPositionLiquidity(tokenId);

        vm.prank(CURATOR);
        vpclManager.executeLiquidityChange(
            policyId, int256(INITIAL_LIQ), type(uint128).max, type(uint128).max, block.timestamp + 1 hours
        );

        assertEq(lpm.getPositionLiquidity(tokenId), liqBefore + uint128(INITIAL_LIQ));
        assertEq(registry.getPolicy(policyId).operationsUsed, 1);
        assertEq(registry.getPolicy(policyId).nonce, 1);
        assertFalse(vpclHook.activeContext().active); // context closed
    }

    function _registerAndFund() internal {
        _mintRegisteredPosition();
        vm.startPrank(PROVIDER);
        IERC721Min(address(lpm)).approve(address(vpclManager), tokenId);
        vpclManager.registerPosition(policyId, tokenId);
        vpclManager.fundPosition(policyId, 1 ether, 1 ether);
        vm.stopPrank();
    }

        // The curator can also decrease; proceeds go to the provider, not the curator.
    function test_curatorDecreaseSendsProceedsToProvider() public {
        _registerAndFund();
        uint256 bal0Before = IERC20(Currency.unwrap(currency0)).balanceOf(PROVIDER);
        uint128 liqBefore = lpm.getPositionLiquidity(tokenId);

        vm.prank(CURATOR);
        vpclManager.executeLiquidityChange(
            policyId, -int256(INITIAL_LIQ / 2), 0, 0, block.timestamp + 1 hours
        );

        assertEq(lpm.getPositionLiquidity(tokenId), liqBefore - uint128(INITIAL_LIQ / 2));
        assertGt(IERC20(Currency.unwrap(currency0)).balanceOf(PROVIDER), bal0Before);
    }

    // Anyone other than the policy's curator is rejected.
    function test_nonCuratorCannotExecute() public {
        _registerAndFund();
        vm.expectRevert(VPCLManager.NotCurator.selector);
        vm.prank(address(0xBAD));
        vpclManager.executeLiquidityChange(
            policyId, int256(INITIAL_LIQ), type(uint128).max, type(uint128).max, block.timestamp + 1 hours
        );
    }

    // The policy's liquidity cap (10e18) cannot be exceeded: 1e18 existing + 10e18 > 10e18.
    function test_cannotExceedLiquidityCap() public {
        _registerAndFund();
        vm.expectRevert(VPCLManager.LiquidityLimitExceeded.selector);
        vm.prank(CURATOR);
        vpclManager.executeLiquidityChange(
            policyId, int256(10e18), type(uint128).max, type(uint128).max, block.timestamp + 1 hours
        );
    }

    // Revoked policy blocks the curator, but the owner can still fully exit.
    function test_ownerCanExitAfterRevocation() public {
        _registerAndFund();
        vm.prank(PROVIDER);
        vpclManager.revokePolicy(policyId);

        vm.expectRevert(VPCLManager.PolicyInactive.selector);
        vm.prank(CURATOR);
        vpclManager.executeLiquidityChange(
            policyId, -int256(INITIAL_LIQ / 2), 0, 0, block.timestamp + 1 hours
        );

        uint256 bal0Before = IERC20(Currency.unwrap(currency0)).balanceOf(PROVIDER);
        vm.prank(PROVIDER);
        vpclManager.ownerExit(policyId, 0, 0, block.timestamp + 1 hours);

        assertEq(lpm.getPositionLiquidity(tokenId), 0);
        assertGt(IERC20(Currency.unwrap(currency0)).balanceOf(PROVIDER), bal0Before);
    }

    function _params(int24 lo, int24 hi, int256 delta, bytes32 salt)
        internal
        pure
        returns (ModifyLiquidityParams memory)
    {
        return ModifyLiquidityParams({tickLower: lo, tickUpper: hi, liquidityDelta: delta, salt: salt});
    }

    // Opens a legitimate "increase by INITIAL_LIQ" context, as the manager would.
    function _openIncreaseContext() internal {
        vm.prank(address(vpclManager));
        vpclHook.beginExecution(
            policyId, PoolId.unwrap(key.toId()), LOWER, UPPER, bytes32(tokenId), int256(INITIAL_LIQ), 1
        );
    }

    // Only the PoolManager may call the callbacks; only the VPCL manager may open contexts.
    function test_hookCallerRestrictions() public {
        _mintRegisteredPosition();

        vm.expectRevert(VPCLHook.NotVPCLManager.selector);
        vpclHook.beginExecution(
            policyId, PoolId.unwrap(key.toId()), LOWER, UPPER, bytes32(tokenId), int256(INITIAL_LIQ), 1
        );

        _openIncreaseContext();
        vm.expectRevert(VPCLHook.NotPoolManager.selector);
        vpclHook.beforeAddLiquidity(
            address(lpm), key, _params(LOWER, UPPER, int256(INITIAL_LIQ), bytes32(tokenId)), ""
        );
    }

    // Any single wrong field in the callback must be rejected, and must leave the context intact.
    function test_hookRejectsAnyMismatch() public {
        _mintRegisteredPosition();
        _openIncreaseContext();

        // wrong callback sender (not the PositionManager)
        vm.expectRevert(VPCLHook.OperationMismatch.selector);
        vm.prank(address(manager));
        vpclHook.beforeAddLiquidity(
            address(0xBAD), key, _params(LOWER, UPPER, int256(INITIAL_LIQ), bytes32(tokenId)), ""
        );

        // wrong salt (a different NFT)
        vm.expectRevert(VPCLHook.OperationMismatch.selector);
        vm.prank(address(manager));
        vpclHook.beforeAddLiquidity(
            address(lpm), key, _params(LOWER, UPPER, int256(INITIAL_LIQ), bytes32(tokenId + 1)), ""
        );

        // wrong tick range
        vm.expectRevert(VPCLHook.OperationMismatch.selector);
        vm.prank(address(manager));
        vpclHook.beforeAddLiquidity(
            address(lpm), key, _params(-60, UPPER, int256(INITIAL_LIQ), bytes32(tokenId)), ""
        );

        // wrong liquidity delta
        vm.expectRevert(VPCLHook.OperationMismatch.selector);
        vm.prank(address(manager));
        vpclHook.beforeAddLiquidity(
            address(lpm), key, _params(LOWER, UPPER, int256(INITIAL_LIQ) + 1, bytes32(tokenId)), ""
        );

        // wrong direction: an add context must not accept a remove callback
        vm.expectRevert(VPCLHook.OperationMismatch.selector);
        vm.prank(address(manager));
        vpclHook.beforeRemoveLiquidity(
            address(lpm), key, _params(LOWER, UPPER, int256(INITIAL_LIQ), bytes32(tokenId)), ""
        );
    }

    // A correct callback consumes the context once; a replay must fail.
    function test_contextCannotBeConsumedTwice() public {
        _mintRegisteredPosition();
        _openIncreaseContext();
        ModifyLiquidityParams memory p = _params(LOWER, UPPER, int256(INITIAL_LIQ), bytes32(tokenId));

        vm.prank(address(manager));
        bytes4 sel = vpclHook.beforeAddLiquidity(address(lpm), key, p, "");
        assertEq(sel, IHooks.beforeAddLiquidity.selector);

        vm.expectRevert(VPCLHook.NoActiveContext.selector);
        vm.prank(address(manager));
        vpclHook.beforeAddLiquidity(address(lpm), key, p, "");
    }

    // If the expected callback never happened, the manager cannot close the context.
    function test_endExecutionRevertsIfCallbackDidNotHappen() public {
        _mintRegisteredPosition();
        _openIncreaseContext();
        vm.expectRevert(VPCLHook.ContextNotConsumed.selector);
        vm.prank(address(vpclManager));
        vpclHook.endExecution();
    }

        // After expiry the curator is blocked (Policy.expiresAt = now + 1 day).
    function test_expiredPolicyBlocksCurator() public {
        _registerAndFund();
        vm.warp(block.timestamp + 2 days);
        vm.expectRevert(VPCLManager.PolicyInactive.selector);
        vm.prank(CURATOR);
        vpclManager.executeLiquidityChange(
            policyId, int256(INITIAL_LIQ), type(uint128).max, type(uint128).max, block.timestamp + 1 hours
        );
    }

    // ...but the owner can still withdraw everything after expiry.
    function test_ownerCanExitAfterExpiry() public {
        _registerAndFund();
        vm.warp(block.timestamp + 2 days);
        uint256 bal0Before = IERC20(Currency.unwrap(currency0)).balanceOf(PROVIDER);

        vm.prank(PROVIDER);
        vpclManager.ownerExit(policyId, 0, 0, block.timestamp + 1 hours);

        assertEq(lpm.getPositionLiquidity(tokenId), 0);
        assertGt(IERC20(Currency.unwrap(currency0)).balanceOf(PROVIDER), bal0Before);
    }

    // Exit rights follow the NFT. After a transfer: the old provider is rejected, the new owner
    // (with a fresh approval) exits and receives the proceeds, the policy ends, the curator is dead.
    function test_exitAfterNftTransferPaysNewOwnerAndRevokesPolicy() public {
        _registerAndFund();
        address newOwner = address(0xC0FFEE);

        vm.prank(PROVIDER);
        IERC721Min(address(lpm)).transferFrom(PROVIDER, newOwner, tokenId);

        vm.expectRevert(VPCLManager.PositionOwnerMismatch.selector);
        vm.prank(PROVIDER);
        vpclManager.ownerExit(policyId, 0, 0, block.timestamp + 1 hours);

        uint256 newOwnerBefore = IERC20(Currency.unwrap(currency0)).balanceOf(newOwner);
        vm.startPrank(newOwner);
        IERC721Min(address(lpm)).approve(address(vpclManager), tokenId);
        vpclManager.ownerExit(policyId, 0, 0, block.timestamp + 1 hours);
        vm.stopPrank();

        assertEq(lpm.getPositionLiquidity(tokenId), 0);
        assertGt(IERC20(Currency.unwrap(currency0)).balanceOf(newOwner), newOwnerBefore);
        assertFalse(registry.isPolicyActive(policyId));

        vm.expectRevert(VPCLManager.PolicyInactive.selector);
        vm.prank(CURATOR);
        vpclManager.executeLiquidityChange(
            policyId, int256(INITIAL_LIQ), type(uint128).max, type(uint128).max, block.timestamp + 1 hours
        );
    }

    // After an increase, the funds the manager did not spend go back to the provider.
    function test_unspentFundsAreRefundedToProvider() public {
        _registerAndFund(); // provider funded 1 ether of each token into the manager
        uint256 provBefore0 = IERC20(Currency.unwrap(currency0)).balanceOf(PROVIDER);

        vm.prank(CURATOR);
        vpclManager.executeLiquidityChange(
            policyId, int256(INITIAL_LIQ), type(uint128).max, type(uint128).max, block.timestamp + 1 hours
        );

        assertEq(IERC20(Currency.unwrap(currency0)).balanceOf(address(vpclManager)), 0);
        assertEq(IERC20(Currency.unwrap(currency1)).balanceOf(address(vpclManager)), 0);
        assertGt(IERC20(Currency.unwrap(currency0)).balanceOf(PROVIDER), provBefore0);
    }
}