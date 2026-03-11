/// Single-asset flash loan vault on Sui.
///
/// LPs deposit tokens and receive share-based LP tokens. Flash borrowers
/// pay a fee on repayment. Fees accrue directly to reserves, increasing
/// the redemption value of every outstanding LP share with zero extra
/// bookkeeping.
///
/// Safety guarantees:
///   FlashLoan<T> is a hot potato (zero abilities). Repayment is enforced
///   by the Move type system, not a runtime balance check. The VM will
///   abort any transaction that tries to drop a FlashLoan without calling
///   repay() on it.
///
///   Fee rate is fixed at creation and locked into repay_amount at borrow
///   time. The borrower cannot manipulate the rate mid-transaction.
module sui_flash_vault::vault;

use sui::balance::{Self, Balance};
use sui::coin::{Self, Coin};

// ---- Error codes ----

const EZeroAmount: u64        = 0;
const EZeroShares: u64        = 1;
const EInsufficientLiquidity: u64 = 2;
const EInsufficientRepayment: u64 = 3;
const EFeeTooHigh: u64        = 4;

const MAX_FEE_BPS: u64 = 1000; // 10% ceiling

// ---- Core types ----

/// Shared vault object. Holds all liquidity for a single token type T.
public struct Vault<phantom T> has key {
    id: UID,
    reserves: Balance<T>,
    total_shares: u64,
    fee_bps: u64,
}

/// LP position. Redeemable for a pro-rata slice of vault reserves,
/// including all flash loan fees accrued since deposit.
public struct LPToken<phantom T> has key, store {
    id: UID,
    shares: u64,
}

/// Hot potato receipt. Zero abilities means the Move VM enforces
/// repayment in the same transaction -- no runtime guard needed.
public struct FlashLoan<phantom T> {
    amount: u64,
    repay_amount: u64,
}

// ---- Vault lifecycle ----

/// Create a new vault with a fixed fee rate (in basis points).
/// Fee is immutable after creation so LPs can rely on the terms.
public fun create<T>(fee_bps: u64, ctx: &mut TxContext): Vault<T> {
    assert!(fee_bps <= MAX_FEE_BPS, EFeeTooHigh);
    Vault {
        id: object::new(ctx),
        reserves: balance::zero(),
        total_shares: 0,
        fee_bps,
    }
}

/// Make the vault a shared object so any address can borrow from it.
public fun share<T>(vault: Vault<T>) {
    transfer::share_object(vault);
}

// ---- LP operations ----

/// Deposit tokens, receive LP shares proportional to current reserves.
/// First depositor sets the bootstrap rate of 1 token = 1 share.
public fun deposit<T>(
    vault: &mut Vault<T>,
    coin: Coin<T>,
    ctx: &mut TxContext,
): LPToken<T> {
    let amount = coin.value();
    assert!(amount > 0, EZeroAmount);

    let shares = if (vault.total_shares == 0) {
        // Bootstrap: first depositor owns 100% of the vault
        amount
    } else {
        // shares_out = deposit * total_shares / reserves
        // u128 intermediate prevents overflow on large deposits
        let reserves = vault.reserves.value();
        (((amount as u128) * (vault.total_shares as u128)) / (reserves as u128)) as u64
    };

    assert!(shares > 0, EZeroShares);

    vault.reserves.join(coin.into_balance());
    vault.total_shares = vault.total_shares + shares;

    LPToken { id: object::new(ctx), shares }
}

/// Burn LP shares, receive pro-rata reserves including all accrued fees.
public fun withdraw<T>(
    vault: &mut Vault<T>,
    lp: LPToken<T>,
    ctx: &mut TxContext,
): Coin<T> {
    let LPToken { id, shares } = lp;
    id.delete();

    assert!(shares > 0, EZeroShares);

    // amount_out = shares * reserves / total_shares
    let reserves = vault.reserves.value();
    let amount = (((shares as u128) * (reserves as u128)) / (vault.total_shares as u128)) as u64;

    vault.total_shares = vault.total_shares - shares;
    vault.reserves.split(amount).into_coin(ctx)
}

// ---- Flash loan ----

/// Borrow up to the full vault reserves in a single transaction.
///
/// The caller MUST call repay() with the returned FlashLoan in the
/// same PTB. Failure to do so aborts the entire transaction.
///
/// Fee rounds up so the vault always earns at least 1 unit on
/// non-zero borrows. Repay amount is fixed at call time.
public fun borrow<T>(
    vault: &mut Vault<T>,
    amount: u64,
    ctx: &mut TxContext,
): (Coin<T>, FlashLoan<T>) {
    assert!(amount > 0, EZeroAmount);
    assert!(vault.reserves.value() >= amount, EInsufficientLiquidity);

    // Ceiling division: fee rounds up so vault always earns
    let fee = (((amount as u128) * (vault.fee_bps as u128) + 9999) / 10000) as u64;
    let repay_amount = amount + fee;

    let coin = vault.reserves.split(amount).into_coin(ctx);
    (coin, FlashLoan { amount, repay_amount })
}

/// Return borrowed tokens plus the fee locked in at borrow time.
///
/// Accepts exact amount or any surplus -- excess accrues to LP reserves.
/// No refund path keeps accounting simple and avoids re-entrancy surface.
public fun repay<T>(vault: &mut Vault<T>, coin: Coin<T>, loan: FlashLoan<T>) {
    let FlashLoan { amount: _, repay_amount } = loan;
    assert!(coin.value() >= repay_amount, EInsufficientRepayment);
    vault.reserves.join(coin.into_balance());
}

// ---- View functions ----

public fun reserves<T>(vault: &Vault<T>): u64 {
    vault.reserves.value()
}

public fun total_shares<T>(vault: &Vault<T>): u64 {
    vault.total_shares
}

public fun fee_bps<T>(vault: &Vault<T>): u64 {
    vault.fee_bps
}

public fun lp_shares<T>(lp: &LPToken<T>): u64 {
    lp.shares
}

/// Compute the current redemption value of a given share count
/// without burning the LP token.
public fun shares_to_amount<T>(vault: &Vault<T>, shares: u64): u64 {
    if (vault.total_shares == 0) return 0;
    let reserves = vault.reserves.value();
    (((shares as u128) * (reserves as u128)) / (vault.total_shares as u128)) as u64
}
