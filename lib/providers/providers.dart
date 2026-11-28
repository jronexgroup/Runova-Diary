import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/account_ledger.dart';
import '../models/bank_account.dart';
import '../models/ai_settings.dart';
import '../models/commission_config.dart';
import '../models/daily_balance.dart';
import '../models/transaction.dart';
import '../models/user.dart';
import '../services/auth_service.dart';
import '../services/commission_service.dart';
import '../services/firebase_service.dart';
import '../services/hive_service.dart';
import '../services/sync_service.dart';
import '../utils/constants.dart';
import '../utils/date_utils.dart';

final hiveServiceProvider = Provider<HiveService>((ref) => HiveService());

final firebaseServiceProvider = Provider<FirebaseService>((ref) => FirebaseService());

final syncServiceProvider = Provider<SyncService>((ref) {
  return SyncService(
    ref.watch(hiveServiceProvider),
    ref.watch(firebaseServiceProvider),
  );
});

final authServiceProvider = Provider<AuthService>((ref) {
  final hive = ref.watch(hiveServiceProvider);
  final firebase = ref.watch(firebaseServiceProvider);
  return AuthService(hive, firebase);
});

final commissionServiceProvider = Provider<CommissionService>((ref) => CommissionService());

final authProvider = StateNotifierProvider<AuthNotifier, AppUser?>((ref) {
  return AuthNotifier(ref);
});

class AuthNotifier extends StateNotifier<AppUser?> {
  final Ref _ref;

  AuthNotifier(this._ref) : super(null);

  Future<void> register({
    required String phoneNumber,
    required String shopName,
    required String ownerName,
    required String pin,
  }) async {
    final user = await _ref.read(authServiceProvider).register(
      phoneNumber: phoneNumber,
      shopName: shopName,
      ownerName: ownerName,
      pin: pin,
    );
    state = user;
    if (state != null) {
      await _loadUserData(state!.id);
    }
  }

  Future<bool> login({
    required String phoneNumber,
    required String pin,
  }) async {
    final user = await _ref.read(authServiceProvider).login(
      phoneNumber: phoneNumber,
      pin: pin,
    );
    state = user;
    if (user != null) {
      await _loadUserData(user.id);
    }
    return user != null;
  }

  /// Pulls cloud truth, then loads every provider from local storage.
  Future<void> _loadUserData(String userId) async {
    final sync = _ref.read(syncServiceProvider);
    // Pull BEFORE loading local data (safety timeout: stay offline).
    try {
      await sync.syncFromFirebase().timeout(const Duration(seconds: 15));
    } catch (_) {}
    _ref.read(transactionsProvider.notifier).loadTransactions(userId);
    _ref.read(balancesProvider.notifier).loadBalances(userId);
    _ref.read(ledgerProvider.notifier).load(userId);
    await _ref.read(ledgerProvider.notifier).ensureBaseline(userId);
    await _ref.read(accountsProvider.notifier).load(userId);
    _ref.read(commissionConfigsProvider.notifier).load(userId);
    _ref.read(aiSettingsProvider.notifier).load(userId);
  }

  Future<void> logout() async {
    await _ref.read(authServiceProvider).logout();
    state = null;
  }

  Future<void> changePin(String oldPin, String newPin) async {
    await _ref.read(authServiceProvider).changePin(oldPin, newPin);
  }

  void setUser(AppUser user) {
    state = user;
  }
}

final transactionsProvider = StateNotifierProvider<TransactionsNotifier, List<Transaction>>((ref) {
  return TransactionsNotifier(ref);
});

class TransactionsNotifier extends StateNotifier<List<Transaction>> {
  final Ref _ref;

  TransactionsNotifier(this._ref) : super([]);

  void loadTransactions(String userId) {
    final hive = _ref.read(hiveServiceProvider);
    state = hive.getTransactions(userId);
  }

  Future<void> addTransaction({
    required TransactionType type,
    required String customerName,
    required double amount,
    required double balanceAfterTransaction,
    required String userId,
    String? mobileNumber,
    String? aadhaarNumber,
    String? transactionId,
    String? notes,
    String? bankName,
    PhonePeAccount? phonePeAccount,
    double? commission,
    bool commissionOverridden = false,
    String? account,
    String? fromAccount,
    String? toAccount,
    double? distributorCommission,
    String? village,
    String? utr,
  }) async {
    final txn = Transaction.create(
      type: type,
      customerName: customerName,
      amount: amount,
      balanceAfterTransaction: balanceAfterTransaction,
      userId: userId,
      mobileNumber: mobileNumber,
      aadhaarNumber: aadhaarNumber,
      transactionId: transactionId,
      notes: notes,
      bankName: bankName,
      phonePeAccount: phonePeAccount,
      commission: commission,
      commissionOverridden: commissionOverridden,
      account: account,
      fromAccount: fromAccount,
      toAccount: toAccount,
      distributorCommission: distributorCommission,
      village: village,
      utr: utr,
    );
    final hive = _ref.read(hiveServiceProvider);
    await hive.saveTransaction(txn);
    state = [...state, txn];
    _ref.read(syncServiceProvider).pushTransaction(txn);
    await _ref.read(ledgerProvider.notifier).applyChanges(userId, added: [txn]);
  }

  Future<void> updateTransaction(Transaction oldTxn, Transaction newTxn) async {
    final hive = _ref.read(hiveServiceProvider);
    await hive.deleteTransaction(oldTxn.userId, oldTxn.id);
    await hive.saveTransaction(newTxn);
    state = state.map((t) => t.id == oldTxn.id ? newTxn : t).toList();
    _ref.read(syncServiceProvider).pushTransaction(newTxn);
    await _ref
        .read(ledgerProvider.notifier)
        .applyChanges(newTxn.userId, removed: [oldTxn], added: [newTxn]);
  }

  Future<void> deleteTransaction(String userId, String txnId, String dateKey) async {
    final hive = _ref.read(hiveServiceProvider);
    final removed = state.where((t) => t.id == txnId).toList();
    await hive.deleteTransaction(userId, txnId);
    state = state.where((t) => t.id != txnId).toList();
    _ref.read(syncServiceProvider).pushDeleteTransaction(userId, txnId);
    await _ref
        .read(ledgerProvider.notifier)
        .applyChanges(userId, removed: removed);
  }

  Future<int> deleteTransactionsForDate(String userId, String dateKey) async {
    final hive = _ref.read(hiveServiceProvider);
    final toDelete = state.where((t) => t.createdAt.dateKey == dateKey).toList();
    final count = await hive.deleteTransactionsForDate(userId, dateKey);
    state = state.where((t) => t.createdAt.dateKey != dateKey).toList();
    final sync = _ref.read(syncServiceProvider);
    for (final txn in toDelete) {
      await sync.pushDeleteTransaction(userId, txn.id);
    }
    await _ref
        .read(ledgerProvider.notifier)
        .applyChanges(userId, removed: toDelete);
    return count;
  }

  List<Transaction> searchTransactions(String query) {
    final q = query.toLowerCase();
    return state.where((t) {
      if (t.customerName.toLowerCase().contains(q)) return true;
      if (t.mobileNumber?.toLowerCase().contains(q) == true) return true;
      if (t.transactionId?.toLowerCase().contains(q) == true) return true;
      if (t.bankName?.toLowerCase().contains(q) == true) return true;
      if (t.notes?.toLowerCase().contains(q) == true) return true;
      if (t.account?.toLowerCase().contains(q) == true) return true;
      if (t.fromAccount?.toLowerCase().contains(q) == true) return true;
      if (t.toAccount?.toLowerCase().contains(q) == true) return true;
      if (t.aadhaarNumber?.toLowerCase().contains(q) == true) return true;
      if (t.type.displayName.toLowerCase().contains(q)) return true;
      return false;
    }).toList();
  }

  List<Transaction> filterByDate(DateTime date) {
    return state.where((t) => t.createdAt.isSameDay(date)).toList();
  }

  List<Transaction> filterByType(TransactionType type) {
    return state.where((t) => t.type == type).toList();
  }

  List<Transaction> filterByDateRange(DateTime start, DateTime end) {
    return state.where((t) =>
        t.createdAt.isAfter(start.subtract(const Duration(days: 1))) &&
        t.createdAt.isBefore(end.add(const Duration(days: 1)))).toList();
  }
}

/// Read-only archive of daily balances from before the ledger anchor.
///
/// The app no longer writes these records. They exist only so reports for
/// historical dates keep showing exactly what was recorded at the time.
final balancesProvider = StateNotifierProvider<BalancesNotifier, Map<String, DailyBalance>>((ref) {
  return BalancesNotifier(ref);
});

class BalancesNotifier extends StateNotifier<Map<String, DailyBalance>> {
  final Ref _ref;

  BalancesNotifier(this._ref) : super({});

  DailyBalance? getBalance(String dateKey) => state[dateKey];

  void loadBalances(String userId) {
    final hive = _ref.read(hiveServiceProvider);
    final map = <String, DailyBalance>{};
    for (final b in hive.getAllBalances(userId)) {
      map[b.dateKey] = b;
    }
    state = map;
  }

  /// Latest archived record on or before [dateKey] (handles skipped days).
  DailyBalance? balanceAsOf(String dateKey) {
    DailyBalance? best;
    for (final b in state.values) {
      if (b.dateKey.compareTo(dateKey) <= 0 &&
          (best == null || b.dateKey.compareTo(best.dateKey) > 0)) {
        best = b;
      }
    }
    return best;
  }
}

/// The ledger baseline. Every balance is derived from this + transactions.
final ledgerProvider = StateNotifierProvider<LedgerNotifier, AccountLedger>((ref) {
  return LedgerNotifier(ref);
});

class LedgerNotifier extends StateNotifier<AccountLedger> {
  final Ref _ref;

  LedgerNotifier(this._ref) : super(AccountLedger.empty);

  void load(String userId) {
    final json = _ref.read(hiveServiceProvider).getLedgerJson(userId);
    if (json == null) {
      state = AccountLedger.empty;
      return;
    }
    try {
      state = AccountLedger.fromJson(jsonDecode(json) as Map<String, dynamic>);
    } catch (_) {
      state = AccountLedger.empty;
    }
  }

  Future<void> save(String userId, AccountLedger ledger) async {
    state = ledger;
    await _ref
        .read(hiveServiceProvider)
        .saveLedgerJson(userId, jsonEncode(ledger.toJson()));
    await _ref.read(syncServiceProvider).pushLedger(userId, ledger);
  }

  /// Keeps the baseline correct when a transaction dated on or before the
  /// anchor is added, edited or deleted.
  ///
  /// Transactions after the anchor are replayed automatically, so they need no
  /// adjustment. For older ones we shift the baseline by the same delta — the
  /// historical record itself is never rewritten.
  Future<void> applyChanges(
    String userId, {
    Iterable<Transaction> removed = const [],
    Iterable<Transaction> added = const [],
  }) async {
    if (!state.isReady) return;
    final balances = Map<String, double>.from(state.anchorBalances);
    var changed = false;

    void apply(Transaction txn, double sign) {
      if (txn.createdAt.dateKey.compareTo(state.anchorDate) > 0) return;
      AccountLedger.deltasOf(txn).forEach((accountId, delta) {
        balances[accountId] = (balances[accountId] ?? 0) + sign * delta;
        changed = true;
      });
    }

    for (final txn in removed) {
      apply(txn, -1);
    }
    for (final txn in added) {
      apply(txn, 1);
    }
    if (!changed) return;

    await save(
      userId,
      AccountLedger(anchorDate: state.anchorDate, anchorBalances: balances),
    );
  }

  /// Creates a baseline from the newest archived day before today when no
  /// cloud ledger exists (first run after upgrading).
  ///
  /// Today's archive is deliberately ignored: it is the record the old bug
  /// used to corrupt with a zero opening balance.
  Future<void> ensureBaseline(String userId) async {
    if (state.isReady) return;
    final all = _ref.read(hiveServiceProvider).getAllBalances(userId);
    if (all.isEmpty) return;

    final today = DateTime.now().dateKey;
    DailyBalance? anchor;
    for (final b in all) {
      if (b.dateKey.compareTo(today) >= 0) continue;
      final current = anchor;
      if (current == null || b.dateKey.compareTo(current.dateKey) > 0) {
        anchor = b;
      }
    }
    anchor ??= all.first;

    final balances = <String, double>{
      'aeps': anchor.aepsClosingBalance,
      'hasibul': anchor.hasibulClosingBalance,
      'runaLaila': anchor.runaLailaClosingBalance,
      ...anchor.customClosingBalances,
    };
    await save(
      userId,
      AccountLedger(anchorDate: anchor.dateKey, anchorBalances: balances),
    );
  }
}

/// Current balance of every account, derived from ledger + transactions.
final currentBalancesProvider = Provider<Map<String, double>>((ref) {
  final ledger = ref.watch(ledgerProvider);
  final transactions = ref.watch(transactionsProvider);
  return ledger.currentBalances(transactions);
});

final accountsProvider = StateNotifierProvider<AccountsNotifier, List<BankAccount>>((ref) {
  return AccountsNotifier(ref);
});

class AccountsNotifier extends StateNotifier<List<BankAccount>> {
  final Ref _ref;

  AccountsNotifier(this._ref) : super([]);

  Future<void> load(String userId) async {
    final json = _ref.read(hiveServiceProvider).getAccountsJson(userId);
    if (json != null) {
      try {
        final list = (jsonDecode(json) as List)
            .map((j) => BankAccount.fromJson(j as Map<String, dynamic>))
            .toList();

        if (!list.any((a) => a.id == 'aeps')) {
          list.insert(0, BankAccount.create(
            id: 'aeps',
            name: 'AEPS',
            holderName: '',
            bankName: 'AEPS',
            accountType: AccountType.aeps,
          ));
          state = list;
          await save(userId);
          return;
        }

        state = list;
        return;
      } catch (_) {}
    }
    state = _defaultAccounts();
    await save(userId);
  }

  List<BankAccount> _defaultAccounts() => [
    BankAccount.create(id: 'hasibul', name: 'Hasibul', holderName: '', bankName: 'PhonePe'),
    BankAccount.create(id: 'runaLaila', name: 'Runa Laila', holderName: '', bankName: 'PhonePe'),
    BankAccount.create(id: 'aeps', name: 'AEPS', holderName: '', bankName: 'AEPS', accountType: AccountType.aeps),
  ];

  Future<void> save(String userId) async {
    final jsonStr = jsonEncode(state.map((a) => a.toJson()).toList());
    await _ref.read(hiveServiceProvider).saveAccountsJson(userId, jsonStr);
    _ref.read(syncServiceProvider).pushAccounts(userId, state);
  }

  Future<void> addAccount(BankAccount account, String userId) async {
    if (state.length >= 10) return;
    state = [...state, account];
    await save(userId);
  }

  Future<void> updateAccount(int index, BankAccount account, String userId) async {
    final list = [...state];
    list[index] = account;
    state = list;
    await save(userId);
  }

  Future<void> deleteAccount(int index, String userId) async {
    final list = [...state];
    list.removeAt(index);
    state = list;
    await save(userId);
  }
}

final commissionConfigsProvider = StateNotifierProvider<CommissionConfigsNotifier, Map<String, dynamic>>((ref) {
  return CommissionConfigsNotifier(ref);
});

class CommissionConfigsNotifier extends StateNotifier<Map<String, dynamic>> {
  final Ref _ref;

  CommissionConfigsNotifier(this._ref) : super({});

  void load(String userId) {
    final json = _ref.read(hiveServiceProvider).getCommissionConfigsJson(userId);
    if (json != null) {
      try {
        final loaded = jsonDecode(json) as Map<String, dynamic>;
        state = {..._defaults(), ...loaded};
        return;
      } catch (_) {}
    }
    state = _defaults();
  }

  Map<String, dynamic> _defaults() => {
    'aeps': const AepsCommissionConfig().toJson(),
    'aepsCashIn': const CommissionConfig().toJson(),
    'distributor': DistributorRange.defaults.map((r) => r.toJson()).toList(),
    'settlement': SettlementRange.defaults.map((r) => r.toJson()).toList(),
  };

  Future<void> save(String userId) async {
    final jsonStr = jsonEncode(state);
    await _ref.read(hiveServiceProvider).saveCommissionConfigsJson(userId, jsonStr);
    _ref.read(syncServiceProvider).pushCommissionConfigs(userId, state);
  }

  CommissionConfig getAccountConfig(String accountId) {
    final data = state[accountId];
    if (data != null) {
      return CommissionConfig.fromJson(data as Map<String, dynamic>);
    }
    return const CommissionConfig();
  }

  AepsCommissionConfig getAepsConfig() {
    final data = state['aeps'];
    if (data != null) {
      return AepsCommissionConfig.fromJson(data as Map<String, dynamic>);
    }
    return const AepsCommissionConfig();
  }

  CommissionConfig getAepsCashInConfig() {
    final data = state['aepsCashIn'];
    if (data != null) {
      return CommissionConfig.fromJson(data as Map<String, dynamic>);
    }
    return const CommissionConfig();
  }

  Future<void> setAepsCashInConfig(CommissionConfig config, String userId) async {
    state = {...state, 'aepsCashIn': config.toJson()};
    await save(userId);
  }

  List<DistributorRange> getDistributorRanges() {
    final data = state['distributor'];
    if (data != null) {
      try {
        return (data as List).map((j) => DistributorRange.fromJson(j as Map<String, dynamic>)).toList();
      } catch (_) {}
    }
    return List.from(DistributorRange.defaults);
  }

  Future<void> setDistributorRanges(List<DistributorRange> ranges, String userId) async {
    state = {...state, 'distributor': ranges.map((r) => r.toJson()).toList()};
    await save(userId);
  }

  List<SettlementRange> getSettlementRanges() {
    final data = state['settlement'];
    if (data != null) {
      try {
        return (data as List).map((j) => SettlementRange.fromJson(j as Map<String, dynamic>)).toList();
      } catch (_) {}
    }
    return List.from(SettlementRange.defaults);
  }

  Future<void> setSettlementRanges(List<SettlementRange> ranges, String userId) async {
    state = {...state, 'settlement': ranges.map((r) => r.toJson()).toList()};
    await save(userId);
  }

  Future<void> setAccountConfig(String accountId, CommissionConfig config, String userId) async {
    state = {...state, accountId: config.toJson()};
    await save(userId);
  }

  Future<void> setAepsConfig(AepsCommissionConfig config, String userId) async {
    state = {...state, 'aeps': config.toJson()};
    await save(userId);
  }
}

final aiSettingsProvider = StateNotifierProvider<AiSettingsNotifier, AiSettings>((ref) {
  return AiSettingsNotifier(ref);
});

class AiSettingsNotifier extends StateNotifier<AiSettings> {
  final Ref _ref;

  AiSettingsNotifier(this._ref) : super(const AiSettings());

  void load(String userId) {
    final json = _ref.read(hiveServiceProvider).getAiSettingsJson(userId);
    if (json != null) {
      try {
        final parsed = AiSettings.fromJson(jsonDecode(json) as Map<String, dynamic>);
        state = parsed.copyWith(enabled: parsed.apiKey.isNotEmpty);
        return;
      } catch (_) {}
    }
    state = const AiSettings();
  }

  Future<void> save(String userId) async {
    await _ref.read(hiveServiceProvider).saveAiSettingsJson(userId, jsonEncode(state.toJson()));
    _ref.read(syncServiceProvider).pushAiSettings(userId, state.toJson());
  }

  Future<void> setApiKey(String key, String userId) async {
    state = state.copyWith(apiKey: key, enabled: key.isNotEmpty);
    await save(userId);
  }

  Future<void> setEnabled(bool enabled, String userId) async {
    state = state.copyWith(enabled: enabled);
    await save(userId);
  }

  Future<void> setModel(String model, String userId) async {
    state = state.copyWith(model: model);
    await save(userId);
  }

  Future<void> update(AiSettings updated, String userId) async {
    state = updated.copyWith(enabled: updated.apiKey.isNotEmpty);
    await save(userId);
  }
}
