// 默认启动动画：系统画面交接后，图标在它的方块里落定，字标在下方升起。
// （此前的默认是小鲸鱼跃出水面变成标志——那套美术已移除，动画一并简化。）
// 启动/结束回调、减少动画判定和普通启动时序都在 launch_overlay.dart，这里只有画面。

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../launch/custom_launch.dart';
import '../../state/app_info.dart';
import '../shell/brand_mark.dart';
import '../theme/theme.dart';

/// The default launch motion's picture: the icon settling in its square and the
/// wordmark rising under it.
///
/// - [icon]: the icon's square, logical pixels in the screen.
/// - [image]: the icon the system drew; null draws the app's own mark instead
///   (a preview without a shipped icon).
/// - [dark]: the launch window's mode, for the wordmark's ink.
class LaunchIntro extends StatelessWidget {
  const LaunchIntro({
    super.key,
    required this.progress,
    required this.icon,
    required this.dark,
    this.image,
  });

  /// 0 → 1 over the motion ([LaunchMotion.mark]).
  final Animation<double> progress;

  final Rect icon;

  final ui.Image? image;

  final bool dark;

  /// Gap between the icon's square and the wordmark.
  static const wordGap = 20.0;

  /// How far the wordmark rises as it comes in.
  static const wordRise = 10.0;

  /// The icon settles over this share of the motion.
  static const settleEnd = 0.5;

  /// The wordmark comes in over this share, after the icon has settled.
  static const wordEnd = 1.0;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: progress,
      builder: (context, _) {
        final t = progress.value;
        final settle = Curves.easeOutCubic.transform((t / settleEnd).clamp(0.0, 1.0));
        final word = ((t - settleEnd) / (wordEnd - settleEnd)).clamp(0.0, 1.0);
        final ink = dark ? LaunchColors.paper : LaunchColors.ink;
        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fromRect(
              rect: icon,
              child: Transform.scale(
                scale: 0.9 + 0.1 * settle,
                child: Opacity(
                  opacity: settle,
                  child: image != null
                      ? CustomPaint(painter: _IconPainter(image!))
                      : Center(
                          child: BrandMark(size: icon.width * BrandMark.tileGlyphScale),
                        ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: icon.bottom + wordGap - wordRise + wordRise * word,
              child: Opacity(
                opacity: word,
                child: Text(
                  AppInfo.name,
                  textAlign: TextAlign.center,
                  style: AppType.wordmark(size: 26, color: ink),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The launch icon, filling its square.
class _IconPainter extends CustomPainter {
  _IconPainter(this.image);

  final ui.Image image;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    Offset.zero & size,
    Paint()..filterQuality = FilterQuality.medium,
  );

  @override
  bool shouldRepaint(_IconPainter old) => old.image != image;
}