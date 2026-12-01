// 模式: what the app is for right now. 工作 (the DSH chat, in either 界面) is
// the one mode; 伙伴 is gone, so nothing opens anything else on launch.
//
// [AppMode] keeps its old second value only so code that still names it (the
// companion pages on their way out, 设置 › 界面's startup row) keeps
// compiling; it has no page and no behaviour here. [AppModeState.startup] is
// kept so an old install's preference reads back without a crash — every
// stored value, including the removed 'companion' and 'tavern', lands in 工作.
// Not to be confused with 界面 (ui_mode_state.dart), which picks how 工作 is
// drawn.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppMode {
  work,

  /// 伙伴 已移除: no page, never a startup mode. Kept for the references that
  /// are still being taken out.
  companion,
}

class AppModeState {
  const AppModeState({this.startup = AppMode.work, this.loaded = false});

  /// The mode a launch opens in: 工作.
  final AppMode startup;
  final bool loaded;
}

class AppModeController extends Notifier<AppModeState> {
  static const key = 'app_mode.startup';

  @override
  AppModeState build() {
    unawaited(_load());
    return const AppModeState();
  }

  Future<void> _load() async {
    // 伙伴 and 酒馆 are both gone: any old startup preference ('companion',
    // 'tavern', or a name no build ever wrote) opens 工作, and the home never
    // waits behind the backdrop for a page that no longer exists.
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(key) case final stored? when stored != AppMode.work.name) {
        // An old value: overwrite it so the next read is already 工作.
        await prefs.setString(key, AppMode.work.name);
      }
    } catch (_) {
      // No preferences backend (tests) or an unreadable store: 工作.
    }
    // A choice made while reading back wins over the stored value.
    if (!state.loaded) state = const AppModeState(startup: AppMode.work, loaded: true);
  }

  Future<void> setStartup(AppMode mode) async {
    // 工作 is the only mode: a stale 伙伴 choice lands on it too.
    state = const AppModeState(startup: AppMode.work, loaded: true);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, AppMode.work.name);
    } catch (_) {}
  }
}

final appModeProvider = NotifierProvider<AppModeController, AppModeState>(AppModeController.new);