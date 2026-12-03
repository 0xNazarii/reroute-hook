# Builder Reroute Hook

A Uniswap v4 hook that lets whoever builds the block point swaps on a pool at a better v4 route
for that block. The swapper is never worse off than trading the pool directly; any extra output
is split between the swapper and the route setter.

## How it works

1. **Set a route** (`setRoute`): anyone can store a route of up to 3 hookless v4 pools for a
   pool and direction. It is valid only in the block it was set in. In practice the builder, or a
   searcher bundling `[setRoute, userSwap]`, places it before the swap.
2. **Swap** (`beforeSwap`), exact-input only:
   - Quote this pool for the swap (real swap in a self-call that reverts with the result).
   - Run the route in a self-call that reverts unless it fills in full and beats that quote.
   - If it does: the hook takes the whole input, so the pool itself trades nothing. The swapper
     gets the route output minus the setter's share of the surplus. The setter's beneficiary is
     paid `setterShareBps` of `routeOut - baselineOut`.
   - Otherwise the swap goes through the pool unchanged.
3. **No route, a route from an earlier block, the other direction, or exact-output**: the swap goes
   through the pool unchanged.

Everything settles inside the PoolManager's flash accounting, so no tokens leave the PoolManager
except the setter's share.

## Guarantees and limits (MVP)

- Swapper output is at least what this pool would have paid (`baselineOut`), quoted at the same
  state in the same call.
- Routed pools must have no hook. This rules out re-entry, and also rules out routing into
  market-maker hooks, whose quotes the backtest found to be mostly stale.
- v4 pools only. In aggregate v3 adds little over v4 alternatives, but three of the five strongest
  verified cases below need a v3 route.
- Exact-input only. Exact-output swaps pass through.
- One route per pool and direction per block, last write wins.

## Open questions

- **Incentives**: the setter only earns a share of the surplus; a builder may prefer to let the
  swap hit the pool and backrun it. Whether `setterShareBps` can beat that depends on pool depth.
- **Baseline manipulation**: the baseline is this pool's price at swap time. A setter who also
  moves this pool before the swap inflates the surplus and its share. Candidate fix: take the
  baseline from the pool's price at the first touch in the block.
- **Who may set routes**: permissionless now. Alternatives: `block.coinbase` only (L1 builders),
  or a bid that goes to the swapper/LPs.
- **LPs**: rerouted volume pays them nothing. A three-way split (swapper/setter/LP) is possible.
- **Gas**: rerouting costs two extra swaps (the quote and the route) on top of the route itself.

## Real mainnet cases

Large Uniswap v4 swaps on Ethereum mainnet that a better route would have improved. Each was
re-checked on a fork at the exact state the swap saw (every earlier transaction in its block
replayed); the swap's own pool re-quoted there reproduces the actual fill exactly.

| Tx | Pair | Size | Got | Better route gives | Gain | Better route | This hook today |
|---|---|---|---|---|---|---|---|
| [0x0f617771…](https://etherscan.io/tx/0x0f617771c83943f0c2757cc8c2b31fa330e34b57d89ee7121b695ddc2650dfa2) | wstETH → WBTC | $58k | 0.9801 WBTC | 1.0004 WBTC | +207 bps (≈$1,206) | v4 WBTC/wstETH 0.23% instead of 0.25% | yes |
| [0xc749a5a2…](https://etherscan.io/tx/0xc749a5a2fc158f3f49e88c3a38f99572628fc32742667d99e8b1006679a08fd6) | APE → ETH | $70k | 42.26 ETH | 42.72 ETH | +108 bps (≈$758) | v4 ETH/APE 1% instead of 1.8% | yes |
| [0x2e15ddfd…](https://etherscan.io/tx/0x2e15ddfd1603c9d644eabeb1546aba2e0c5854afe939a55a1a8563e3907fca32) | USDT → ETH | $56k | 33.72 ETH | 34.51 ETH | +236 bps (≈$1,320) | v3 USDT→USDC→WETH | needs v3 |
| [0xa573732e…](https://etherscan.io/tx/0xa573732e202a5b6b54c33a21bdf8202c19600fc8845c608637ef7e10c30fe43d) | USDT → USDC, 2 legs, **sandwiched** | $187k | 187,341 USDC | 188,258 USDC | +49 bps (≈$917) | v3 USDC/USDT 0.01%, both legs as one swap | needs v3 |
| [0x5e2ce065…](https://etherscan.io/tx/0x5e2ce06545efe62a265362ba2b57436f6ca97b84d33bfdad76f81d5dd5f5a516) | ETH → USDC | $74k | 64,230 USDC | 64,785 USDC | +86 bps (≈$640) | v3 WETH→USDT→USDC | needs v3 |

Gains are before gas and before the setter's share. The sandwiched swap traded into a pool that had
just been pushed against it in the same block; a route around that pool avoids the attack.

**Context, so these are not read as typical.** Over 7 days (blocks 26501863–26552255) there were
8,976 v4 swaps of $50k+. Apparent gains of $378k shrink to $18k (281 swaps, 0.11 bps of $1.72B
volume) once self-trading round trips and stale market-maker hook quotes are removed. Of the top
candidates re-checked on a fork, most were dropped because the same transaction already traded
through the better pool. Large swaps are mostly well routed already; the hook's value is a
guarantee for the ones that are not, plus protection when the pool has just been pushed. The
strongest remaining cases need v3 routes, which this MVP does not support yet.

Reproduce every row with [`test/fork/MainnetCases.t.sol`](test/fork/MainnetCases.t.sol). Each
test forks mainnet right before the swap's transaction, checks the pool it used reproduces the
actual fill, and checks the better route pays more. It needs an archive RPC (about 5 minutes):

```bash
ETH_RPC_URL=<archive rpc> forge test --match-path test/fork/MainnetCases.t.sol -vv
```

## Develop

```bash
forge build
forge test -vv   # fork tests are skipped unless ETH_RPC_URL is set
```

Dependencies: OpenZeppelin `uniswap-hooks` v1.2.1 (brings v4-core and v4-periphery), forge-std.
