# Builder Reroute Hook

A Uniswap v4 hook that lets whoever builds the block point swaps on a pool at a better Uniswap v3 or v4 route for that
block. The swapper is never worse off than trading the pool directly; any extra output is split between the swapper, the
route setter and the pool's LPs.

## How it works

1. **Set a route** (`setRoute`): anyone can store a route of up to 3 hops for a pool and direction. A hop is either a v4
   pool with no hook (given as its `PoolKey`) or a v3 hop (given as its output token and fee tier). The route is valid
   only in the block it was set in. In practice the builder, or a searcher bundling `[setRoute, userSwap]`, places it
   before the swap.
2. **Swap** (`beforeSwap`), exact-input only:
   - Quote this pool for the swap (real swap in a self-call that reverts with the result).
   - Run the route in a self-call that reverts unless every hop fills in full and the output beats that quote.
   - If it does: the hook takes the whole input, so the pool itself trades nothing. The surplus
     (`routeOut - baselineOut`) is split three ways:
     - `SETTER_SHARE_BPS` is paid to the route's beneficiary;
     - `LP_SHARE_BPS` is donated to the pool's in-range LPs, like swap fees (if no liquidity is in range, a donation
       would revert, so this part goes to the swapper);
     - the swapper gets the route output minus those two shares.
   - Otherwise the swap goes through the pool unchanged.
3. **No route, a route from an earlier block, the other direction, or exact-output**: the swap goes through the pool
   unchanged.

A v4 hop is a swap inside the PoolManager's flash accounting. A v3 hop takes its input out of the PoolManager, swaps on
v3, and settles its output back in. v3 works in WETH: native ETH is wrapped going into a v3 hop, and WETH coming out is
unwrapped when the next hop or the swap's output is native ETH. Nothing is left in the hook after a swap.

## Guarantees and limits

- Swapper output is at least what this pool would have paid (`baselineOut`), quoted at the same state in the same call.
- v4 hops must have no hook. This rules out re-entry through hooks, and also routing into market-maker hooks, whose
  quotes the backtest found to be mostly stale.
- A v3 hop's pool is not taken from the caller: the hook derives its address from the v3 factory, the two tokens and the
  fee (CREATE2), and rejects it if nothing is deployed there. So the hook only hands tokens to pools the factory
  deployed, and only accepts the swap callback from the pool it is swapping on.
- A token along a route can call back into `setRoute` mid-swap; the hook reads the hops and the beneficiary before
  running the route, so this cannot redirect the swap or the payout.
- Exact-input only. Exact-output swaps pass through.
- One route per pool and direction per block, last write wins.
- Both shares are set at deployment and together cannot exceed 100% of the surplus.
- Routes are stored packed, two storage slots per hop, so `setRoute` (called by builders every block) and the reroute
  path read and write as little as possible.

## Open questions

- **Incentives**: the setter only earns a share of the surplus; a builder may prefer to let the swap hit the pool and
  backrun it. Whether `SETTER_SHARE_BPS` can beat that depends on pool depth.
- **Baseline manipulation**: the baseline is this pool's price at swap time. A setter who also moves this pool before
  the swap inflates the surplus and its share. Candidate fix: take the baseline from the pool's price at the first touch
  in the block.
- **Who may set routes**: permissionless now. Alternatives: `block.coinbase` only (L1 builders), or a bid that goes to
  the swapper/LPs.
- **LP share**: LPs get `LP_SHARE_BPS` of the surplus, but not the swap fee they would have earned had the swap gone
  through the pool. Whether that keeps liquidity in a rerouting pool is untested.
- **Gas**: rerouting costs two extra swaps (the quote and the route) on top of the route itself; a v3 hop adds a token
  transfer out of and back into the PoolManager.

## Real mainnet cases

Large Uniswap v4 swaps on Ethereum mainnet that a better route would have improved. Each was re-checked on a fork at the
exact state the swap saw (every earlier transaction in its block replayed); the swap's own pool re-quoted there
reproduces the actual fill exactly.

| Tx                                                                                                        | Pair                                | Size  | Got          | Better route gives | Gain               | Better route                              |
| --------------------------------------------------------------------------------------------------------- | ----------------------------------- | ----- | ------------ | ------------------ | ------------------ | ----------------------------------------- |
| [0x0f617771…](https://etherscan.io/tx/0x0f617771c83943f0c2757cc8c2b31fa330e34b57d89ee7121b695ddc2650dfa2) | wstETH → WBTC                       | $58k  | 0.9801 WBTC  | 1.0004 WBTC        | +207 bps (≈$1,206) | v4 WBTC/wstETH 0.23% instead of 0.25%     |
| [0xc749a5a2…](https://etherscan.io/tx/0xc749a5a2fc158f3f49e88c3a38f99572628fc32742667d99e8b1006679a08fd6) | APE → ETH                           | $70k  | 42.26 ETH    | 42.72 ETH          | +108 bps (≈$758)   | v4 ETH/APE 1% instead of 1.8%             |
| [0x2e15ddfd…](https://etherscan.io/tx/0x2e15ddfd1603c9d644eabeb1546aba2e0c5854afe939a55a1a8563e3907fca32) | USDT → ETH                          | $56k  | 33.72 ETH    | 34.51 ETH          | +236 bps (≈$1,320) | v3 USDT→USDC→WETH                         |
| [0xa573732e…](https://etherscan.io/tx/0xa573732e202a5b6b54c33a21bdf8202c19600fc8845c608637ef7e10c30fe43d) | USDT → USDC, 2 legs, **sandwiched** | $187k | 187,341 USDC | 188,258 USDC       | +49 bps (≈$917)    | v3 USDC/USDT 0.01%, both legs as one swap |
| [0x5e2ce065…](https://etherscan.io/tx/0x5e2ce06545efe62a265362ba2b57436f6ca97b84d33bfdad76f81d5dd5f5a516) | ETH → USDC                          | $74k  | 64,230 USDC  | 64,785 USDC        | +86 bps (≈$640)    | v3 WETH→USDT→USDC                         |

Gains are before gas and before the setter's share. The sandwiched swap traded into a pool that had just been pushed
against it in the same block; a route around that pool avoids the attack. Every route in the table is one the hook can
take.

**Context, so these are not read as typical.** Over 7 days (blocks 26501863–26552255) there were 8,976 v4 swaps of
$50k+. Apparent gains of $378k shrink to $18k (281 swaps, 0.11 bps of $1.72B volume) once self-trading round trips and
stale market-maker hook quotes are removed. Of the top candidates re-checked on a fork, most were dropped because the
same transaction already traded through the better pool. Large swaps are mostly well routed already; the hook's value is
a guarantee for the ones that are not, plus protection when the pool has just been pushed.

## Repository layout

```text
src/
├── RerouteHook.sol           the hook
├── interfaces/
│   ├── IRerouteHook.sol      events, errors and external API
│   └── util/                 minimal Uniswap v3 and WETH interfaces
└── types/Route.sol           Hop, StoredHop, Route
test/
├── Base.t.sol                users and shared helpers
├── unit/rerouteHook/         one folder per function, each with a .t.sol and a .tree spec
├── fork/
│   ├── Fork.t.sol            mainnet fork base, skipped without ETH_RPC_URL
│   ├── rerouteHook/          v3 routing against real mainnet pools
│   └── mainnetCases/         the table above, replayed right before each transaction
└── utils/                    Constants, Types
```

## Develop

Needs [Foundry](https://book.getfoundry.sh) and [Bun](https://bun.sh).

```bash
bun install
forge build
bun run test       # unit tests; fork tests are skipped unless ETH_RPC_URL is set
bun run lint       # forge fmt, solhint, prettier
```

The fork tests need a mainnet archive RPC (about 6 minutes):

```bash
ETH_RPC_URL=<archive rpc> bun run test:fork
```

Dependencies: OpenZeppelin `uniswap-hooks` v1.2.1 (brings v4-core and v4-periphery), forge-std.
