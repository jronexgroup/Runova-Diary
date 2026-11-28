import 'dart:async';
import 'dart:convert';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import '../models/account_ledger.dart';
import '../models/bank_account.dart';
import '../models/transaction.dart';
import 'hive_service.dart';
import 'firebase_service.dart';

/// Syncs local Hive data to Firebase.
///
/// Push strategy:
/// - The first successful sync of a session performs a **full baseline push**
///   (reconciles the entire local dataset, as before).
/// - Afterwards, connectivity-triggered syncs are **delta pushes**: only items
///   that changed since the last successful push are sent, and offline
///   deletions are replayed.
/// - Manual "Sync Now" forces a full push via [syncToFirebase] with `full: true`.
class SyncService {
  final HiveService _hiveService;
  final FirebaseService _firebaseService;
  StreamSubscription? _connectivitySubscription;

  /// Unpushed local changes, keyed by transaction id.
  final Map<String, Transaction> _dirtyTransactions = {};

  /// Offline deletions waiting to be replayed on Firebase.
  final Set<String> _pendingTxnDeletes = {};

  bool _dirtyAccounts = false;
  bool _dirtyCommissionConfigs = false;
  bool _dirtyAiSettings = false;

  /// Whether the baseline (full) push has completed this session.
  bool _needsBaselinePush = true;

  /// Guards against concurrent sync runs.
  Future<void>? _ongoingSync;

  SyncService(this._hiveService, this._firebaseService);

  /// Whether a pull from Firebase has completed this session.
  bool _hasPulledOnce = false;

  Future<void> init() async {
    _connectivitySubscription = Connectivity()
        .onConnectivityChanged
        .listen((List<ConnectivityResult> results) {
      if (results.any((r) => r != ConnectivityResult.none)) {
        // Pull first so server truth lands locally, THEN push local changes —
        // prevents stale/zero local data from overwriting the server.
        syncFromFirebase().whenComplete(() => syncToFirebase());
      }
    });
  }

  Future<void> syncFromFirebase() async {
    final user = _hiveService.getUser();
    if (user == null) return;

    try {
      // Fetch everything in parallel. The old sequential version made startup
      // wait for 6 round trips before the first Hive write.
      final transactionsFuture = _firebaseService.getTransactions(user.id);
      final balancesFuture = _firebaseService.getAllBalances(user.id);
      final accountsFuture = pullAccounts(user.id);
      final configsFuture = pullCommissionConfigs(user.id);
      final aiSettingsFuture = pullAiSettings(user.id);
      final ledgerFuture = pullLedger(user.id);

      final fbTransactions = await transactionsFuture;
      final fbBalances = await balancesFuture;
      final accounts = await accountsFuture;
      final configs = await configsFuture;
      final aiSettings = await aiSettingsFuture;
      final ledger = await ledgerFuture;

      // One batch write instead of thousands of sequential awaits.
      await _hiveService.saveTransactionsBatch(fbTransactions);
      await _hiveService.saveBalancesBatch(fbBalances);

      if (accounts.isNotEmpty) {
        await _hiveService.saveAccountsJson(
          user.id,
          jsonEncode(accounts.map((a) => a.toJson()).toList()),
        );
      }

      if (configs.isNotEmpty) {
        await _hiveService.saveCommissionConfigsJson(
          user.id,
          jsonEncode(configs),
        );
      }

      if (aiSettings.isNotEmpty) {
        await _hiveService.saveAiSettingsJson(
          user.id,
          jsonEncode(aiSettings),
        );
      }

      if (ledger != null && ledger.isReady) {
        await _hiveService.saveLedgerJson(
          user.id,
          jsonEncode(ledger.toJson()),
        );
      }

      // Only mark pulled on a fully successful pull. If the pull failed, delta
      // pushes stay blocked so stale/corrupt local data can never overwrite
      // server truth.
      _hasPulledOnce = true;
    } catch (e) {
      debugPrint('Sync from Firebase failed: $e');
    }
  }

  /// Pushes local changes to Firebase.
  ///
  /// [full] forces pushing the entire local dataset (used by manual sync).
  /// Concurrent calls are coalesced into a single run.
  Future<void> syncToFirebase({bool full = false}) {
    return _ongoingSync ??= _syncToFirebase(full: full)
        .whenComplete(() => _ongoingSync = null);
  }

  Future<void> _syncToFirebase({bool full = false}) async {
    final user = _hiveService.getUser();
    if (user == null) return;

    // Guard: never push local data before the first pull of this session —
    // otherwise a stale/zero local balance could overwrite server truth.
    // Manual full sync (`full: true`) always runs.
    if (!full && !_hasPulledOnce) {
      debugPrint('Delta sync skipped: no pull completed yet this session');
      return;
    }

    if (full || _needsBaselinePush) {
      await _fullPush(user.id);
    } else {
      await _flushDirty(user.id);
    }
  }

  Future<void> _fullPush(String userId) async {
    try {
      final transactions = _hiveService.getTransactions(userId);
      for (final txn in transactions) {
        await _firebaseService.saveTransaction(txn);
      }

      final accountsJson = _hiveService.getAccountsJson(userId);
      if (accountsJson != null) {
        final accounts = (jsonDecode(accountsJson) as List)
            .map((j) => BankAccount.fromJson(j as Map<String, dynamic>))
            .toList();
        await pushAccounts(userId, accounts);
      }

      final configsJson = _hiveService.getCommissionConfigsJson(userId);
      if (configsJson != null) {
        await pushCommissionConfigs(userId, jsonDecode(configsJson) as Map<String, dynamic>);
      }

      final aiJson = _hiveService.getAiSettingsJson(userId);
      if (aiJson != null) {
        await pushAiSettings(userId, jsonDecode(aiJson) as Map<String, dynamic>);
      }

      final ledgerJson = _hiveService.getLedgerJson(userId);
      if (ledgerJson != null) {
        await _firebaseService.saveSettings(
          userId,
          'ledger',
          jsonDecode(ledgerJson) as Map<String, dynamic>,
        );
      }

      _needsBaselinePush = false;
      _dirtyTransactions.clear();
      _pendingTxnDeletes.clear();
      _dirtyAccounts = false;
      _dirtyCommissionConfigs = false;
      _dirtyAiSettings = false;
    } catch (e) {
      debugPrint('Sync to Firebase failed: $e');
    }
  }

  /// Pushes only the changes recorded since the last successful push.
  Future<void> _flushDirty(String userId) async {
    final hasDirty = _dirtyTransactions.isNotEmpty ||
        _pendingTxnDeletes.isNotEmpty ||
        _dirtyAccounts ||
        _dirtyCommissionConfigs ||
        _dirtyAiSettings;
    if (!hasDirty) return;

    debugPrint(
      'Delta sync: ${_dirtyTransactions.length} transactions, '
      '${_pendingTxnDeletes.length} txn deletes, '
      'accounts=$_dirtyAccounts commissions=$_dirtyCommissionConfigs ai=$_dirtyAiSettings',
    );

    for (final txn in List.of(_dirtyTransactions.values)) {
      await _pushTransactionNow(txn);
    }

    for (final txnId in Set.of(_pendingTxnDeletes)) {
      await pushDeleteTransaction(userId, txnId);
    }

    if (_dirtyAccounts) {
      final accountsJson = _hiveService.getAccountsJson(userId);
      if (accountsJson != null) {
        final accounts = (jsonDecode(accountsJson) as List)
            .map((j) => BankAccount.fromJson(j as Map<String, dynamic>))
            .toList();
        await pushAccounts(userId, accounts);
      }
    }

    if (_dirtyCommissionConfigs) {
      final configsJson = _hiveService.getCommissionConfigsJson(userId);
      if (configsJson != null) {
        await pushCommissionConfigs(userId, jsonDecode(configsJson) as Map<String, dynamic>);
      }
    }

    if (_dirtyAiSettings) {
      final aiJson = _hiveService.getAiSettingsJson(userId);
      if (aiJson != null) {
        await pushAiSettings(userId, jsonDecode(aiJson) as Map<String, dynamic>);
      }
    }
  }

  Future<void> pushTransaction(Transaction txn) async {
    _dirtyTransactions[txn.id] = txn;
    await _pushTransactionNow(txn);
  }

  Future<void> _pushTransactionNow(Transaction txn) async {
    try {
      await _firebaseService.saveTransaction(txn);
      _dirtyTransactions.remove(txn.id);
    } catch (e) {
      debugPrint('Push transaction failed: $e');
    }
  }

  Future<void> pushDeleteTransaction(String userId, String txnId) async {
    _dirtyTransactions.remove(txnId);
    try {
      await _firebaseService.deleteTransaction(userId, txnId);
      _pendingTxnDeletes.remove(txnId);
    } catch (e) {
      _pendingTxnDeletes.add(txnId);
      debugPrint('Push delete transaction failed: $e');
    }
  }

  /// Whether a full pull has completed this session. The ledger only pushes
  /// its baseline after this is true, so a stale device cannot overwrite it.
  bool get hasPulledOnce => _hasPulledOnce;

  /// Pushes the ledger baseline (only after a successful pull this session).
  Future<void> pushLedger(String userId, AccountLedger ledger) async {
    if (!_hasPulledOnce) {
      debugPrint('Ledger push skipped: no pull completed yet this session');
      return;
    }
    try {
      await _firebaseService.saveSettings(userId, 'ledger', ledger.toJson());
    } catch (e) {
      debugPrint('Push ledger failed: $e');
    }
  }

  Future<AccountLedger?> pullLedger(String userId) async {
    try {
      final data = await _firebaseService.getSettings(userId, 'ledger');
      if (data == null || data.isEmpty) return null;
      final ledger = AccountLedger.fromJson(data);
      return ledger.isReady ? ledger : null;
    } catch (e) {
      debugPrint('Pull ledger failed: $e');
      return null;
    }
  }

  Future<bool> isOnline() async {
    final result = await Connectivity().checkConnectivity();
    return result.any((r) => r != ConnectivityResult.none);
  }

  Future<void> pushAccounts(String userId, List<BankAccount> accounts) async {
    _dirtyAccounts = true;
    try {
      final data = {'accounts': accounts.map((a) => a.toJson()).toList()};
      await _firebaseService.saveSettings(userId, 'accounts', data);
      _dirtyAccounts = false;
    } catch (e) {
      debugPrint('Push accounts failed: $e');
    }
  }

  Future<List<BankAccount>> pullAccounts(String userId) async {
    try {
      final data = await _firebaseService.getSettings(userId, 'accounts');
      if (data == null || data['accounts'] == null) return [];
      return (data['accounts'] as List)
          .map((j) => BankAccount.fromJson(j as Map<String, dynamic>))
          .toList();
    } catch (e) {
      debugPrint('Pull accounts failed: $e');
      return [];
    }
  }

  Future<void> pushCommissionConfigs(String userId, Map<String, dynamic> configs) async {
    _dirtyCommissionConfigs = true;
    try {
      await _firebaseService.saveSettings(userId, 'commissions', configs);
      _dirtyCommissionConfigs = false;
    } catch (e) {
      debugPrint('Push commission configs failed: $e');
    }
  }

  Future<Map<String, dynamic>> pullCommissionConfigs(String userId) async {
    try {
      final data = await _firebaseService.getSettings(userId, 'commissions');
      return data ?? {};
    } catch (e) {
      debugPrint('Pull commission configs failed: $e');
      return {};
    }
  }

  Future<void> pushAiSettings(String userId, Map<String, dynamic> settings) async {
    _dirtyAiSettings = true;
    try {
      await _firebaseService.saveSettings(userId, 'ai_settings', settings);
      _dirtyAiSettings = false;
    } catch (e) {
      debugPrint('Push AI settings failed: $e');
    }
  }

  Future<Map<String, dynamic>> pullAiSettings(String userId) async {
    try {
      final data = await _firebaseService.getSettings(userId, 'ai_settings');
      return data ?? {};
    } catch (e) {
      debugPrint('Pull AI settings failed: $e');
      return {};
    }
  }

  void dispose() {
    _connectivitySubscription?.cancel();
  }
}
