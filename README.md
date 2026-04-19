# Decentralized Stablecoin (DSC)

A crypto-collateralized, algorithmic stablecoin system built with Foundry. DSC is pegged to the US dollar, backed by wETH and wBTC, and maintains solvency through overcollateralization and open liquidations — no governance token, no admin keys.

The architecture is heavily inspired by MakerDAO's DAI but stripped of governance complexity. If the system is undercollateralized, anyone can liquidate. That's it.

---

## How It Works

DSC maintains its peg through two invariants the protocol enforces at all times:

1. The system is always overcollateralized. Minimum collateralization ratio is 200% — you need $200 worth of collateral to mint $100 DSC.
2. If your health factor drops below 1, your position is liquidatable. Liquidators receive a 10% bonus on the collateral they claim.

Chainlink price feeds (ETH/USD, BTC/USD) provide the collateral valuations. `OracleLib` wraps those feeds and reverts if a price answer is stale (older than 3 hours), which prevents the system from minting against bad data during an oracle outage.

---

## Contracts

**`DecentralizedStableCoin.sol`**  
ERC20 token with mint and burn restricted to the engine. Extends OpenZeppelin's `ERC20Burnable` and `Ownable`. The token itself has no logic beyond access-gated minting.

**`DSCEngine.sol`**  
The core protocol. Handles collateral deposits and withdrawals, DSC minting and burning, health factor checks, and liquidations. Uses a `nonReentrant` modifier on all state-changing functions. Collateral pricing runs through Chainlink with 18-decimal normalization applied to the raw feed answers.

**`OracleLib.sol`**  
A library wrapping `AggregatorV3Interface`. Reverts with `OracleLib__StalePrice` if `updatedAt` is more than `TIMEOUT` seconds in the past. This is the circuit breaker that protects the system from stale feed exploits.

---

## Getting Started

### Prerequisites

- [Foundry](https://getfoundry.sh/) installed
- An RPC URL (Sepolia or mainnet fork)

### Install

```bash
git clone https://github.com/Ari-o12code/decentralised-stablecoin
cd decentralised-stablecoin
forge install
```

### Build

```bash
forge build
```

### Test

```bash
forge test
```

Run with verbosity to see individual test traces:

```bash
forge test -vvv
```

### Fuzz Testing

The test suite includes fuzz tests targeting the core invariant: total collateral value must always exceed total DSC supply. Foundry's fuzzer runs these against random inputs automatically when you run `forge test`.

To increase fuzz runs:

```bash
forge test --fuzz-runs 1000
```

---

## Project Structure

```
src/
├── DecentralizedStableCoin.sol   # DSC ERC20 token
├── DSCEngine.sol                 # Core protocol logic
└── libraries/
    └── OracleLib.sol             # Chainlink staleness guard

script/
└── DeployDSC.s.sol               # Deployment script

test/
├── unit/
│   └── DSCEngineTest.t.sol
└── fuzz/
    └── InvariantTest.t.sol
```

---

## Key Design Decisions

**No governance.** There's no token vote to adjust parameters, no admin function to update price feeds. The collateral types and oracle addresses are set at deployment and that's final.

**Health factor is continuous.** The protocol checks your health factor on every operation that could make you undercollateralized, not just on liquidation attempts. `revertIfHealthFactorIsBroken` runs as a post-check after minting and collateral withdrawal.

**Liquidations are permissionless and incentivized.** Anyone watching the chain can call `liquidate()` on an undercollateralized position. The 10% bonus is the economic incentive for keepers to act quickly, which keeps the system solvent.

**Collateral is limited to wETH and wBTC.** Both have deep liquidity and long-running Chainlink feeds. Expanding to other assets would require new price feed integrations and increases correlated collateral risk.

---

## Acknowledgements

Built through the [Cyfrin Updraft](https://updraft.cyfrin.io/) curriculum. Credit to Patrick Collins for the reference implementation and course structure.

---

## License

MIT