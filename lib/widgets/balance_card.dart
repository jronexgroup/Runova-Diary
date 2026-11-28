import 'package:flutter/material.dart';

class BalanceCard extends StatelessWidget {
  final String label;
  final double balance;
  final double change;
  final IconData icon;
  final Color color;

  const BalanceCard({
    super.key,
    required this.label,
    required this.balance,
    this.change = 0,
    required this.icon,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasChange = change.abs() >= 0.005;
    final changeColor = change > 0
        ? Colors.green
        : change < 0
            ? Colors.red
            : theme.colorScheme.onSurfaceVariant;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(icon, color: color, size: 32),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: theme.textTheme.bodyMedium),
                  const SizedBox(height: 4),
                  Text(
                    '₹${balance.toStringAsFixed(2)}',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('Today', style: theme.textTheme.bodySmall),
                Text(
                  hasChange
                      ? '${change > 0 ? '+' : '-'}₹${change.abs().toStringAsFixed(2)}'
                      : '—',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: changeColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
