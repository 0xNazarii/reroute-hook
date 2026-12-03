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
- v4 pools only. The backtest found v3 adds little over v4 alternatives.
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

## Backtest (Ethereum mainnet, 7 days of v4 swaps of $50k+)

See `../v4-reroute-backtest`. Of 8,907 large swaps with a usable alternative, apparent gains of
$378k shrink to about $18k (0.11 bps of $1.72B volume) after removing self-trading round trips and
stale market-maker hook quotes. Large swaps are mostly well routed already; the hook's value is a
guarantee for the cases that are not, rather than a large revenue pool.

## Develop

```bash
forge build
forge test -vv
```

Dependencies: OpenZeppelin `uniswap-hooks` v1.2.1 (brings v4-core and v4-periphery), forge-std.
