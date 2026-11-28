import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import '../models/user.dart';
import '../providers/providers.dart';

class SplashScreen extends ConsumerStatefulWidget {
  const SplashScreen({super.key});

  @override
  ConsumerState<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends ConsumerState<SplashScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _fadeAnim;
  Timer? _startupTimer;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );
    _fadeAnim = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeIn),
    );
    _controller.forward();
    _startupTimer = Timer(const Duration(seconds: 2), _initApp);
  }

  Future<void> _initApp() async {
    if (!mounted) return;

    AppUser? user;
    try {
      user = ref.read(authServiceProvider).getCurrentUser();
    } catch (_) {
      user = null;
    }
    if (user != null) {
      final userId = user.id;
      ref.read(authProvider.notifier).setUser(user);

      // Pull from Firebase BEFORE loading local data so the ledger baseline
      // and transactions are the freshest possible (safety timeout: stay
      // offline if the network is slow).
      final pull = ref.read(syncServiceProvider).syncFromFirebase();
      var pullFinished = false;
      try {
        await pull.timeout(const Duration(seconds: 15));
        pullFinished = true;
      } catch (_) {}

      final transactions = ref.read(transactionsProvider.notifier);
      final balances = ref.read(balancesProvider.notifier);
      final ledger = ref.read(ledgerProvider.notifier);

      transactions.loadTransactions(userId);
      balances.loadBalances(userId);
      ledger.load(userId);
      await ledger.ensureBaseline(userId);
      await ref.read(accountsProvider.notifier).load(userId);
      ref.read(commissionConfigsProvider.notifier).load(userId);
      ref.read(aiSettingsProvider.notifier).load(userId);

      // The timeout does not cancel the pull. If it is still running, refresh
      // the providers once it lands so the dashboard catches up.
      if (!pullFinished) {
        unawaited(pull.then((_) async {
          transactions.loadTransactions(userId);
          balances.loadBalances(userId);
          ledger.load(userId);
          await ledger.ensureBaseline(userId);
        }));
      }
    }

    if (!mounted) return;

    if (user != null) {
      final initialFiles = await ReceiveSharingIntent.instance.getInitialMedia();
      if (initialFiles.isNotEmpty) {
        ReceiveSharingIntent.instance.reset();
        if (mounted) context.go('/share-handler', extra: initialFiles.first.path);
        return;
      }
      if (mounted) context.go('/dashboard');
    } else {
      if (mounted) context.go('/login');
    }
  }

  @override
  void dispose() {
    _startupTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: FadeTransition(
          opacity: _fadeAnim,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: Image.asset(
                  'assets/images/runova-diary.png',
                  width: 120,
                  height: 120,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(height: 20),
              Text(
                'Runova-Diary',
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.2,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Transaction Diary',
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 40),
              SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: theme.colorScheme.primary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
