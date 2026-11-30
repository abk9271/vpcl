# Primary technical references

The source pins used by this repository are:

- v4-core: `59d3ecf53afa9264a16bba0e38f4c5d2231f80bc`
- v4-periphery: `3779387e5d296f39df543d23524b050f89a62917`

Pinned upstream source files:

- [IHooks.sol](https://github.com/Uniswap/v4-core/blob/59d3ecf53afa9264a16bba0e38f4c5d2231f80bc/src/interfaces/IHooks.sol)
- [Hooks.sol](https://github.com/Uniswap/v4-core/blob/59d3ecf53afa9264a16bba0e38f4c5d2231f80bc/src/libraries/Hooks.sol)
- [PositionManager.sol](https://github.com/Uniswap/v4-periphery/blob/3779387e5d296f39df543d23524b050f89a62917/src/PositionManager.sol)
- [IPositionManager.sol](https://github.com/Uniswap/v4-periphery/blob/3779387e5d296f39df543d23524b050f89a62917/src/interfaces/IPositionManager.sol)
- [Actions.sol](https://github.com/Uniswap/v4-periphery/blob/3779387e5d296f39df543d23524b050f89a62917/src/libraries/Actions.sol)
- [PositionInfoLibrary.sol](https://github.com/Uniswap/v4-periphery/blob/3779387e5d296f39df543d23524b050f89a62917/src/libraries/PositionInfoLibrary.sol)
- [Permit2Forwarder.sol](https://github.com/Uniswap/v4-periphery/blob/3779387e5d296f39df543d23524b050f89a62917/src/base/Permit2Forwarder.sol)
- [IPermit2Forwarder.sol](https://github.com/Uniswap/v4-periphery/blob/3779387e5d296f39df543d23524b050f89a62917/src/interfaces/IPermit2Forwarder.sol)

Additional official documentation:

- [Uniswap v4 PositionManager guide](https://developers.uniswap.org/docs/protocols/v4/guides/position-manager)
- [Increase liquidity](https://developers.uniswap.org/docs/protocols/v4/guides/managing-liquidity/increase-liquidity)
- [Hook deployment and CREATE2 address mining](https://developers.uniswap.org/docs/protocols/v4/guides/hooks/hook-deployment)
- [Uniswap v4 deployments](https://developers.uniswap.org/docs/protocols/v4/deployments)

The exact pinned source, not a moving `main` branch, is authoritative for callback signatures, action encodings, PositionManager locker behavior and Permit2 settlement semantics.
