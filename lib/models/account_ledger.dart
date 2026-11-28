import '../utils/constants.dart';
import '../utils/date_utils.dart';
import 'transaction.dart';

/// The single source of truth for account balances.
///
/// A ledger stores one baseline per account plus the date that baseline is
/// valid for. Every balance after that date is *derived* from transactions —
/// it is never stored, so a stale device can never overwrite a real balance.
///
/// Example: anchor `2026-11-27` with AEPS = 1043.40 means "AEPS was 1043.40 at
/// the end of Nov 27". Today's balance is that value plus every transaction
/// after Nov 27.
class AccountLedger {
  /// Last day already included in [anchorBalances] (yyyy-MM-dd).
  final String anchorDate;

  /// Balance per account id at the end of [anchorDate].
  final Map<String, double> anchorBalances;

  const AccountLedger({
    required this.anchorDate,
    required this.anchorBalances,
  });

  static const empty = AccountLedger(anchorDate: '', anchorBalances: {});

  bool get isReady => anchorDate.isNotEmpty;

  Map<String, dynamic> toJson() => {
        'anchorDate': anchorDate,
        'balances': anchorBalances,
      };

  factory AccountLedger.fromJson(Map<String, dynamic> json) {
    final balances = <String, double>{};
    final raw = json['balances'];
    if (raw is Map) {
      raw.forEach((key, value) {
        if (value is num) balances[key.toString()] = value.toDouble();
      });
    }
    return AccountLedger(
      anchorDate: json['anchorDate'] as String? ?? '',
      anchorBalances: balances,
    );
  }

  /// Current balance of every account: anchor + all transactions after it.
  Map<String, double> currentBalances(Iterable<Transaction> transactions) {
    final result = Map<String, double>.from(anchorBalances);
    for (final txn in transactions) {
      if (anchorDate.isNotEmpty &&
          txn.createdAt.dateKey.compareTo(anchorDate) <= 0) {
        continue;
      }
      _apply(txn, result);
    }
    return result;
  }

  /// Balance of every account at the end of [dateKey].
  ///
  /// Only valid for dates after [anchorDate]; callers use the archived
  /// [DailyBalance] records for older dates.
  Map<String, double> balancesAsOf(
    Iterable<Transaction> transactions,
    String dateKey,
  ) {
    final result = Map<String, double>.from(anchorBalances);
    for (final txn in transactions) {
      final txnDate = txn.createdAt.dateKey;
      if (anchorDate.isNotEmpty && txnDate.compareTo(anchorDate) <= 0) {
        continue;
      }
      if (txnDate.compareTo(dateKey) > 0) continue;
      _apply(txn, result);
    }
    return result;
  }

  /// The balance change caused by [txn], keyed by account id.
  static Map<String, double> deltasOf(Transaction txn) {
    final result = <String, double>{};

    void add(String accountId, double amount) {
      if (accountId.isEmpty) return;
      result[accountId] = (result[accountId] ?? 0) + amount;
    }

    switch (txn.type) {
      case TransactionType.aeps:
        add(accountOf(txn), txn.amount + txn.distributorCommission);
      case TransactionType.cashIn:
      case TransactionType.aepsCashIn:
        add(accountOf(txn), txn.amount);
      case TransactionType.cashOut:
        add(accountOf(txn), -txn.amount);
      case TransactionType.balanceAdjustment:
        add(txn.account ?? '', txn.amount);
      case TransactionType.selfTransfer:
        add(txn.fromAccount ?? '', -(txn.amount + txn.commission));
        add(txn.toAccount ?? '', txn.amount);
    }
    return result;
  }

  /// Account a transaction belongs to.
  ///
  /// Older AEPS transactions have no account field and implicitly belong to
  /// the built-in `aeps` account.
  static String accountOf(Transaction txn) {
    return txn.account ??
        txn.phonePeAccount?.name ??
        (txn.type == TransactionType.aeps ? 'aeps' : '');
  }

  static void _apply(Transaction txn, Map<String, double> balances) {
    deltasOf(txn).forEach((accountId, delta) {
      balances[accountId] = (balances[accountId] ?? 0) + delta;
    });
  }
}
