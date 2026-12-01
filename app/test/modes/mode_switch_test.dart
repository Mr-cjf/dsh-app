import 'package:dsh_app/state/app_mode_state.dart';
import 'package:dsh_app/ui/modes/mode_switch.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/test_fonts.dart';

Widget _app(Widget home) => ProviderScope(
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: withTestFonts(buildLightTheme()),
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: home,
  ),
);

/// Something to pump that also starts the mode read, and a place to find the
/// container from.
class _Marker extends ConsumerWidget {
  const _Marker();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appModeProvider);
    return const SizedBox.shrink();
  }
}

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(_Marker)));

void main() {
  testWidgets('an empty store starts in 工作', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(_app(const _Marker()));
    await tester.pumpAndSettle();

    final mode = _container(tester).read(appModeProvider);
    expect(mode.startup, AppMode.work);
    expect(mode.loaded, isTrue);
  });

  for (final leftover in ['companion', 'tavern']) {
    testWidgets('a leftover $leftover startup preference falls back to 工作', (tester) async {
      // 酒馆 and 伙伴 are both gone: an old install's preference must open 工作,
      // and be rewritten so the next read is already there.
      SharedPreferences.setMockInitialValues({AppModeController.key: leftover});
      await tester.pumpWidget(_app(const _Marker()));
      await tester.pumpAndSettle();

      expect(_container(tester).read(appModeProvider).startup, AppMode.work);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AppModeController.key), AppMode.work.name);
    });
  }

  testWidgets('choosing a startup mode keeps 工作', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(_app(const _Marker()));
    await tester.pumpAndSettle();

    final container = _container(tester);
    await container.read(appModeProvider.notifier).setStartup(AppMode.companion);
    await tester.pumpAndSettle();

    expect(container.read(appModeProvider).startup, AppMode.work);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(AppModeController.key), AppMode.work.name);
  });

  testWidgets('the 模式 sheet shows 工作 and nothing else', (tester) async {
    SharedPreferences.setMockInitialValues({});
    AppMode? opened;
    await tester.pumpWidget(
      _app(Scaffold(body: ModeSheet(current: AppMode.work, onOpen: (mode) => opened = mode))),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('mode-row-work')), findsOneWidget);
    // The startup switch and the second mode are gone with 伙伴.
    expect(find.byKey(const ValueKey('mode-startup')), findsNothing);
    expect(find.byKey(const ValueKey('mode-row-companion')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('mode-row-work')));
    expect(opened, AppMode.work);
  });

  testWidgets('the drawer key opens the sheet', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(_app(const Scaffold(body: Center(child: ModeKey()))));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mode-key')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('mode-row-work')), findsOneWidget);
  });
}