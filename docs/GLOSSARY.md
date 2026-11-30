# Glossary

- **PoolManager:** Uniswap v4 core contract that owns pool state and executes swaps/liquidity changes.
- **PositionManager:** Periphery contract that represents liquidity positions as ERC721 NFTs.
- **Hook:** Contract called by PoolManager at configured points in pool operations.
- **IHooks:** Exact callback interface implemented by a v4 hook.
- **PoolKey:** Identifies a v4 pool using its currencies, fee, tick spacing and hook address.
- **PoolId:** Hash identifying a PoolKey.
- **Tick:** Discrete price boundary used to define concentrated liquidity ranges.
- **Liquidity delta:** Signed change to a position's liquidity. Positive adds; negative removes.
- **Salt:** Extra identifier included in the PoolManager position key. PositionManager uses the NFT token ID.
- **Hook data:** Arbitrary bytes passed through PoolManager to the hook. It is data, not authentication.
- **Execution context:** Short-lived manager-authorized expectation checked against actual callback parameters.
- **Permit2:** Uniswap token approval/transfer system used by PositionManager for ERC20 settlement.
- **Atomicity:** Either every operation in a transaction succeeds, or all state changes revert.
- **CREATE2 hook mining:** Finding a deployment salt that produces an address whose low bits match the hook callbacks enabled.
- **Reentrancy:** A contract being called again before an earlier call has completed, potentially violating assumptions.
