import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:runova_diary/app.dart';

void main() {
  testWidgets('App renders splash screen', (WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: RunovaDiaryApp(),
      ),
    );

    expect(find.text('Runova-Diary'), findsOneWidget);

    // Dispose the splash before its startup timer fires; the widget cancels
    // the timer in dispose(), so no timer is left pending at teardown.
    await tester.pumpWidget(const SizedBox());
  });
}
