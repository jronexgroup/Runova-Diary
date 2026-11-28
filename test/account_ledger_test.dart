import 'package:flutter_test/flutter_test.dart';
import 'package:runova_diary/models/account_ledger.dart';
import 'package:runova_diary/models/transaction.dart';
import 'package:runova_diary/utils/constants.dart';

Transaction txn({
  required TransactionType type,
  required double amount,
  required String date,
  double commission = 0,
  double distributorCommission = 0,
  String? account,
  String? fromAccount,
  String? toAccount,
  PhonePeAccount? phonePeAccount,
  String id = 't',
}) {
  return Transaction(
    id: id,
    type: type,
    customerName: 'test',
    amount: amount,
    commission: commission,
    distributorCommission: distributorCommission,
    balanceAfterTransaction: 0,
    createdAt: DateTime.parse(date),
    userId: 'u',
    account: account,
    fromAccount: fromAccount,
    toAccount: toAccount,
    phonePeAccount: phonePeAccount,
  );
}

void main() {
  const ledger = AccountLedger(
    anchorDate: '2026-11-27',
    anchorBalances: {
      'aeps': 1043.40,
      'hasibul': 5333.00,
      'runaLaila': 1004.00,
      'custom': 100.00,
    },
  );

  test('transactions on or before the anchor are already included', () {
    final balances = ledger.currentBalances([
      txn(
        type: TransactionType.aeps,
        amount: 999,
        date: '2026-11-27T10:00:00',
      ),
    ]);
    expect(balances['aeps'], 1043.40);
  });

  test('AEPS adds amount + distributor commission', () {
    final balances = ledger.currentBalances([
      txn(
        type: TransactionType.aeps,
        amount: 10000,
        distributorCommission: 9.80,
        account: 'aeps',
        date: '2026-11-28T10:00:00',
      ),
    ]);
    expect(balances['aeps'], closeTo(11053.20, 0.001));
  });

  test('old AEPS transactions without an account go to the AEPS account', () {
    final balances = ledger.currentBalances([
      txn(
        type: TransactionType.aeps,
        amount: 500,
        date: '2026-11-28T10:00:00',
      ),
    ]);
    expect(balances['aeps'], closeTo(1543.40, 0.001));
  });

  test('cash in/out move the selected account', () {
    final balances = ledger.currentBalances([
      txn(
        type: TransactionType.cashIn,
        amount: 1200,
        account: 'custom',
        date: '2026-11-28T10:00:00',
      ),
      txn(
        type: TransactionType.cashOut,
        amount: 500,
        account: 'custom',
        date: '2026-11-28T11:00:00',
      ),
    ]);
    expect(balances['custom'], closeTo(800.00, 0.001));
  });

  test('balance adjustments can be negative', () {
    final balances = ledger.currentBalances([
      txn(
        type: TransactionType.balanceAdjustment,
        amount: -50,
        account: 'hasibul',
        date: '2026-11-28T10:00:00',
      ),
    ]);
    expect(balances['hasibul'], closeTo(5283.00, 0.001));
  });

  test('self transfer subtracts amount + commission from the source', () {
    final balances = ledger.currentBalances([
      txn(
        type: TransactionType.selfTransfer,
        amount: 1000,
        commission: 10,
        fromAccount: 'hasibul',
        toAccount: 'runaLaila',
        date: '2026-11-28T10:00:00',
      ),
    ]);
    expect(balances['hasibul'], closeTo(4323.00, 0.001));
    expect(balances['runaLaila'], closeTo(2004.00, 0.001));
  });

  test('balancesAsOf stops at the requested day', () {
    final balances = ledger.balancesAsOf([
      txn(
        type: TransactionType.cashIn,
        amount: 100,
        account: 'custom',
        date: '2026-11-28T10:00:00',
      ),
      txn(
        type: TransactionType.cashIn,
        amount: 200,
        account: 'custom',
        date: '2026-11-29T10:00:00',
      ),
    ], '2026-11-28');
    expect(balances['custom'], closeTo(200.00, 0.001));
  });
}
