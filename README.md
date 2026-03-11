# sui-flash-vault

A minimal, single-asset flash loan vault written in Sui Move (2024 edition).

LPs deposit tokens and earn a pro-rata share of flash loan fees. Borrowers get
uncollateralized access to the full vault liquidity within a single transaction.

## How it works

```
Deposit tokens
    -> receive LPToken<T> (shares proportional to current reserves)

Borrow tokens
    -> get Coin<T> + FlashLoan<T> hot potato

Repay principal + fee in the same PTB
    -> hot potato destroyed, fee accrues to reserves

Withdraw shares
    -> burn LPToken<T>, receive tokens + accumulated fees
```

## Key design decisions

### Hot potato repayment enforcement

`FlashLoan<T>` has zero abilities (no copy, no drop, no store). The Move VM
physically cannot end a transaction that holds an unconsumed `FlashLoan<T>`.
Repayment is a type-system invariant, not a runtime balance check.

This is the correct pattern. Protocols that enforce repayment via
`assert!(balance_after >= balance_before)` checks are vulnerable to any
callback path that can manipulate the reserve balance before the check runs.

### Fee locked at borrow time

`repay_amount` is computed once inside `borrow()` and embedded in the hot
potato. The borrower cannot influence the fee rate mid-transaction. No
caller-supplied fee parameter, no emode group lookup that can be spoofed.

### Share-based fee accrual

Fees go directly into `reserves` without touching `total_shares`. This makes
every existing share worth slightly more after each loan. No reward index,
no checkpoint math, no per-user accumulator needed.

```
share_value = reserves / total_shares

Before loan:  1_000_000 reserves / 1_000_000 shares = 1.0 per share
After fee:    1_003_000 reserves / 1_000_000 shares = 1.003 per share
```

### Fee ceiling

Maximum fee is hardcoded to 1000 bps (10%) at compile time. Prevents a
malicious vault creator from setting a fee that drains borrowers.

## Usage

```move
// Create a vault with 0.3% flash loan fee
let vault = vault::create<USDC>(30, ctx);
vault::share(vault);

// Deposit liquidity
let lp = vault::deposit(&mut vault, usdc_coin, ctx);

// Flash loan (in the same PTB as repay)
let (borrowed, loan) = vault::borrow(&mut vault, 100_000, ctx);
// ... use borrowed funds ...
borrowed.join(fee_coin);
vault::repay(&mut vault, borrowed, loan);

// Withdraw with earned fees
let coin = vault::withdraw(&mut vault, lp, ctx);
```

## Build and test

```bash
sui move build
sui move test
```

## Structure

```
sources/
  vault.move        core vault, LP tokens, flash loan logic
tests/
  vault_tests.move  deposit, withdraw, fee accrual, failure cases
```

## License

MIT
