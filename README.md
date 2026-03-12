# NutriGenom (synNUTRI)

A synthetic asset protocol on Stacks that provides exposure to the personalized nutrition and genomics sector. Users deposit STX as collateral to mint synNUTRI tokens, a fungible SIP-010 token whose price is anchored to an oracle feed tracking the personalized nutrition sector.

---

## Features

- **Collateralized Minting** — Deposit STX to open a vault and mint synNUTRI at a minimum 150% collateralization ratio.
- **Stability Fees** — Vaults accrue a 0.50% annual stability fee, calculated per block.
- **Liquidation Engine** — Under-collateralized vaults (below 120% ratio) can be liquidated by any user, who receives a 10% bonus on the debt value.
- **Protocol Fees** — A 0.25% fee applies on mint and redeem operations. Fees accumulate in uSTX and are withdrawn by the contract owner.
- **Oracle Price Feed** — A designated oracle provider updates the synNUTRI/STX price. Prices older than 144 blocks (~24 hours) are rejected.
- **SIP-010 Compliance** — synNUTRI implements the Stacks fungible token standard, including `transfer`, `transfer-from`, and `approve`.
- **Multi-Vault Support** — A single principal can open and manage multiple independent vaults.
- **Emergency Pause** — The contract owner can halt all user-facing operations.

---

## Protocol Parameters

| Parameter | Value | Description |
|---|---|---|
| Minimum collateral ratio | 150% | Required to open or modify a vault |
| Liquidation threshold | 120% | Ratio below which a vault is liquidatable |
| Liquidation penalty | 10% | Bonus collateral awarded to the liquidator |
| Stability fee | 0.50% per year | Accrued per block on outstanding debt |
| Mint fee | 0.25% | Deducted from minted synNUTRI amount |
| Redeem fee | 0.25% | Deducted from withdrawn collateral |
| Oracle staleness | 144 blocks | ~24 hours at 10 min/block |
| Token precision | 6 decimals | 1 synNUTRI = 1,000,000 base units |

---

## Contract Functions

### Initialization

#### `initialize`
```
(initialize (initial-price uint) (fee-collector-addr principal))
```
Called once by the contract owner to set the initial oracle price and fee collector address. Must be called before any vault operations.

---

### Admin

#### `set-paused`
```
(set-paused (paused bool))
```
Pauses or unpauses all user-facing operations. Owner only.

#### `set-fee-collector`
```
(set-fee-collector (new-collector principal))
```
Updates the address that receives withdrawn protocol fees. Owner only.

#### `set-oracle-provider`
```
(set-oracle-provider (new-provider principal))
```
Updates the address authorized to push oracle price updates. Owner only.

#### `update-price`
```
(update-price (new-price uint))
```
Submits a new synNUTRI/STX oracle price in uSTX per 1,000,000 synNUTRI units. Callable only by the designated oracle provider.

#### `withdraw-fees`
```
(withdraw-fees)
```
Transfers all accumulated protocol fees in uSTX to the fee collector. Owner only.

---

### Vault Management

#### `open-vault`
```
(open-vault (collateral-ustx uint) (mint-amount uint))
```
Creates a new vault. Transfers `collateral-ustx` uSTX from the caller to the contract and mints `mint-amount` synNUTRI (minus the mint fee) to the caller. The resulting collateral ratio must be at or above 150%. Returns the new vault ID.

#### `deposit-collateral`
```
(deposit-collateral (vault-id uint) (additional-ustx uint))
```
Adds more STX collateral to an existing vault, improving its collateral ratio. Caller must be the vault owner.

#### `mint-from-vault`
```
(mint-from-vault (vault-id uint) (additional-mint uint))
```
Mints additional synNUTRI from an existing vault. Accrued stability fees are added to the vault debt before checking the new collateral ratio. Caller must be the vault owner.

#### `repay-and-withdraw`
```
(repay-and-withdraw (vault-id uint) (repay-amount uint) (withdraw-collateral uint))
```
Burns `repay-amount` synNUTRI from the caller to reduce vault debt, and returns `withdraw-collateral` uSTX (minus the redeem fee) to the vault owner. If the vault is fully repaid, it is deleted. Returns a map of `{ repaid, withdrawn, fee }`.

#### `close-vault`
```
(close-vault (vault-id uint))
```
Fully repays all outstanding debt (including accrued stability fees) and withdraws all remaining collateral (minus the redeem fee). The vault is deleted. Caller must be the vault owner and hold sufficient synNUTRI.

---

### Liquidation

#### `liquidate`
```
(liquidate (vault-id uint))
```
Liquidates an under-collateralized vault whose ratio has fallen below 120%. The caller burns synNUTRI equal to the vault's total debt and receives the equivalent STX value plus a 10% penalty bonus. Any surplus collateral is returned to the vault owner. The vault is deleted on success.

---

### SIP-010 Token Interface

#### `transfer`
```
(transfer (amount uint) (sender principal) (recipient principal) (memo (optional (buff 34))))
```
Transfers synNUTRI from `sender` to `recipient`. `tx-sender` must equal `sender`.

#### `transfer-from`
```
(transfer-from (amount uint) (sender principal) (recipient principal) (memo (optional (buff 34))))
```
Transfers synNUTRI on behalf of `sender` using a pre-approved allowance.

#### `approve`
```
(approve (spender principal) (amount uint))
```
Sets the allowance for `spender` to transfer synNUTRI on behalf of `tx-sender`.

---

### Read-Only Queries

#### `get-oracle-price`
Returns the current oracle price, the block height of the last update, and whether the price is still within the freshness window.

#### `get-vault`
```
(get-vault (vault-id uint))
```
Returns full vault details: owner, collateral amount, minted amount, accrued stability fee, total debt, current collateral ratio, and whether the vault is liquidatable.

#### `get-vault-collat-ratio`
```
(get-vault-collat-ratio (vault-id uint))
```
Returns only the current collateral ratio for a vault, including accrued fees in the debt calculation.

#### `get-protocol-stats`
Returns global protocol state: total synNUTRI supply, total collateral, accumulated fees, oracle price, paused status, initialization status, and the next vault ID counter.

#### `get-balance`
```
(get-balance (account principal))
```
Returns the synNUTRI balance of an account.

#### `get-total-supply`
Returns the total circulating supply of synNUTRI from the fungible token ledger.

#### `get-allowance`
```
(get-allowance (owner principal) (spender principal))
```
Returns the current approved spending allowance between two principals.

#### `estimate-mint`
```
(estimate-mint (collateral-ustx uint) (requested-mint uint))
```
Simulates a mint operation. Returns the projected collateral ratio, gross mint amount, mint fee, net mint amount received, and whether the parameters satisfy the minimum ratio.

#### `estimate-liquidation`
```
(estimate-liquidation (vault-id uint))
```
Simulates liquidation of a vault. Returns the total debt, current ratio, liquidatability flag, collateral the liquidator would receive, collateral refunded to the vault owner, and the penalty in uSTX.

#### `get-name` / `get-symbol` / `get-decimals` / `get-token-uri`
Standard SIP-010 metadata functions. Return `"NutriGenom Synthetic"`, `"synNUTRI"`, `6`, and the token metadata URI respectively.

---

## Error Codes

| Code | Constant | Description |
|---|---|---|
| u100 | ERR-NOT-OWNER | Caller is not the contract owner |
| u101 | ERR-PAUSED | Contract is paused |
| u102 | ERR-ZERO-AMOUNT | Amount must be greater than zero |
| u103 | ERR-INSUFFICIENT-BALANCE | Caller lacks sufficient synNUTRI |
| u104 | ERR-INSUFFICIENT-COLLAT | Withdrawal exceeds vault collateral |
| u105 | ERR-BELOW-MIN-RATIO | Operation would breach minimum collateral ratio |
| u106 | ERR-VAULT-NOT-FOUND | Vault ID does not exist |
| u107 | ERR-NOT-VAULT-OWNER | Caller does not own the vault |
| u108 | ERR-LIQUIDATION-NOT-DUE | Vault is above the liquidation threshold |
| u109 | ERR-ORACLE-STALE | Oracle price has not been updated recently |
| u110 | ERR-INVALID-PARAM | A parameter value is invalid |
| u111 | ERR-ALREADY-INITIALIZED | Contract has already been initialized |
| u112 | ERR-NOT-INITIALIZED | Contract has not been initialized yet |
| u113 | ERR-TRANSFER-FAILED | STX or token transfer failed |
| u114 | ERR-ALLOWANCE-EXCEEDED | Transfer amount exceeds approved allowance |

---

## Installation

**Requirements**

- [Clarinet](https://github.com/hirosystems/clarinet) v2.x or later
- Node.js 18+ (optional, for testing scripts)

**Install Clarinet**

```bash
brew install clarinet
```

Or via cargo:

```bash
cargo install clarinet
```

**Clone the repository**

```bash
git clone https://github.com/your-org/nutrigenom.git
cd nutrigenom
```

**Verify the contract**

```bash
clarinet check
```

**Run the test suite**

```bash
clarinet test
```

**Open an interactive console**

```bash
clarinet console
```

---

## Deployment

### Local Devnet

Start a local Stacks devnet with Clarinet:

```bash
clarinet devnet start
```

The contract is automatically deployed to devnet using the configuration in `deployments/default.devnet-plan.yaml`.

### Testnet

1. Configure your deployer account in `settings/Testnet.toml` with a funded STX address.

2. Generate a deployment plan:

```bash
clarinet deployments generate --testnet
```

3. Apply the deployment:

```bash
clarinet deployments apply --testnet
```

### Mainnet

1. Configure your deployer account in `settings/Mainnet.toml`.

2. Generate a deployment plan:

```bash
clarinet deployments generate --mainnet
```

3. Review the generated plan in `deployments/` carefully before proceeding.

4. Apply the deployment:

```bash
clarinet deployments apply --mainnet
```

### Post-Deployment Setup

After deployment, call `initialize` to activate the contract:

```clarity
(contract-call? .nutrigenom initialize u1000000 'SP_FEE_COLLECTOR_ADDRESS)
```

Then set the oracle provider:

```clarity
(contract-call? .nutrigenom set-oracle-provider 'SP_ORACLE_ADDRESS)
```

The oracle provider must call `update-price` at least once every 144 blocks to keep prices fresh and vault operations enabled.

---

## License

MIT