import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_todo/app.dart';
import 'package:smart_todo/core/database/app_database.dart';
import 'package:smart_todo/core/database/task_repository.dart';
import 'package:smart_todo/shared/providers/app_state.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Boots the real app (real SQLite via FFI, native channel absent) and walks
/// through every primary screen, exercising the main offline flows.
/// Lets real async work (SQLite isolate) complete between frames.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  // Offstage tabs (IndexedStack) may show indeterminate spinners while their
  // futures resolve, so advance frames instead of pumpAndSettle.
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  sqfliteFfiInit();

  testWidgets('onboarding → all tabs → offline quick-add → task detail', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.reset);

    late AppState state;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath, factory: databaseFactoryFfi);
      state = await AppState.create(database: db);
    });
    await tester.pumpWidget(KairoApp(state: state));
    await tester.pump();

    // Onboarding
    expect(find.text('Just say what\'s on your mind'), findsOneWidget);
    await tester.tap(find.text('Skip'));
    await settle(tester);
    expect(find.text('Plan my day'), findsOneWidget);

    // Create a task through the real repository/state path.
    await tester.runAsync(() => state.createTask(const TaskDraft(title: 'Write unit tests', estimatedMinutes: 45, priority: 2)));
    await settle(tester);
    expect(find.text('Write unit tests'), findsWidgets);

    // Tasks tab
    await tester.tap(find.text('Tasks').last);
    await settle(tester);
    expect(find.text('Search tasks'), findsOneWidget);
    expect(find.text('Write unit tests'), findsOneWidget);

    // Task detail
    await tester.tap(find.text('Write unit tests'));
    await settle(tester);
    expect(find.text('Complete task'), findsOneWidget);
    expect(find.text('Steps'), findsNothing); // header is upper-cased
    expect(find.text('STEPS'), findsOneWidget);
    await tester.pageBack();
    await settle(tester);

    // Assistant tab (no key → offline quick-add)
    await tester.tap(find.text('Assistant').last);
    await settle(tester);
    expect(find.text('Offline mode'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'Call mom tomorrow at 5pm 30m !high');
    await tester.runAsync(() => state.send('Call mom tomorrow at 5pm 30m !high'));
    await settle(tester);
    expect(state.openTasks.any((t) => t.title == 'Call mom'), isTrue);
    expect(find.textContaining('Added offline'), findsOneWidget);

    // Calendar tab
    await tester.tap(find.text('Calendar').last);
    await settle(tester);
    expect(find.text('Auto-plan'), findsOneWidget);

    // Insights tab
    await tester.tap(find.text('Insights').last);
    await settle(tester);
    expect(find.text('7 days'), findsOneWidget);

    // Complete a task and confirm analytics update.
    final t = state.openTasks.firstWhere((t) => t.title == 'Write unit tests');
    await tester.runAsync(() => state.toggleDone(t));
    await settle(tester);
    expect(state.completedToday, 1);

    // Settings
    await tester.tap(find.text('Home').last);
    await settle(tester);
    await tester.tap(find.byTooltip('Settings'));
    await settle(tester);
    expect(find.text('Gemini AI'.toUpperCase()), findsOneWidget);
    expect(find.text('Not set'), findsOneWidget);

    // Dark theme switch works.
    await tester.runAsync(() => state.setPref('theme_mode', 'dark'));
    await settle(tester);
    expect(Theme.of(tester.element(find.byType(Scaffold).last)).brightness, Brightness.dark);
  });
}
