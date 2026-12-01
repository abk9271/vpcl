// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import { PosmTestSetup } from "@uniswap/v4-periphery/test/shared/PosmTestSetup.sol";
import { PositionConfig } from "@uniswap/v4-periphery/test/shared/PositionConfig.sol";
import { Hooks } from "@uniswap/v4-core/src/libraries/Hooks.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId, PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { IERC20 } from "forge-std/interfaces/IERC20.sol";

import { ERC20 } from "solmate/src/tokens/ERC20.sol";

import { PolicyRegistry } from "../src/PolicyRegistry.sol";
import { VPCLManager } from "../src/VPCLManager.sol";
import { VPCLHook } from "../src/VPCLHook.sol";
import { IVPCLExecutionGate } from "../src/interfaces/IVPCLExecutionGate.sol";

import { PositionManager } from "@uniswap/v4-periphery/src/PositionManager.sol";
import { IPositionManager } from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import { IPositionDescriptor } from "@uniswap/v4-periphery/src/interfaces/IPositionDescriptor.sol";
import { IAllowanceTransfer } from "permit2/src/interfaces/IAllowanceTransfer.sol";

import { ModifyLiquidityParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";

interface IERC721Min {
    function approve(address to, uint256 tokenId) external;
    function ownerOf(uint256 tokenId) external view returns (address);
    function transferFrom(address from, address to, uint256 tokenId) external;
}

interface IRefund {
    function refundUnusedFunds(uint256 policyId) external;
}

// Takes a 1% fee on transferFrom, so the receiver gets less than "amount".
contract FeeToken is ERC20 {
    constructor() ERC20("F", "F", 18) { }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) allowance[from][msg.sender] = allowed - amount;
        balanceOf[from] -= amount;
        uint256 fee = amount / 100;
        balanceOf[to] += amount - fee;
        totalSupply -= fee;
        return true;
    }
}

// Claims failure (returns false) without moving anything.
contract FalseToken is ERC20 {
    constructor() ERC20("X", "X", 18) { }

    function transferFrom(address, address, uint256) public pure override returns (bool) {
        return false;
    }
}

// Tries to re-enter the manager in the middle of transferFrom and records what happened.
contract ReentrantToken is ERC20 {
    address public target;
    uint256 public pid;
    bytes public lastRevert;

    constructor() ERC20("R", "R", 18) { }

    function arm(address t, uint256 p) external {
        target = t;
        pid = p;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (target != address(0)) {
            try IRefund(target).refundUnusedFunds(pid) { }
            catch (bytes memory r) {
                lastRevert = r;
            }
        }
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) allowance[from][msg.sender] = allowed - amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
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
        config = PositionConfig({ poolKey: key, tickLower: LOWER, tickUpper: UPPER });

        // 5. Provider gets tokens and lets the manager pull them
        IERC20(Currency.unwrap(currency0)).transfer(PROVIDER, 1_000 ether);
        IERC20(Currency.unwrap(currency1)).transfer(PROVIDER, 1_000 ether);
        vm.startPrank(PROVIDER);
        IERC20(Currency.unwrap(currency0)).approve(address(vpclManager), type(uint256).max);
        IERC20(Currency.unwrap(currency1)).approve(address(vpclManager), type(uint256).max);

        // 6. Provider creates the policy
        policyId = vpclManager.createPolicy(
            CURATOR,
            PoolId.unwrap(key.toId()),
            -600,
            600,
            10e18,
            5,
            uint64(block.timestamp + 1 days)
        );
        vm.stopPrank();
    }

    /// TEST-ONLY workaround: act as the manager to open a hook context for the first mint.
    function _mintRegisteredPosition() internal {
        tokenId = lpm.nextTokenId();
        vm.prank(address(vpclManager));
        vpclHook.beginExecution(
            policyId,
            PoolId.unwrap(key.toId()),
            LOWER,
            UPPER,
            bytes32(tokenId),
            int256(INITIAL_LIQ),
            1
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
            policyId,
            int256(INITIAL_LIQ),
            type(uint128).max,
            type(uint128).max,
            block.timestamp + 1 hours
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
            policyId,
            int256(INITIAL_LIQ),
            type(uint128).max,
            type(uint128).max,
            block.timestamp + 1 hours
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
        return ModifyLiquidityParams({
            tickLower: lo, tickUpper: hi, liquidityDelta: delta, salt: salt
        });
    }

    // Opens a legitimate "increase by INITIAL_LIQ" context, as the manager would.
    function _openIncreaseContext() internal {
        vm.prank(address(vpclManager));
        vpclHook.beginExecution(
            policyId,
            PoolId.unwrap(key.toId()),
            LOWER,
            UPPER,
            bytes32(tokenId),
            int256(INITIAL_LIQ),
            1
        );
    }

    // Only the PoolManager may call the callbacks; only the VPCL manager may open contexts.
    function test_hookCallerRestrictions() public {
        _mintRegisteredPosition();

        vm.expectRevert(VPCLHook.NotVPCLManager.selector);
        vpclHook.beginExecution(
            policyId,
            PoolId.unwrap(key.toId()),
            LOWER,
            UPPER,
            bytes32(tokenId),
            int256(INITIAL_LIQ),
            1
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
        ModifyLiquidityParams memory p =
            _params(LOWER, UPPER, int256(INITIAL_LIQ), bytes32(tokenId));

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
            policyId,
            int256(INITIAL_LIQ),
            type(uint128).max,
            type(uint128).max,
            block.timestamp + 1 hours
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
            policyId,
            int256(INITIAL_LIQ),
            type(uint128).max,
            type(uint128).max,
            block.timestamp + 1 hours
        );
    }

    // After an increase, the funds the manager did not spend go back to the provider.
    function test_unspentFundsAreRefundedToProvider() public {
        _registerAndFund(); // provider funded 1 ether of each token into the manager
        uint256 provBefore0 = IERC20(Currency.unwrap(currency0)).balanceOf(PROVIDER);

        vm.prank(CURATOR);
        vpclManager.executeLiquidityChange(
            policyId,
            int256(INITIAL_LIQ),
            type(uint128).max,
            type(uint128).max,
            block.timestamp + 1 hours
        );

        assertEq(IERC20(Currency.unwrap(currency0)).balanceOf(address(vpclManager)), 0);
        assertEq(IERC20(Currency.unwrap(currency1)).balanceOf(address(vpclManager)), 0);
        assertGt(IERC20(Currency.unwrap(currency0)).balanceOf(PROVIDER), provBefore0);
    }

    //----------------------------------------------------------

    // ---------- helpers ----------
    function _policy(bytes32 poolId, int24 lo, int24 hi, uint128 cap)
        internal
        returns (uint256 id)
    {
        vm.prank(PROVIDER);
        id = vpclManager.createPolicy(
            CURATOR, poolId, lo, hi, cap, 5, uint64(block.timestamp + 1 days)
        );
    }

    function _approveManager() internal {
        vm.prank(PROVIDER);
        IERC721Min(address(lpm)).approve(address(vpclManager), tokenId);
    }

    function _hookAt(uint160 tag, address mgr, address reg, address posm)
        internal
        returns (IVPCLExecutionGate)
    {
        address a = address(
            uint160(Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG)
                ^ (tag << 144)
        );
        deployCodeTo("VPCLHook.sol:VPCLHook", abi.encode(address(manager), reg, mgr, posm), a);
        return IVPCLExecutionGate(a);
    }

    function _t(uint16 x) internal pure returns (int24) {
        return int24(int32(uint32(x)) - 32768);
    }

    // ---------- registration rejections ----------
    function test_registerRejectsNonProvider() public {
        _mintRegisteredPosition();
        _approveManager();
        vm.expectRevert(VPCLManager.NotPolicyProvider.selector);
        vm.prank(address(0xBAD));
        vpclManager.registerPosition(policyId, tokenId);
    }

    function test_registerRejectsWrongOwner() public {
        _mintRegisteredPosition();
        address other = address(0xD00D);
        vm.prank(other);
        uint256 id = vpclManager.createPolicy(
            CURATOR,
            PoolId.unwrap(key.toId()),
            -600,
            600,
            10e18,
            5,
            uint64(block.timestamp + 1 days)
        );
        vm.expectRevert(VPCLManager.PositionOwnerMismatch.selector);
        vm.prank(other);
        vpclManager.registerPosition(id, tokenId); // NFT belongs to PROVIDER, not "other"
    }

    function test_registerRejectsMissingTokenApproval() public {
        _mintRegisteredPosition(); // note: no approve
        vm.expectRevert(VPCLManager.PositionNotApproved.selector);
        vm.prank(PROVIDER);
        vpclManager.registerPosition(policyId, tokenId);
    }

    function test_registerRejectsWrongPool() public {
        _mintRegisteredPosition();
        _approveManager();
        uint256 id = _policy(bytes32(uint256(123)), -600, 600, 10e18);
        vm.expectRevert(VPCLManager.PositionPolicyMismatch.selector);
        vm.prank(PROVIDER);
        vpclManager.registerPosition(id, tokenId);
    }

    function test_registerRejectsDisallowedTicks() public {
        _mintRegisteredPosition();
        _approveManager();
        uint256 id = _policy(PoolId.unwrap(key.toId()), -60, 60, 10e18); // position is -120..120
        vm.expectRevert(VPCLManager.PositionPolicyMismatch.selector);
        vm.prank(PROVIDER);
        vpclManager.registerPosition(id, tokenId);
    }

    function test_registerRejectsZeroLiquidity() public {
        _mintRegisteredPosition();
        _approveManager();
        vm.mockCall(
            address(lpm),
            abi.encodeWithSelector(lpm.getPositionLiquidity.selector, tokenId),
            abi.encode(uint128(0))
        );
        vm.expectRevert(VPCLManager.InvalidLiquidityDelta.selector);
        vm.prank(PROVIDER);
        vpclManager.registerPosition(policyId, tokenId);
    }

    function test_registerRejectsLiquidityAboveCap() public {
        _mintRegisteredPosition(); // minted 1e18
        _approveManager();
        uint256 id = _policy(PoolId.unwrap(key.toId()), -600, 600, 5e17); // cap below 1e18
        vm.expectRevert(VPCLManager.LiquidityLimitExceeded.selector);
        vm.prank(PROVIDER);
        vpclManager.registerPosition(id, tokenId);
    }

    function test_registerRejectsSecondRegistration() public {
        _registerAndFund();
        vm.expectRevert(VPCLManager.AlreadyRegistered.selector);
        vm.prank(PROVIDER);
        vpclManager.registerPosition(policyId, tokenId);
    }

    // ---------- setHook wiring ----------
    function test_setHookRejectsMismatchedWiring() public {
        VPCLManager m2 = new VPCLManager(registry, address(lpm));

        IVPCLExecutionGate h1 =
            _hookAt(0x5555, address(vpclManager), address(registry), address(lpm));
        vm.expectRevert(VPCLManager.HookConfigurationMismatch.selector);
        m2.setHook(h1); // hook points at a different manager

        IVPCLExecutionGate h2 =
            _hookAt(0x6666, address(m2), address(new PolicyRegistry()), address(lpm));
        vm.expectRevert(VPCLManager.HookConfigurationMismatch.selector);
        m2.setHook(h2); // different registry

        IVPCLExecutionGate h3 = _hookAt(0x7777, address(m2), address(registry), address(0xBEEF));
        vm.expectRevert(VPCLManager.HookConfigurationMismatch.selector);
        m2.setHook(h3); // different PositionManager

        IVPCLExecutionGate good = _hookAt(0x8888, address(m2), address(registry), address(lpm));
        m2.setHook(good);
        vm.expectRevert(VPCLManager.HookAlreadySet.selector);
        m2.setHook(good); // cannot be replaced

        VPCLManager m3 = new VPCLManager(registry, address(lpm));
        vm.expectRevert(VPCLManager.NotDeployer.selector);
        vm.prank(address(0xBAD));
        m3.setHook(good); // only the deployer may wire it
    }

    // ---------- rollback and settlement ----------
    function test_failedExecutionRollsBackEverything() public {
        _registerAndFund();
        address t0 = Currency.unwrap(currency0);
        uint128 liq = lpm.getPositionLiquidity(tokenId);
        uint256 mgrBal0 = IERC20(t0).balanceOf(address(vpclManager));

        // max-in limits of 1 wei make PositionManager's slippage check fail mid-flow
        vm.expectRevert();
        vm.prank(CURATOR);
        vpclManager.executeLiquidityChange(
            policyId, int256(INITIAL_LIQ), 1, 1, block.timestamp + 1 hours
        );

        assertEq(lpm.getPositionLiquidity(tokenId), liq);
        assertEq(uint256(registry.getPolicy(policyId).nonce), 0);
        assertEq(uint256(registry.getPolicy(policyId).operationsUsed), 0);
        assertFalse(vpclHook.activeContext().active);
        assertEq(IERC20(t0).balanceOf(address(vpclManager)), mgrBal0); // provider funds not lost
    }

    function test_permit2AllowanceTracksBalanceAndResets() public {
        _registerAndFund();
        address t0 = Currency.unwrap(currency0);
        (uint160 amt,,) = permit2.allowance(address(vpclManager), t0, address(lpm));
        assertEq(uint256(amt), 1 ether); // exactly what the manager holds

        vm.prank(CURATOR);
        vpclManager.executeLiquidityChange(
            policyId,
            int256(INITIAL_LIQ),
            type(uint128).max,
            type(uint128).max,
            block.timestamp + 1 hours
        );
        (amt,,) = permit2.allowance(address(vpclManager), t0, address(lpm));
        assertEq(uint256(amt), 0); // reset after refund
    }

    // ---------- malicious tokens ----------
    function test_feeOnTransferTokenRejected() public {
        _registerAndFund();
        address t0 = Currency.unwrap(currency0);
        vm.etch(t0, address(new FeeToken()).code);
        vm.expectRevert(VPCLManager.TokenTransferFailed.selector);
        vm.prank(PROVIDER);
        vpclManager.fundPosition(policyId, 1 ether, 0);
    }

    function test_tokenReturningFalseRejected() public {
        _registerAndFund();
        address t0 = Currency.unwrap(currency0);
        vm.etch(t0, address(new FalseToken()).code);
        vm.expectRevert(VPCLManager.TokenTransferFailed.selector);
        vm.prank(PROVIDER);
        vpclManager.fundPosition(policyId, 1 ether, 0);
    }

    function test_reentrancyDuringFundingBlocked() public {
        _registerAndFund();
        address t0 = Currency.unwrap(currency0);
        vm.etch(t0, address(new ReentrantToken()).code);
        ReentrantToken(t0).arm(address(vpclManager), policyId);
        vm.prank(PROVIDER);
        vpclManager.fundPosition(policyId, 1 ether, 0);
        assertEq(
            ReentrantToken(t0).lastRevert(), abi.encodeWithSelector(VPCLManager.Reentrancy.selector)
        );
    }

    // ---------- fuzz ----------
    function testFuzz_tickRangeAllowedMatchesBounds(
        uint16 loRaw,
        uint16 hiRaw,
        uint16 aRaw,
        uint16 bRaw
    ) public {
        int24 lo = _t(loRaw);
        int24 hi = _t(hiRaw);
        int24 a = _t(aRaw);
        int24 b = _t(bRaw);
        vm.assume(lo < hi);
        vm.prank(PROVIDER);
        uint256 id = vpclManager.createPolicy(
            CURATOR, bytes32(uint256(1)), lo, hi, 1, 1, uint64(block.timestamp + 1 days)
        );
        assertEq(registry.isTickRangeAllowed(id, a, b), (a < b && a >= lo && b <= hi));
    }

    function testFuzz_operationLimit(uint8 raw) public {
        uint32 ops = uint32(raw % 10) + 1;
        vm.prank(PROVIDER);
        uint256 id = vpclManager.createPolicy(
            CURATOR, bytes32(uint256(1)), -600, 600, 1, ops, uint64(block.timestamp + 1 days)
        );
        for (uint32 i = 0; i < ops; i++) {
            assertTrue(registry.isPolicyActive(id));
            vm.prank(address(vpclManager));
            registry.consumeOperation(id);
        }
        assertFalse(registry.isPolicyActive(id));
        vm.expectRevert(PolicyRegistry.OperationLimitReached.selector);
        vm.prank(address(vpclManager));
        registry.consumeOperation(id);
    }

    function testFuzz_expiryBoundary(uint256 raw) public {
        uint64 exp = uint64(block.timestamp + 1 days);
        vm.prank(PROVIDER);
        uint256 id = vpclManager.createPolicy(CURATOR, bytes32(uint256(1)), -600, 600, 1, 1, exp);
        vm.warp(block.timestamp + bound(raw, 0, 1 days - 1));
        assertTrue(registry.isPolicyActive(id));
        vm.warp(uint256(exp) + 1);
        assertFalse(registry.isPolicyActive(id));
    }

    function testFuzz_increaseRespectsCap(uint256 raw) public {
        _registerAndFund();
        uint256 delta = bound(raw, 1, 20e18);
        bool ok = INITIAL_LIQ + delta <= 10e18; // cap is 10e18
        if (!ok) vm.expectRevert(VPCLManager.LiquidityLimitExceeded.selector);
        vm.prank(CURATOR);
        vpclManager.executeLiquidityChange(
            policyId, int256(delta), type(uint128).max, type(uint128).max, block.timestamp + 1 hours
        );
        if (ok) assertEq(uint256(lpm.getPositionLiquidity(tokenId)), INITIAL_LIQ + delta);
    }

    function testFuzz_decreaseCannotExceedCurrentLiquidity(uint256 raw) public {
        _registerAndFund();
        uint256 delta = bound(raw, 1, 3e18);
        bool ok = delta <= INITIAL_LIQ;
        if (!ok) vm.expectRevert(VPCLManager.LiquidityLimitExceeded.selector);
        vm.prank(CURATOR);
        vpclManager.executeLiquidityChange(
            policyId, -int256(delta), 0, 0, block.timestamp + 1 hours
        );
        if (ok) assertEq(uint256(lpm.getPositionLiquidity(tokenId)), INITIAL_LIQ - delta);
    }

    // ---------- invariant-style random sequence ----------
    /// forge-config: default.fuzz.runs = 64
    function testFuzz_randomSequenceKeepsInvariants(uint256 seed) public {
        _registerAndFund();
        for (uint256 i = 0; i < 12; i++) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            uint256 action = r % 5;
            uint256 amt = ((r >> 8) % 3e18) + 1;
            if (action == 0) {
                vm.prank(CURATOR);
                try vpclManager.executeLiquidityChange(
                    policyId,
                    int256(amt),
                    type(uint128).max,
                    type(uint128).max,
                    block.timestamp + 1 hours
                ) { }
                    catch { }
            } else if (action == 1) {
                vm.prank(CURATOR);
                try vpclManager.executeLiquidityChange(
                    policyId, -int256(amt), 0, 0, block.timestamp + 1 hours
                ) { }
                    catch { }
            } else if (action == 2) {
                vm.warp(block.timestamp + ((r >> 16) % 6 hours));
            } else if (action == 3) {
                vm.prank(PROVIDER);
                try vpclManager.fundPosition(policyId, 1 ether, 1 ether) { } catch { }
            } else {
                vm.prank(PROVIDER);
                try vpclManager.refundUnusedFunds(policyId) { } catch { }
            }
            // Invariants after EVERY step
            assertLe(uint256(lpm.getPositionLiquidity(tokenId)), 10e18); // never above the policy cap
            assertLe(uint256(registry.getPolicy(policyId).operationsUsed), 5); // never above the op limit
            assertFalse(vpclHook.activeContext().active); // no context left open
        }
        // The owner can always leave, whatever the curator did
        if (lpm.getPositionLiquidity(tokenId) > 0) {
            vm.prank(PROVIDER);
            vpclManager.ownerExit(policyId, 0, 0, block.timestamp + 1 hours);
            assertEq(uint256(lpm.getPositionLiquidity(tokenId)), 0);
        }
    }

    function _mintViaManager() internal returns (uint256 id) {
        vm.prank(PROVIDER);
        id = vpclManager.mintAndRegister(
            policyId,
            key,
            LOWER,
            UPPER,
            uint128(INITIAL_LIQ),
            1 ether,
            1 ether,
            block.timestamp + 1 hours
        );
        tokenId = id;
    }

    // The whole product flow with NO test-only workaround.
    function test_fullFlowWithoutWorkaround() public {
        address t0 = Currency.unwrap(currency0);
        uint256 id = _mintViaManager();

        assertEq(IERC721Min(address(lpm)).ownerOf(id), PROVIDER);
        assertEq(uint256(lpm.getPositionLiquidity(id)), INITIAL_LIQ);
        assertEq(vpclManager.getRegisteredPosition(policyId).tokenId, id);
        assertEq(IERC20(t0).balanceOf(address(vpclManager)), 0); // leftovers refunded
        assertFalse(vpclHook.activeContext().active);

        vm.startPrank(PROVIDER);
        IERC721Min(address(lpm)).approve(address(vpclManager), id);
        vpclManager.fundPosition(policyId, 1 ether, 1 ether);
        vm.stopPrank();

        vm.prank(CURATOR);
        vpclManager.executeLiquidityChange(
            policyId,
            int256(INITIAL_LIQ),
            type(uint128).max,
            type(uint128).max,
            block.timestamp + 1 hours
        );
        assertEq(uint256(lpm.getPositionLiquidity(id)), 2 * INITIAL_LIQ);

        vm.prank(PROVIDER);
        vpclManager.ownerExit(policyId, 0, 0, block.timestamp + 1 hours);
        assertEq(uint256(lpm.getPositionLiquidity(id)), 0);
    }

    function test_mintAndRegisterRejectsNonProvider() public {
        vm.expectRevert(VPCLManager.NotPolicyProvider.selector);
        vm.prank(address(0xBAD));
        vpclManager.mintAndRegister(
            policyId,
            key,
            LOWER,
            UPPER,
            uint128(INITIAL_LIQ),
            1 ether,
            1 ether,
            block.timestamp + 1 hours
        );
    }

    function test_mintAndRegisterRejectsSecondMint() public {
        _mintViaManager();
        vm.expectRevert(VPCLManager.AlreadyRegistered.selector);
        vm.prank(PROVIDER);
        vpclManager.mintAndRegister(
            policyId,
            key,
            LOWER,
            UPPER,
            uint128(INITIAL_LIQ),
            1 ether,
            1 ether,
            block.timestamp + 1 hours
        );
    }

    function test_mintAndRegisterRejectsWrongPoolOrHook() public {
        PoolKey memory k2 = key;
        k2.fee = 500; // different pool id
        vm.expectRevert(VPCLManager.PositionPolicyMismatch.selector);
        vm.prank(PROVIDER);
        vpclManager.mintAndRegister(
            policyId,
            k2,
            LOWER,
            UPPER,
            uint128(INITIAL_LIQ),
            1 ether,
            1 ether,
            block.timestamp + 1 hours
        );

        PoolKey memory k3 = key;
        k3.hooks = IHooks(address(0)); // not our hook
        vm.expectRevert(VPCLManager.PositionPolicyMismatch.selector);
        vm.prank(PROVIDER);
        vpclManager.mintAndRegister(
            policyId,
            k3,
            LOWER,
            UPPER,
            uint128(INITIAL_LIQ),
            1 ether,
            1 ether,
            block.timestamp + 1 hours
        );
    }

    function test_mintAndRegisterRejectsBadTicksAndLiquidity() public {
        vm.expectRevert(VPCLManager.PositionPolicyMismatch.selector);
        vm.prank(PROVIDER);
        vpclManager.mintAndRegister(
            policyId,
            key,
            -1200,
            1200,
            uint128(INITIAL_LIQ),
            1 ether,
            1 ether,
            block.timestamp + 1 hours
        ); // outside policy range -600..600

        vm.expectRevert(VPCLManager.InvalidLiquidityDelta.selector);
        vm.prank(PROVIDER);
        vpclManager.mintAndRegister(
            policyId, key, LOWER, UPPER, 0, 1 ether, 1 ether, block.timestamp + 1 hours
        );

        vm.expectRevert(VPCLManager.LiquidityLimitExceeded.selector);
        vm.prank(PROVIDER);
        vpclManager.mintAndRegister(
            policyId, key, LOWER, UPPER, uint128(11e18), 1 ether, 1 ether, block.timestamp + 1 hours
        ); // cap is 10e18
    }

    function test_mintAndRegisterRejectsInactivePolicy() public {
        vm.prank(PROVIDER);
        vpclManager.revokePolicy(policyId);
        vm.expectRevert(VPCLManager.PolicyInactive.selector);
        vm.prank(PROVIDER);
        vpclManager.mintAndRegister(
            policyId,
            key,
            LOWER,
            UPPER,
            uint128(INITIAL_LIQ),
            1 ether,
            1 ether,
            block.timestamp + 1 hours
        );
    }

    // If Uniswap's slippage check fails mid-mint, nothing is registered and no tokens are lost.
    function test_mintAndRegisterFailureRollsBack() public {
        address t0 = Currency.unwrap(currency0);
        uint256 bal0 = IERC20(t0).balanceOf(PROVIDER);
        vm.expectRevert();
        vm.prank(PROVIDER);
        vpclManager.mintAndRegister(
            policyId, key, LOWER, UPPER, uint128(INITIAL_LIQ), 1, 1, block.timestamp + 1 hours
        );
        assertFalse(vpclManager.hasRegisteredPosition());
        assertEq(IERC20(t0).balanceOf(PROVIDER), bal0);
        assertFalse(vpclHook.activeContext().active);
    }
}
