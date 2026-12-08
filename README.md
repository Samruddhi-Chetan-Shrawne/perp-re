# Perp-Re

Parametric drawdown insurance for depositors in Hyperliquid vaults. A depositor insures an amount held in a vault (HLP or another vault) for one 28-day period. If the vault's NAV falls more than 10% from its peak during the period, the contract pays the fall beyond 10%, up to 15% of the insured amount, with no claims process. Underwriters fund a single shared pool that earns 90% of every premium and backs every policy's maximum payout in full.

Built as a FINTECH 564 (Duke) final project. Everything here runs locally: the contracts are deployed to a local anvil chain, not to a public network.

## How it works

| Term | Value |
|---|---|
| Coverage layer | Pays on drawdowns from 10% (attachment) to 25% (limit), so the maximum payout is 15% of the insured amount |
| Policy period | 28 days, starting at purchase |
| Premium | Priced per vault from its NAV history, with a 3% per year floor; vaults that would cost more than 25% per year are declined |
| Fees | 10% of each premium to the protocol, 90% to the underwriting pool |
| Capital | One pool. Each policy's maximum payout is reserved when it is written, so every policy is fully backed |
| NAV source | Flow-adjusted (Modified Dietz) index from the Hyperliquid `vaultDetails` API |

Pricing method, vault universe, backtest and findings are in [pricing/README.md](pricing/README.md). In short: in a backtest over HLP and five depositable vaults, the 10-25% layer ran a 50% loss ratio. Elsewhere is declined because its empirical premium exceeds the 25% cap.

## Repository layout

| Path | Contents |
|---|---|
| `contracts/` | Foundry project: `InsuranceVault.sol` (pool, policies, settlement), `MockNavOracle.sol`, `MockUSDC.sol`, tests, and `script/Deploy.s.sol` for local deployment |
| `pricing/` | Python data fetchers (`src/`), cached NAV data (`data/`) and analysis notebooks 01-07 (`notebooks/`; 02 and 03 are deprecated) |
| `web/` | Next.js app (wagmi, viem, RainbowKit, shadcn/ui): dashboard, buy cover, underwrite, my policies, admin |

## Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation) (`forge`, `cast`, `anvil`)
- Node.js 20 or later
- Python 3.12 (only for the pricing notebooks)
- A browser wallet such as MetaMask

Clone with submodules (OpenZeppelin is a git submodule):

```bash
git clone --recurse-submodules https://github.com/Samruddhi-Chetan-Shrawne/perp-re.git
cd perp-re
```

## Run the demo locally

Use three terminals, from the repository root.

**1. Start a local chain**

```bash
anvil
```

anvil keeps no state between runs, so repeat step 2 after every restart.

**2. Build and deploy the contracts**

```bash
cd contracts
forge build
forge script script/Deploy.s.sol --rpc-url anvil --broadcast
```

The web app uses ABI copies committed in `web/lib/abi/`; after changing a contract, refresh them with `npm run abis` in `web/`. The script deploys the contracts, mints test USDC to the deployer (10M) and to the demo policyholder Carol (1M), and seeds the oracle with about one month of daily NAV for HLP, PF1, Growi HF and Elsewhere. It ends by printing `NEXT_PUBLIC_...` lines.

**3. Start the web app**

```bash
cd web
npm install
# first run only: paste the NEXT_PUBLIC_... lines printed in step 2 into web/.env.local
npm run dev
```

Open http://localhost:3000. On a fresh anvil the deployed addresses are always the same, so `web/.env.local` only needs to be written once.

**4. Connect a wallet**

In MetaMask, add a network with RPC URL `http://127.0.0.1:8545` and chain ID `31337`, then import these anvil test accounts:

| Account | Private key | Role |
|---|---|---|
| anvil #0 | `0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80` | Deployer: oracle admin, sees the Admin page |
| anvil #2 | `0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a` | Carol, the demo policyholder |

These keys are public anvil defaults. Never use them on a real network.

### Demo walkthrough

1. As the deployer, open **Underwrite** and deposit USDC into the pool. Policies cannot be written until the pool can back them.
2. As Carol, open **Buy cover**, pick HLP, enter an amount and buy a policy.
3. As the deployer, open **Admin** and press **Simulate crash**. This posts 14 daily HLP NAV values falling to 0.82, one transaction each.
4. Still in **Admin**, press **Advance 28 days** so the policy period ends.
5. As Carol, open **My policies** and press **Settle**. The dialog shows the drawdown and the USDC paid out.

## Tests

```bash
cd contracts
forge test
```

25 tests, including fuzz tests and an invariant test of the pool's capital accounting.

## Pricing analysis

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r pricing/requirements.txt
jupyter notebook pricing/notebooks
```

The NAV data in `pricing/data/` is committed, so the notebooks run without fetching. To refresh it, run `python pricing/src/fetch_vaults_long.py` and `python pricing/src/fetch_vaults_daily.py`. After changing the daily data, run `python pricing/src/export_oracle_seed.py` and redeploy (step 2) to update the demo oracle.

## Limitations

This is an MVP:

- **Mock oracle.** The NAV oracle is a mock that the deployer writes to by hand. Production needs NAV posted by a keeper or read from a HyperEVM precompile.
- **Pricing is not enforced on-chain.** Premiums are computed off-chain. The contract only checks that a premium lies between 3% and 25% per year; production needs signed quotes that the contract verifies.
- **Thin data.** Every vault's price rests on fewer than 20 independent triggering windows, and the daily data covers about one month.
- **Single layer only.** Deeper layers would need scenario-based pricing, which is not built here.
