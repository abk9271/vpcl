// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import { PolicyRegistry } from "../src/PolicyRegistry.sol";

interface Vm {
    function warp(uint256 timestamp) external;
    function prank(address caller) external;
    function expectRevert(bytes4 revertSelector) external;
}

contract PolicyRegistryTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    PolicyRegistry private registry;
    address private constant PROVIDER = address(0xA11CE);
    address private constant CURATOR = address(0xB0B);
    address private constant MANAGER = address(0xCAFE);
    bytes32 private constant POOL_ID = keccak256("VPCL_TEST_POOL");

    function setUp() public {
        registry = new PolicyRegistry();
        registry.setManager(MANAGER);
    }

    function _create() private returns (uint256) {
        vm.prank(PROVIDER);
        return registry.createPolicy(
            CURATOR, POOL_ID, -1200, 1200, 1_000_000, 10, uint64(block.timestamp + 1 days)
        );
    }

    function testProviderCanCreatePolicy() public {
        uint256 id = _create();
        PolicyRegistry.Policy memory policy = registry.getPolicy(id);
        require(policy.provider == PROVIDER, "provider mismatch");
        require(policy.curator == CURATOR, "curator mismatch");
        require(policy.poolId == POOL_ID, "pool mismatch");
        require(policy.exists, "policy missing");
    }

    function testProviderCanRevoke() public {
        uint256 id = _create();
        vm.prank(PROVIDER);
        registry.revokePolicy(id);
        require(!registry.isPolicyActive(id), "revocation not applied");
    }

    function testExpiredPolicyIsInactive() public {
        uint256 id = _create();
        vm.warp(block.timestamp + 1 days);
        require(!registry.isPolicyActive(id), "expired policy active");
    }

    function testTickBoundsAreInclusiveAndConstrained() public {
        uint256 id = _create();
        require(registry.isTickRangeAllowed(id, -1200, 1200), "inclusive bounds rejected");
        require(!registry.isTickRangeAllowed(id, -1201, 1200), "lower overflow accepted");
        require(!registry.isTickRangeAllowed(id, -1200, 1201), "upper overflow accepted");
        require(!registry.isTickRangeAllowed(id, 100, 100), "zero-width range accepted");
    }

    function testOnlyManagerConsumesOperation() public {
        uint256 id = _create();
        vm.prank(MANAGER);
        uint64 nonce = registry.consumeOperation(id);
        require(nonce == 1, "nonce not incremented");
        PolicyRegistry.Policy memory policy = registry.getPolicy(id);
        require(policy.operationsUsed == 1, "operation count not incremented");
    }

    function testOperationLimitMakesPolicyInactive() public {
        vm.prank(PROVIDER);
        uint256 id = registry.createPolicy(
            CURATOR, POOL_ID, -100, 100, 1, 1, uint64(block.timestamp + 1 days)
        );
        vm.prank(MANAGER);
        registry.consumeOperation(id);
        require(!registry.isPolicyActive(id), "operation-limited policy active");
    }

    function testRejectsZeroCurator() public {
        vm.expectRevert(PolicyRegistry.ZeroAddress.selector);
        vm.prank(PROVIDER);
        registry.createPolicy(
            address(0), POOL_ID, -100, 100, 1, 1, uint64(block.timestamp + 1 days)
        );
    }

    function testRejectsZeroPoolId() public {
        vm.expectRevert(PolicyRegistry.ZeroAddress.selector);
        vm.prank(PROVIDER);
        registry.createPolicy(
            CURATOR, bytes32(0), -100, 100, 1, 1, uint64(block.timestamp + 1 days)
        );
    }

    function testRejectsInvalidTickBounds() public {
        vm.expectRevert(PolicyRegistry.InvalidPolicyBounds.selector);
        vm.prank(PROVIDER);
        registry.createPolicy(CURATOR, POOL_ID, 100, 100, 1, 1, uint64(block.timestamp + 1 days));
    }

    function testRejectsZeroLiquidityCap() public {
        vm.expectRevert(PolicyRegistry.InvalidPolicyBounds.selector);
        vm.prank(PROVIDER);
        registry.createPolicy(CURATOR, POOL_ID, -100, 100, 0, 1, uint64(block.timestamp + 1 days));
    }

    function testRejectsZeroOperationLimit() public {
        vm.expectRevert(PolicyRegistry.InvalidOperationLimit.selector);
        vm.prank(PROVIDER);
        registry.createPolicy(CURATOR, POOL_ID, -100, 100, 1, 0, uint64(block.timestamp + 1 days));
    }

    function testRejectsExpiredAtCreation() public {
        vm.expectRevert(PolicyRegistry.InvalidExpiry.selector);
        vm.prank(PROVIDER);
        registry.createPolicy(CURATOR, POOL_ID, -100, 100, 1, 1, uint64(block.timestamp));
    }

    function testOnlyManagerCanCreatePolicyForProvider() public {
        vm.expectRevert(PolicyRegistry.NotManager.selector);
        registry.createPolicyFor(
            PROVIDER, CURATOR, POOL_ID, -100, 100, 1, 1, uint64(block.timestamp + 1 days)
        );
    }

    function testManagerCanCreatePolicyForProvider() public {
        vm.prank(MANAGER);
        uint256 id = registry.createPolicyFor(
            PROVIDER, CURATOR, POOL_ID, -100, 100, 1, 1, uint64(block.timestamp + 1 days)
        );
        require(registry.getPolicy(id).provider == PROVIDER, "provider identity lost");
    }

    function testOnlyProviderCanRevoke() public {
        uint256 id = _create();
        vm.expectRevert(PolicyRegistry.NotProvider.selector);
        vm.prank(CURATOR);
        registry.revokePolicy(id);
    }

    function testOnlyManagerCanUseRevokeWrapper() public {
        uint256 id = _create();
        vm.expectRevert(PolicyRegistry.NotManager.selector);
        registry.revokePolicyFor(id, PROVIDER);
    }

    function testManagerCannotRevokeForWrongProvider() public {
        uint256 id = _create();
        vm.expectRevert(PolicyRegistry.NotProvider.selector);
        vm.prank(MANAGER);
        registry.revokePolicyFor(id, CURATOR);
    }

    function testNonceAndOperationCountIncrementExactlyOnce() public {
        uint256 id = _create();
        vm.prank(MANAGER);
        require(registry.consumeOperation(id) == 1, "first nonce incorrect");
        vm.prank(MANAGER);
        require(registry.consumeOperation(id) == 2, "second nonce incorrect");
        PolicyRegistry.Policy memory policy = registry.getPolicy(id);
        require(policy.nonce == 2, "nonce mismatch");
        require(policy.operationsUsed == 2, "operation count mismatch");
    }

    function testOperationQuotaCannotBeExceeded() public {
        vm.prank(PROVIDER);
        uint256 id = registry.createPolicy(
            CURATOR, POOL_ID, -100, 100, 1, 1, uint64(block.timestamp + 1 days)
        );
        vm.prank(MANAGER);
        registry.consumeOperation(id);
        vm.expectRevert(PolicyRegistry.OperationLimitReached.selector);
        vm.prank(MANAGER);
        registry.consumeOperation(id);
    }

    function testUnknownPolicyReverts() public {
        vm.expectRevert(PolicyRegistry.UnknownPolicy.selector);
        registry.getPolicy(999);
    }

    function testManagerCanOnlyBeSetOnce() public {
        vm.expectRevert(PolicyRegistry.ManagerAlreadySet.selector);
        registry.setManager(address(0x1234));
    }
}
