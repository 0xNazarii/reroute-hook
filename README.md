# Reroute Hook [![Github Actions][gha-badge]][gha] ![Coverage][coverage-badge] [![Foundry][foundry-badge]][foundry] [![License: MIT][license-badge]][license]

A Uniswap v4 hook that lets a block builder or searcher point swaps on a pool at a better Uniswap v3 or v4 route for
that block. The swapper is never worse off than trading the pool directly; any extra output is split between the
swapper, the route setter and the pool's LPs.

## How it works

1. **Set a route** (`setRoute`), for one target swap: anyone can store a pool's route of up to 3 hops for one
   exact-input swap (direction, amount and price limit). A hop is either a v4 pool with no hook (given as its `PoolKey`)
   or a v3 hop (given as its output token and fee tier). `setRoute` also quotes this pool for the target swap right away
   (`baselineOut`), so the swap does not have to; the caller pays for the quote. It rejects a target the pool would only
   partly fill (stopping at the price limit or running out of liquidity): a reroute always spends the whole input, so it
   is only compared against a pool that would too. The setter also gives the route a gas budget (at most
   `MAX_ROUTE_GAS`, set at deployment). In practice the builder places `setRoute` right before the swap.
2. **Swap** (`beforeSwap`): only the target swap, in the same block, and only while the pool is unchanged since
   `setRoute`, is rerouted:
   - Run the route and pay the shares in a self-call that reverts unless every hop fills in full, the output beats
     `baselineOut`, and the payouts go through; if anything there fails, the swap goes through the pool instead.
   - If it does: the hook takes the whole input, so the pool itself trades nothing (and stays unchanged). The surplus
     (`routeOut - baselineOut`) is split three ways:
     - `SETTER_SHARE_BPS` is credited to the route's beneficiary as PoolManager ERC-6909 claims on the output currency
       (id = the currency's address; native ETH is id 0). The beneficiary redeems them through the PoolManager, for
       example with v4-periphery's `BURN_6909` and `TAKE` actions;
     - `LP_SHARE_BPS` is donated to the pool's in-range LPs, like swap fees (if no liquidity is in range, a donation
       would revert, so this part goes to the swapper);
     - the swapper gets the route output minus those two shares.
   - Otherwise the swap goes through the pool.
3. **Every other swap** (no route this block, another amount or direction, exact-output) goes through the pool as usual.
   If a route is live, that swap, and any liquidity added or removed, marks the pool changed: the stored quote no longer
   holds, so the target swap then goes through the pool too.

The change marker shares the route's first storage slot, so a swap on a pool with no route this block costs one storage
read, as before. It flips between 1 (unchanged) and 2 (changed) and is never zeroed, and only the first change in the
block writes it.

A v4 hop is a swap inside the PoolManager's flash accounting. A v3 hop takes its input out of the PoolManager, swaps on
v3, and settles its output back in. v3 works in WETH: native ETH is wrapped going into a v3 hop, and WETH coming out is
unwrapped when the next hop or the swap's output is native ETH. Nothing is left in the hook after a swap.

## Guarantees and limits

- A rerouted swapper pays exactly the target input, as the pool would have taken, and gets more than the pool would have
  paid (`baselineOut`). The quote is taken in `setRoute` and used only while nothing has changed the pool since: every
  swap goes through the hook, and the hook also sees liquidity being added and removed. Donations do not change what a
  swap pays, so they do not need tracking.
- A setter cannot make a swap fail through the payout: the setter's share is minted as claims, which never depends on
  the recipient (a contract that rejects ETH, an address the token blacklists), and the route and payouts run in a call
  that falls back to the pool if anything in it fails.
- A bad route costs the swap a bounded amount of gas and cannot make it fail. The route runs with its gas budget as a
  hard cap, and only when the swap has that budget plus `FALLBACK_GAS` (set at deployment) left; otherwise the route is
  skipped. A route that fails or runs out of its budget leaves the swap enough gas to go through the pool. A setter can
  still make a swap that was sent with generous gas pay up to the route's budget for a failed route.
- A route through a token that takes a fee on transfer falls back to the pool: the hook would hold less than the v3 pool
  reported and cannot pass it on. (If only the hook-to-PoolManager leg charged, the route would carry on with what was
  credited.) Nothing is left unsettled either way.
- v4 hops must have no hook. This rules out re-entry through hooks, and also routing into market-maker hooks, whose
  quotes the backtest found to be mostly stale.
- A v3 hop's pool is not taken from the caller: the hook derives its address from the v3 factory, the two tokens and the
  fee (CREATE2), and rejects it if nothing is deployed there. So the hook only hands tokens to pools the factory
  deployed, and only accepts the swap callback from the pool it is swapping on.
- A token along a route can call back into the hook mid-swap; the hook reads the hops, beneficiary and quote before
  running the route, and `setRoute` cannot run then (the PoolManager is already unlocked), so this cannot redirect the
  swap or the payout.
- One route per pool, for one target swap, last write wins. A builder targeting two swaps on the same pool places
  `setRoute, swap, setRoute, swap`. `setRoute` only accepts pools that use this hook, and must be called outside an
  unlocked PoolManager.
- A v3 hop settles its output with `sync`, transfer, `settle`. A custom router that calls `sync` before the swap and
  `settle` after it would lose its pending sync while a route with a v3 hop is live; v4-periphery routers settle in one
  step and are unaffected.
- Exact-input targets only. Exact-output swaps pass through.
- Both shares are set at deployment and together cannot exceed 100% of the surplus.
- Routes are stored packed, two storage slots per hop, so `setRoute` (called by builders every block) and the reroute
  path read and write as little as possible.

## Open questions

- **Incentives**: the setter only earns a share of the surplus, and now also pays for the pool quote; a builder may
  prefer to let the swap hit the pool and backrun it. Whether `SETTER_SHARE_BPS` can beat that depends on pool depth.
- **Baseline manipulation**: the baseline is this pool's price when `setRoute` runs. A setter who first moves this pool
  against the swap inflates the surplus and its share. Candidate fix: take the baseline from the pool's price at the
  first touch in the block.
- **Who may set routes**: permissionless now. Alternatives: `block.coinbase` only (L1 builders), or a bid that goes to
  the swapper/LPs.
- **LP share**: LPs get `LP_SHARE_BPS` of the surplus, but not the swap fee they would have earned had the swap gone
  through the pool. Whether that keeps liquidity in a rerouting pool is untested. A setter can also capture most of the
  LP share by adding a large narrow position just before `setRoute` and removing it after the swap (liquidity added
  before the quote does not end the route). The added depth raises the quote and shrinks the surplus, so this pays only
  in some pools.
- **Gas**: a rerouted swap pays for the route itself (a v3 hop adds a token transfer out of and back into the
  PoolManager); liquidity changes on a hooked pool pay a hook call and one storage read.

## Real mainnet cases

Large Uniswap v4 swaps on Ethereum mainnet that a better route would have improved, replayed through this hook in
[`test/fork/mainnetCases`](test/fork/mainnetCases/mainnetCases.t.sol). Each test forks mainnet right before the real
transaction (every earlier transaction in its block replayed) and:

1. swaps on the original pool and checks it reproduces the real fill;
2. copies that pool's state into a pool with this hook and checks it gives the same fill with no route set;
3. has the builder call `setRoute` for the swap, then swaps again through the hooked pool;
4. charges the swapper the hook's extra gas at the transaction's real gas price, converted into the output token, and
   checks the swapper still comes out ahead.

With the setter taking 40% and the LPs 20% of the surplus, the swapper keeps 40%:

| Tx                                                                                                        | Swap                                | Real swap got   | Through the hook | Hook's extra gas (gas price) | Swapper's net gain after gas | Better route                              |
| --------------------------------------------------------------------------------------------------------- | ----------------------------------- | --------------- | ---------------- | ---------------------------- | ---------------------------- | ----------------------------------------- |
| [0x0f617771…](https://etherscan.io/tx/0x0f617771c83943f0c2757cc8c2b31fa330e34b57d89ee7121b695ddc2650dfa2) | wstETH → WBTC                       | 0.98008298 WBTC | 0.98819837 WBTC  | 45k (58.3 gwei)              | +0.00804005 WBTC (+0.82%)    | v4 WBTC/wstETH 0.23% instead of 0.25%     |
| [0xc749a5a2…](https://etherscan.io/tx/0xc749a5a2fc158f3f49e88c3a38f99572628fc32742667d99e8b1006679a08fd6) | APE → ETH                           | 42.2599 ETH     | 42.5338 ETH      | 69k (0.71 gwei)              | +0.2738 ETH (+0.65%)         | v4 ETH/APE 1% instead of 1.8%             |
| [0x2e15ddfd…](https://etherscan.io/tx/0x2e15ddfd1603c9d644eabeb1546aba2e0c5854afe939a55a1a8563e3907fca32) | USDT → ETH                          | 33.7152 ETH     | 34.0331 ETH      | 619k (15.1 gwei)             | +0.3086 ETH (+0.92%)         | v3 USDT→USDC→WETH                         |
| [0xa573732e…](https://etherscan.io/tx/0xa573732e202a5b6b54c33a21bdf8202c19600fc8845c608637ef7e10c30fe43d) | USDT → USDC, 2 legs, **sandwiched** | 187,341.43 USDC | 187,708.09 USDC  | 327k (0.31 gwei)             | +366.49 USDC (+0.20%)        | v3 USDC/USDT 0.01%, one leg after another |
| [0x5e2ce065…](https://etherscan.io/tx/0x5e2ce06545efe62a265362ba2b57436f6ca97b84d33bfdad76f81d5dd5f5a516) | ETH → USDC                          | 64,230.06 USDC  | 64,451.90 USDC   | 915k (8.67 gwei)             | +210.32 USDC (+0.33%)        | v3 WETH→USDT→USDC                         |

The extra gas is what the swap through the hook costs over the same swap on the original pool, including paying the
setter and the LPs; v3 routes cost more because each v3 hop crosses ticks in a second pool. The beneficiary here has
never been paid before, so each case also creates its claims balance in the PoolManager (~22k); for a builder paid
before, that payout is a ~5k update. The builder pays for the pool quote in `setRoute` (235k–438k gas across these
cases) out of its share. The sandwiched swap traded into a pool that had just been pushed against it in the same block;
a route around that pool avoids the attack.

**Context, so these are not read as typical.** Over 7 days (blocks 26501863–26552255) there were 8,976 v4 swaps of
$50k+. Apparent gains of $378k shrink to $18k (281 swaps, 0.11 bps of $1.72B volume) once self-trading round trips and
stale market-maker hook quotes are removed. Of the top candidates re-checked on a fork, most were dropped because the
same transaction already traded through the better pool. Large swaps are mostly well routed already; the hook's value is
a guarantee for the ones that are not, plus protection when the pool has just been pushed.

## Repository layout

```text
src/
├── RerouteHook.sol           the hook: routes, setRoute, swap and liquidity hooks, v4 hops
├── base/
│   ├── PoolQuoter.sol        quotes the pool by swapping it in a self-call that reverts
│   ├── UniswapV3Hops.sol     v3 hops: pool address check, swap, wrap/unwrap, callback guard
│   └── SurplusSplitter.sol   setter and LP shares, paid out of the route's output
├── libraries/
│   ├── HopLib.sol            packs and reads route hops
│   └── V3PoolAddress.sol     derives a v3 pool's CREATE2 address
├── interfaces/
│   ├── IRerouteHook.sol      the hook's API; extends the interfaces below
│   ├── IPoolQuoter.sol, IUniswapV3Hops.sol, ISurplusSplitter.sol, IRouteErrors.sol
│   └── util/                 minimal Uniswap v3 and WETH interfaces
└── types/Route.sol           Hop, StoredHop, Route and their flags
test/
├── Base.t.sol                users and shared helpers
├── unit/rerouteHook/         one folder per function, each with a .t.sol and a .tree spec
├── fork/
│   ├── Fork.t.sol            mainnet fork base, skipped without ETH_RPC_URL
│   ├── rerouteHook/          v3 routing against real mainnet pools
│   └── mainnetCases/         the table above, replayed through a hooked copy of each pool
└── utils/                    Constants, Types, PoolCloner, SwapRouter
```

## Develop

Needs [Foundry](https://book.getfoundry.sh) and [Bun](https://bun.sh).

```bash
bun install
forge build
bun run test       # unit tests; fork tests are skipped unless ETH_RPC_URL is set
bun run lint       # forge fmt, solhint, prettier
```

Regenerate the coverage badge (`assets/coverage-badge.svg`) with `bun run test:coverage:report`; it needs `lcov` and
includes the v3 fork tests when `ETH_RPC_URL` is set.

The fork tests need a mainnet archive RPC (about 6 minutes):

```bash
ETH_RPC_URL=<archive rpc> bun run test:fork
```

Dependencies: OpenZeppelin `uniswap-hooks` v1.2.1 (brings v4-core and v4-periphery), forge-std.

[coverage-badge]: assets/coverage-badge.svg
[foundry]: https://getfoundry.sh/
[foundry-badge]: https://img.shields.io/badge/Built%20with-Foundry-FFDB1C.svg
[license]: https://opensource.org/licenses/MIT
[license-badge]: https://img.shields.io/badge/License-MIT-blue.svg
[gha]: https://github.com/0xNazarii/reroute-hook/actions/
[gha-badge]: https://github.com/0xNazarii/reroute-hook/actions/workflows/ci.yml/badge.svg
