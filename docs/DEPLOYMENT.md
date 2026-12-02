# Deploying and driving VPCL on a testnet

The script `script/Deploy.s.sol` deploys the registry, manager and hook (CREATE2 address mined for the `0x0A00`
flag bits), two demo tokens, initialises a pool that uses the hook, creates a policy for the curator, mints the
first position through `mintAndRegister`, and approves the manager on the NFT. Its logic is tested locally by
`test/DeployScript.t.sol`.

## 1. Setup

~~~bash
cp .env.example .env     # fill PRIVATE_KEY (testnet-only key!); choose the network's POOL_MANAGER / POSITION_MANAGER
source .env
~~~

Uniswap v4 testnet addresses (from the Uniswap v4 deployments page, December 2026):

| Network | Chain id | PoolManager | PositionManager |
|---|---|---|---|
| Unichain Sepolia | 1301 | `0x00b036b58a818b1bc34d502d3fe730db729e62ac` | `0xf969aee60879c54baaed9f3ed26147db216fd664` |
| Base Sepolia | 84532 | `0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408` | `0x4b2c77d209d3405f41a037ec6c77f7f5b8e2ca80` |
| Sepolia | 11155111 | `0xE03A1074c86CFeDd5C142C4F04F1a1536e203543` | `0x429ba70129df741B2Ca2a85BC3A2a3328e5c09b4` |

Permit2 is `0x000000000022D473030F116dDEE9F6B43aC78BA3` on all of them. Always re-check the addresses on the
official Uniswap deployments page before broadcasting.

You need testnet ETH on the chosen network for the deployer key (about 15 transactions).

## 2. Pre-flight checks

~~~bash
export RPC=https://sepolia.unichain.org     # or https://sepolia.base.org
cast chain-id --rpc-url $RPC
cast call $POSITION_MANAGER "poolManager()(address)" --rpc-url $RPC   # must equal $POOL_MANAGER
cast call $POSITION_MANAGER "permit2()(address)" --rpc-url $RPC       # must be the Permit2 address above
forge build --sizes | grep -E "VPCLManager|VPCLHook|PolicyRegistry"   # runtime sizes must be below 24576
~~~

## 3. Simulate, then broadcast

~~~bash
# simulation against the live chain state (no transactions sent)
forge script script/Deploy.s.sol:DeployVPCL --rpc-url $RPC -vvv

# real deployment
forge script script/Deploy.s.sol:DeployVPCL --rpc-url $RPC --broadcast -vvv
~~~

The script prints all addresses, the policy id and the position token id. Copy them into the table below.

## 4. Drive the live system

~~~bash
export MANAGER=0x...      # printed by the deploy script
export POLICY_ID=1

forge script script/Interact.s.sol:Interact --sig "status()" --rpc-url $RPC
forge script script/Interact.s.sol:Interact --sig "fund(uint256)" 500000000000000000 --rpc-url $RPC --broadcast
forge script script/Interact.s.sol:Interact --sig "increase(uint256)" 1000000000000000000 --rpc-url $RPC --broadcast
forge script script/Interact.s.sol:Interact --sig "decrease(uint256)" 500000000000000000 --rpc-url $RPC --broadcast
forge script script/Interact.s.sol:Interact --sig "revoke()" --rpc-url $RPC --broadcast
forge script script/Interact.s.sol:Interact --sig "exit()" --rpc-url $RPC --broadcast
~~~

To show a rejection, call the curator action from a different key (set `CURATOR_PRIVATE_KEY` to a non-curator key)
or exceed the cap; the transaction reverts with the policy error.

## Deployed instance

Unichain Sepolia (chain id 1301), deployed with `script/Deploy.s.sol`:

| Item | Address |
|---|---|
| PolicyRegistry | `0xDC7E158314576C741DF3bE13a46a3FBE0549C5Bd` |
| VPCLManager | `0x6b662ab1C68Bed5349F55d085D00E283da096cEE` |
| VPCLHook (address bits end in `0x0A00`) | `0xf2350cf79aA2827b6E35188E66D1615C256D4A00` |
| DemoToken (token0) | `0x20eB66Dbd3c90ba919a19Cfa2977E10A8d3bb6E3` |
| DemoToken (token1) | `0x8B8696772B678f71EbFa8993233d5A6489b40a83` |
| Provider / owner | `0x0ecF69414a3D0C90A14829D9d9191938169e0FD1` |
| Curator | `0x48eb8f460efc6724DB0DBb76CFe547caecD32157` |
| Policy id / position token id | 1 / 8148 |

Explorer (Uniscan): https://sepolia.uniscan.xyz/address/0xf2350cf79aA2827b6E35188E66D1615C256D4A00
