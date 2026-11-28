import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../providers/providers.dart';
import '../models/account_ledger.dart';
import '../utils/constants.dart';
import '../utils/date_utils.dart';
import '../widgets/summary_card.dart';
import '../widgets/balance_card.dart';
import '../widgets/quick_action_button.dart';

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  @override
  void initState() {
    super.initState();
    _loadData().catchError((_) {});
  }

  Future<void> _loadData() async {
    final user = ref.read(authProvider);
    if (user == null) return;

    ref.read(transactionsProvider.notifier).loadTransactions(user.id);
    ref.read(balancesProvider.notifier).loadBalances(user.id);
    ref.read(ledgerProvider.notifier).load(user.id);
    await ref.read(ledgerProvider.notifier).ensureBaseline(user.id);
    ref.read(commissionConfigsProvider.notifier).load(user.id);
    await ref.read(accountsProvider.notifier).load(user.id);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final user = ref.watch(authProvider);
    final transactions = ref.watch(transactionsProvider);
    final balances = ref.watch(currentBalancesProvider);
    final ledger = ref.watch(ledgerProvider);
    final accounts = ref.watch(accountsProvider);

    final todayKey = DateTime.now().dateKey;
    final todayTxns = transactions.where((t) => t.createdAt.isToday).toList();

    // Today's movement per account (only for days after the ledger anchor).
    final todayDeltas = <String, double>{};
    if (ledger.isReady && todayKey.compareTo(ledger.anchorDate) > 0) {
      for (final txn in todayTxns) {
        AccountLedger.deltasOf(txn).forEach((accountId, delta) {
          todayDeltas[accountId] = (todayDeltas[accountId] ?? 0) + delta;
        });
      }
    }

    final aepsTxns = todayTxns.where((t) => t.type == TransactionType.aeps).toList();
    final cashInTxns = todayTxns.where((t) => t.type == TransactionType.cashIn).toList();
    final cashOutTxns = todayTxns.where((t) => t.type == TransactionType.cashOut).toList();
    final aepsCashInTxns = todayTxns.where((t) => t.type == TransactionType.aepsCashIn).toList();
    final todayCommission = todayTxns
        .where((t) => t.type != TransactionType.selfTransfer)
        .fold(0.0, (sum, t) => sum + t.commission + t.distributorCommission);

    return Scaffold(
      appBar: AppBar(
        title: Text(user?.shopName ?? 'Runova Diary'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: () => context.push('/settings'),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _loadData(),
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text("Today's Summary", style: theme.textTheme.titleLarge),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: SummaryCard(
                      title: 'AEPS',
                      count: aepsTxns.length,
                      amount: aepsTxns.fold(0.0, (s, t) => s + t.amount),
                      icon: Icons.account_balance,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SummaryCard(
                      title: 'Cash In',
                      count: cashInTxns.length,
                      amount: cashInTxns.fold(0.0, (s, t) => s + t.amount),
                      icon: Icons.arrow_downward,
                      color: Colors.green,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SummaryCard(
                      title: 'Cash Out',
                      count: cashOutTxns.length,
                      amount: cashOutTxns.fold(0.0, (s, t) => s + t.amount),
                      icon: Icons.arrow_upward,
                      color: Colors.orange,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: SummaryCard(
                      title: 'AEPS Cash In',
                      count: aepsCashInTxns.length,
                      amount: aepsCashInTxns.fold(0.0, (s, t) => s + t.amount),
                      icon: Icons.fingerprint,
                      color: Colors.teal,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Card(
                child: ListTile(
                  leading: Icon(Icons.monetization_on, color: theme.colorScheme.primary),
                  title: const Text("Today's Commission"),
                  trailing: Text(
                    '₹${todayCommission.toStringAsFixed(2)}',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text('Current Balances', style: theme.textTheme.titleLarge),
              const SizedBox(height: 8),
              ...accounts.where((acc) => acc.isAeps).map((acc) {
                return BalanceCard(
                  label: acc.name,
                  balance: balances[acc.id] ?? 0,
                  change: todayDeltas[acc.id] ?? 0,
                  icon: Icons.fingerprint,
                  color: theme.colorScheme.primary,
                );
              }),
              ...accounts.where((acc) => acc.isPhonePe).map((acc) {
                return BalanceCard(
                  label: acc.name,
                  balance: balances[acc.id] ?? 0,
                  change: todayDeltas[acc.id] ?? 0,
                  icon: Icons.phone_android,
                  color: Colors.blue,
                );
              }),
              const SizedBox(height: 16),
              Text('Quick Actions', style: theme.textTheme.titleLarge),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: QuickActionButton(
                      label: 'New AEPS',
                      icon: Icons.account_balance,
                      color: theme.colorScheme.primary,
                      onTap: () => context.push('/new-transaction/aeps'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: QuickActionButton(
                      label: 'AEPS Cash In',
                      icon: Icons.fingerprint,
                      color: Colors.teal,
                      onTap: () => context.push('/new-transaction/${TransactionType.aepsCashIn.name}'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: QuickActionButton(
                      label: 'Cash In',
                      icon: Icons.arrow_downward,
                      color: Colors.green,
                      onTap: () => context.push('/new-transaction/${TransactionType.cashIn.name}'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: QuickActionButton(
                      label: 'Cash Out',
                      icon: Icons.arrow_upward,
                      color: Colors.orange,
                      onTap: () => context.push('/new-transaction/${TransactionType.cashOut.name}'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => context.push('/history'),
                      icon: const Icon(Icons.history),
                      label: const Text('History'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => context.push('/reports'),
                      icon: const Icon(Icons.bar_chart),
                      label: const Text('Reports'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 32),
            ],
          ),
        ),
      ),
    );
  }
}
