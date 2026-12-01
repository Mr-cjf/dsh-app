// 模式 (lib/state/app_mode_state.dart): the sheet the drawer's key opens.
//
// 工作 is the only mode now — 伙伴 已移除, so there is no page to open over the
// home and nothing to choose as a startup mode. Both the key
// (ui/shell/sessions_drawer.dart) and the sheet stay until the drawer's 伙伴
// row goes with it.

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../state/app_mode_state.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../settings/settings_widgets.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

/// 模式: what the app is for. Only 工作 is left; the companion room is gone.
Future<void> showModeSheet(BuildContext context, {required AppMode current}) async {
  await showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (_) => ModeSheet(current: current, onOpen: (mode) => Navigator.of(context).pop()),
  );
}

class ModeSheet extends StatelessWidget {
  const ModeSheet({super.key, required this.current, required this.onOpen});

  final AppMode current;
  final ValueChanged<AppMode> onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetTitleBar(l10n.modeSheetTitle),
          SheetGroup(
            margin: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 12),
            children: [
              Semantics(
                key: const ValueKey('mode-row-work'),
                selected: current == AppMode.work,
                child: SettingsTile(
                  icon: AppIcons.chat,
                  tinted: false,
                  title: l10n.modeWork,
                  subtitle: l10n.modeWorkSubtitle,
                  onTap: () => onOpen(AppMode.work),
                  trailing: current == AppMode.work ? Icon(AppIcons.selected, size: 20, color: scheme.primary) : null,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}

/// One word per mode, for the startup switch (设置 › 界面).
String appModeShortLabel(L10n l10n, AppMode mode) => switch (mode) {
  AppMode.work => l10n.modeWork,
  AppMode.companion => l10n.modeCompanionShort,
};

/// The drawer's key to 模式, beside 网页模式.
class ModeKey extends StatelessWidget {
  const ModeKey({super.key, this.current = AppMode.work, this.size = 36, this.tier = GlassTier.pill});

  final AppMode current;
  final double size;
  final GlassTier tier;

  @override
  Widget build(BuildContext context) => GlassIconButton(
    key: const ValueKey('mode-key'),
    icon: AppIcons.modes,
    tooltip: context.l10n.modeKeyTooltip,
    size: size,
    tier: tier,
    onPressed: () => showModeSheet(context, current: current),
  );
}