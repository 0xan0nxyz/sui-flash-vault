#[test_only]
module sui_flash_vault::vault_tests;

use std::unit_test::destroy;
use sui::coin;
use sui::test_scenario::{Self as ts};
use sui_flash_vault::vault::{Self, Vault, LPToken};

// Dummy coin type for all tests
public struct USDC has drop {}

// ---- Helpers ----

fun mint(amount: u64, scenario: &mut ts::Scenario): coin::Coin<USDC> {
    coin::mint_for_testing<USDC>(amount, scenario.ctx())
}

fun new_vault(fee_bps: u64, scenario: &mut ts::Scenario) {
    let vault = vault::create<USDC>(fee_bps, scenario.ctx());
    vault::share(vault);
}

// ---- Deposit ----

#[test]
fun test_first_deposit_one_to_one() {
    let mut scenario = ts::begin(@0xA);

    new_vault(30, &mut scenario);

    scenario.next_tx(@0xA);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let lp = vault::deposit(&mut vault, mint(1_000_000, &mut scenario), scenario.ctx());

        assert!(vault::lp_shares(&lp) == 1_000_000);
        assert!(vault::reserves(&vault) == 1_000_000);
        assert!(vault::total_shares(&vault) == 1_000_000);

        transfer::public_transfer(lp, @0xA);
        ts::return_shared(vault);
    };

    scenario.end();
}

#[test]
fun test_second_deposit_proportional() {
    let mut scenario = ts::begin(@0xA);
    new_vault(30, &mut scenario);

    // Alice deposits 1_000_000
    scenario.next_tx(@0xA);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let lp = vault::deposit(&mut vault, mint(1_000_000, &mut scenario), scenario.ctx());
        transfer::public_transfer(lp, @0xA);
        ts::return_shared(vault);
    };

    // Bob deposits 500_000 -- should get 500_000 shares (50% of pool)
    scenario.next_tx(@0xB);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let lp = vault::deposit(&mut vault, mint(500_000, &mut scenario), scenario.ctx());

        assert!(vault::lp_shares(&lp) == 500_000);
        assert!(vault::total_shares(&vault) == 1_500_000);

        transfer::public_transfer(lp, @0xB);
        ts::return_shared(vault);
    };

    scenario.end();
}

// ---- Withdraw ----

#[test]
fun test_withdraw_returns_full_deposit() {
    let mut scenario = ts::begin(@0xA);
    new_vault(0, &mut scenario); // zero fee for clean math

    scenario.next_tx(@0xA);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let lp = vault::deposit(&mut vault, mint(1_000_000, &mut scenario), scenario.ctx());
        transfer::public_transfer(lp, @0xA);
        ts::return_shared(vault);
    };

    scenario.next_tx(@0xA);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let lp = scenario.take_from_sender<LPToken<USDC>>();
        let coin = vault::withdraw(&mut vault, lp, scenario.ctx());

        assert!(coin.value() == 1_000_000);
        assert!(vault::reserves(&vault) == 0);
        assert!(vault::total_shares(&vault) == 0);

        destroy(coin);
        ts::return_shared(vault);
    };

    scenario.end();
}

// ---- Flash loan ----

#[test]
fun test_flash_loan_fee_paid() {
    let mut scenario = ts::begin(@0xA);
    new_vault(30, &mut scenario); // 0.3% fee

    scenario.next_tx(@0xA);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let lp = vault::deposit(&mut vault, mint(1_000_000, &mut scenario), scenario.ctx());
        transfer::public_transfer(lp, @0xA);
        ts::return_shared(vault);
    };

    scenario.next_tx(@0xB);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();

        let (mut borrowed, loan) = vault::borrow(&mut vault, 100_000, scenario.ctx());

        // Reserves drop during the loan
        assert!(vault::reserves(&vault) == 900_000);
        assert!(borrowed.value() == 100_000);

        // fee = ceil(100_000 * 30 / 10000) = 300
        borrowed.join(mint(300, &mut scenario));
        vault::repay(&mut vault, borrowed, loan);

        // Vault restored + fee accrued
        assert!(vault::reserves(&vault) == 1_000_300);

        ts::return_shared(vault);
    };

    scenario.end();
}

#[test]
fun test_fee_accrues_to_lp() {
    let mut scenario = ts::begin(@0xA);
    new_vault(30, &mut scenario);

    scenario.next_tx(@0xA);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let lp = vault::deposit(&mut vault, mint(1_000_000, &mut scenario), scenario.ctx());
        transfer::public_transfer(lp, @0xA);
        ts::return_shared(vault);
    };

    // Full borrow: 1_000_000, fee = ceil(1_000_000 * 30 / 10000) = 3000
    scenario.next_tx(@0xB);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let (mut borrowed, loan) = vault::borrow(&mut vault, 1_000_000, scenario.ctx());
        borrowed.join(mint(3000, &mut scenario));
        vault::repay(&mut vault, borrowed, loan);
        ts::return_shared(vault);
    };

    // Alice withdraws: should get 1_003_000 (deposit + earned fee)
    scenario.next_tx(@0xA);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let lp = scenario.take_from_sender<LPToken<USDC>>();
        let coin = vault::withdraw(&mut vault, lp, scenario.ctx());

        assert!(coin.value() == 1_003_000);
        destroy(coin);
        ts::return_shared(vault);
    };

    scenario.end();
}

#[test]
fun test_multiple_lps_share_fees() {
    let mut scenario = ts::begin(@0xA);
    new_vault(100, &mut scenario); // 1% fee for easy math

    // Alice deposits 1_000_000 (67% of pool)
    scenario.next_tx(@0xA);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let lp = vault::deposit(&mut vault, mint(1_000_000, &mut scenario), scenario.ctx());
        transfer::public_transfer(lp, @0xA);
        ts::return_shared(vault);
    };

    // Bob deposits 500_000 (33% of pool)
    scenario.next_tx(@0xB);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let lp = vault::deposit(&mut vault, mint(500_000, &mut scenario), scenario.ctx());
        transfer::public_transfer(lp, @0xB);
        ts::return_shared(vault);
    };

    // Flash loan: borrow 300_000, fee = ceil(300_000 * 100 / 10000) = 3000
    scenario.next_tx(@0xC);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let (mut borrowed, loan) = vault::borrow(&mut vault, 300_000, scenario.ctx());
        borrowed.join(mint(3000, &mut scenario));
        vault::repay(&mut vault, borrowed, loan);
        ts::return_shared(vault);
    };

    // Alice had 1_000_000 / 1_500_000 shares
    // 1_000_000 * 1_503_000 / 1_500_000 = 1_002_000
    scenario.next_tx(@0xA);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let lp = scenario.take_from_sender<LPToken<USDC>>();
        let coin = vault::withdraw(&mut vault, lp, scenario.ctx());

        assert!(coin.value() == 1_002_000);
        destroy(coin);
        ts::return_shared(vault);
    };

    scenario.end();
}

// ---- Failure cases ----

#[test]
#[expected_failure(abort_code = vault::EInsufficientRepayment)]
fun test_repay_without_fee_aborts() {
    let mut scenario = ts::begin(@0xA);
    new_vault(30, &mut scenario);

    scenario.next_tx(@0xA);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let lp = vault::deposit(&mut vault, mint(1_000_000, &mut scenario), scenario.ctx());
        transfer::public_transfer(lp, @0xA);
        ts::return_shared(vault);
    };

    scenario.next_tx(@0xB);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let (borrowed, loan) = vault::borrow(&mut vault, 100_000, scenario.ctx());
        // Return exact principal with no fee -- aborts here
        vault::repay(&mut vault, borrowed, loan);
        ts::return_shared(vault);
    };

    scenario.end();
}

#[test]
#[expected_failure(abort_code = vault::EInsufficientLiquidity)]
fun test_borrow_exceeds_reserves_aborts() {
    let mut scenario = ts::begin(@0xA);
    new_vault(30, &mut scenario);

    scenario.next_tx(@0xA);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let lp = vault::deposit(&mut vault, mint(500, &mut scenario), scenario.ctx());
        transfer::public_transfer(lp, @0xA);
        // borrow aborts here -- lines below never execute
        let (coin, loan) = vault::borrow(&mut vault, 1_000, scenario.ctx());
        vault::repay(&mut vault, coin, loan); // consume non-drop types (unreachable)
        ts::return_shared(vault);
    };

    scenario.end();
}

#[test]
#[expected_failure(abort_code = vault::EFeeTooHigh)]
fun test_fee_above_max_aborts() {
    let mut scenario = ts::begin(@0xA);
    new_vault(1001, &mut scenario); // 10.01% > 10% ceiling
    scenario.end();
}

#[test]
#[expected_failure(abort_code = vault::EZeroAmount)]
fun test_zero_deposit_aborts() {
    let mut scenario = ts::begin(@0xA);
    new_vault(30, &mut scenario);

    scenario.next_tx(@0xA);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        // aborts here -- transfer below never executes
        let lp = vault::deposit(&mut vault, mint(0, &mut scenario), scenario.ctx());
        transfer::public_transfer(lp, @0xA); // consume non-drop type (unreachable)
        ts::return_shared(vault);
    };

    scenario.end();
}

#[test]
#[expected_failure(abort_code = vault::EZeroAmount)]
fun test_zero_borrow_aborts() {
    let mut scenario = ts::begin(@0xA);
    new_vault(30, &mut scenario);

    scenario.next_tx(@0xA);
    {
        let mut vault = scenario.take_shared<Vault<USDC>>();
        let lp = vault::deposit(&mut vault, mint(1_000_000, &mut scenario), scenario.ctx());
        transfer::public_transfer(lp, @0xA);
        // aborts here -- lines below never execute
        let (coin, loan) = vault::borrow(&mut vault, 0, scenario.ctx());
        vault::repay(&mut vault, coin, loan); // consume non-drop types (unreachable)
        ts::return_shared(vault);
    };

    scenario.end();
}
