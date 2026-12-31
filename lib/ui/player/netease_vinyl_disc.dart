import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../form_factor.dart';
import '../widgets/artwork.dart';

/// 网易云经典黑胶唱机组件（支持「经典黑胶+唱臂」与「方形封面」双模式切换）。
///
/// 性能与交互契约：
/// - 匀速旋转 24 秒/圈（对齐 PC 端 `spin 24s linear infinite`）；
/// - 播放时旋转、暂停时冻结在当前角度不回弹；页面不可见或应用退后台自动停转省电；
/// - 金属唱臂（Tonearm）通过 320ms `easeOutCubic` 动画随播放状态平滑落针/抬臂；
/// - 静态黑胶盘面用 `RepaintBoundary` 隔离光栅缓存，每帧仅付廉价旋转矩阵变换。
class NeteaseVinylDisc extends StatefulWidget {
  const NeteaseVinylDisc({
    super.key,
    required this.coverUrl,
    required this.playing,
    required this.size,
    this.vinylMode = true,
    this.showTonearm = true,
    this.pageVisible = true,
    this.songKey,
    this.onTap,
    this.onLongPress,
  });

  final String? coverUrl;
  final bool playing;
  final double size;
  final bool vinylMode;
  final bool showTonearm;
  final bool pageVisible;
  final String? songKey;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  State<NeteaseVinylDisc> createState() => _NeteaseVinylDiscState();
}

class _NeteaseVinylDiscState extends State<NeteaseVinylDisc>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _spinController;
  late final AnimationController _armController;
  late final Animation<double> _armAngle;
  bool _appHidden = false;

  @override
  void initState() {
    super.initState();
    _spinController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 24),
    );
    _armController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 320),
      value: widget.playing ? 1.0 : 0.0,
    );
    // 抬起约 -28° (-0.49 rad)，落针约 2° (0.035 rad)
    _armAngle = Tween<double>(begin: -0.49, end: 0.035).animate(
      CurvedAnimation(parent: _armController, curve: Curves.easeOutCubic),
    );
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appHidden = lifecycle != null && _isHiddenState(lifecycle);
    _syncAnimations();
  }

  static bool _isHiddenState(AppLifecycleState state) =>
      state != AppLifecycleState.resumed && state != AppLifecycleState.inactive;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appHidden = _isHiddenState(state);
    _syncAnimations();
  }

  @override
  void didUpdateWidget(covariant NeteaseVinylDisc oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.songKey != widget.songKey && widget.songKey != null) {
      _spinController.value = 0;
    }
    if (oldWidget.playing != widget.playing ||
        oldWidget.pageVisible != widget.pageVisible ||
        oldWidget.vinylMode != widget.vinylMode) {
      _syncAnimations();
    }
  }

  void _syncAnimations() {
    final shouldSpin =
        widget.vinylMode && widget.playing && widget.pageVisible && !_appHidden;
    if (shouldSpin) {
      if (!_spinController.isAnimating) {
        _spinController.repeat();
      }
    } else if (_spinController.isAnimating) {
      _spinController.stop(canceled: false);
    }

    if (widget.playing && widget.vinylMode) {
      _armController.forward();
    } else {
      _armController.reverse();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _spinController.dispose();
    _armController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final discSize = widget.size;
    final tonearmTopSpace = widget.vinylMode && widget.showTonearm
        ? (discSize * 0.14).clamp(22.0, 44.0)
        : 0.0;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 260),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        child: widget.vinylMode
            ? SizedBox(
                key: const ValueKey('vinyl-mode'),
                width: discSize,
                height: discSize + tonearmTopSpace,
                child: Stack(
                  alignment: Alignment.bottomCenter,
                  clipBehavior: Clip.none,
                  children: [
                    // 唱片外圈微光玻璃底座
                    Positioned(
                      bottom: 0,
                      child: ExcludeSemantics(
                        excluding: isDesktopPlatform,
                        child: Container(
                          width: discSize,
                          height: discSize,
                          padding: EdgeInsets.all(discSize * 0.025),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.white.withValues(alpha: 0.08),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.14),
                              width: 1.0,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.45),
                                blurRadius: 30,
                                offset: const Offset(0, 14),
                              ),
                            ],
                          ),
                          child: RotationTransition(
                            turns: _spinController,
                            child: RepaintBoundary(
                              child: _VinylDiscPlate(
                                coverUrl: widget.coverUrl,
                                size: discSize * 0.95,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    // 顶部经典金属唱臂
                    if (widget.showTonearm)
                      Positioned(
                        top: 0,
                        child: IgnorePointer(
                          child: AnimatedBuilder(
                            animation: _armAngle,
                            builder: (context, child) {
                              return Transform.rotate(
                                angle: _armAngle.value,
                                alignment: const Alignment(0, -0.82),
                                child: child,
                              );
                            },
                            child: CustomPaint(
                              size: Size(
                                discSize * 0.42,
                                discSize * 0.48,
                              ),
                              painter: const _TonearmPainter(),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              )
            : SizedBox.square(
                key: const ValueKey('square-mode'),
                dimension: discSize,
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.42),
                        blurRadius: 28,
                        offset: const Offset(0, 14),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Stack(
                      children: [
                        Artwork(
                          url: widget.coverUrl,
                          size: discSize,
                          borderRadius: 14,
                          highRes: true,
                        ),
                        Positioned.fill(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.16),
                                width: 0.9,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}

class _VinylDiscPlate extends StatelessWidget {
  const _VinylDiscPlate({required this.coverUrl, required this.size});

  final String? coverUrl;
  final double size;

  @override
  Widget build(BuildContext context) {
    final coverSize = size * 0.64;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          CustomPaint(
            size: Size.square(size),
            painter: const _VinylGroovesPainter(),
          ),
          Container(
            width: coverSize + 4,
            height: coverSize + 4,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: const Color(0xFF0E0E11),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.10),
                width: 1.0,
              ),
            ),
            padding: const EdgeInsets.all(2),
            child: ClipOval(
              child: Artwork(
                url: coverUrl,
                size: coverSize,
                borderRadius: coverSize / 2,
                highRes: true,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 拟真黑胶纹路与对角金属光泽反射绘制器。
class _VinylGroovesPainter extends CustomPainter {
  const _VinylGroovesPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;

    // 1. 深邃黑胶基底
    final basePaint = Paint()
      ..shader = const RadialGradient(
        colors: [
          Color(0xFF232327),
          Color(0xFF101013),
          Color(0xFF1B1B20),
          Color(0xFF0B0B0D),
        ],
        stops: [0.0, 0.56, 0.78, 1.0],
      ).createShader(Rect.fromCircle(center: center, radius: radius));
    canvas.drawCircle(center, radius, basePaint);

    // 2. 对角高光反射扇面（经典黑胶反光质感）
    final sheenPaint = Paint()
      ..shader = const SweepGradient(
        colors: [
          Color(0x00FFFFFF),
          Color(0x18FFFFFF),
          Color(0x00FFFFFF),
          Color(0x00FFFFFF),
          Color(0x14FFFFFF),
          Color(0x00FFFFFF),
        ],
        stops: [0.0, 0.13, 0.26, 0.50, 0.63, 0.76],
      ).createShader(Rect.fromCircle(center: center, radius: radius));
    canvas.drawCircle(center, radius, sheenPaint);

    // 3. 细腻同心刻槽
    final groovePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.7
      ..color = Colors.white.withValues(alpha: 0.055);
    for (var ratio = 0.68; ratio <= 0.96; ratio += 0.035) {
      canvas.drawCircle(center, radius * ratio, groovePaint);
    }

    // 4. 外缘微亮收边
    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = Colors.white.withValues(alpha: 0.12);
    canvas.drawCircle(center, radius - 0.6, rimPaint);
  }

  @override
  bool shouldRepaint(covariant _VinylGroovesPainter oldDelegate) => false;
}

/// 经典网易云金属唱臂与唱头绘制器。
class _TonearmPainter extends CustomPainter {
  const _TonearmPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final pivot = Offset(size.width * 0.5, size.height * 0.09);
    final elbow = Offset(size.width * 0.5, size.height * 0.58);
    final head = Offset(size.width * 0.78, size.height * 0.84);

    // 阴影
    final shadowPaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.35)
      ..strokeWidth = 5.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final shadowPath = Path()
      ..moveTo(pivot.dx + 2, pivot.dy + 3)
      ..lineTo(elbow.dx + 2, elbow.dy + 3)
      ..lineTo(head.dx + 2, head.dy + 3);
    canvas.drawPath(shadowPath, shadowPaint);

    // 金属臂杆
    final armPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomRight,
        colors: [Color(0xFFF3F4F6), Color(0xFFC5C7CE), Color(0xFF9CA3AF)],
      ).createShader(Offset.zero & size)
      ..strokeWidth = 4.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final armPath = Path()
      ..moveTo(pivot.dx, pivot.dy)
      ..lineTo(elbow.dx, elbow.dy)
      ..lineTo(head.dx, head.dy);
    canvas.drawPath(armPath, armPaint);

    // 唱头外壳
    canvas.save();
    canvas.translate(head.dx, head.dy);
    canvas.rotate(math.atan2(head.dy - elbow.dy, head.dx - elbow.dx));
    final cartridgeRect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(-6, -5.5, 18, 11),
      const Radius.circular(3),
    );
    canvas.drawRRect(
      cartridgeRect,
      Paint()..color = const Color(0xFFE5E7EB),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(2, -3.5, 8, 7),
        const Radius.circular(1.5),
      ),
      Paint()..color = const Color(0xFF3F3F46),
    );
    canvas.restore();

    // 顶部金属枢轴圆盘
    canvas.drawCircle(
      pivot,
      11.5,
      Paint()..color = Colors.white.withValues(alpha: 0.25),
    );
    canvas.drawCircle(
      pivot,
      8.5,
      Paint()..color = const Color(0xFFE5E7EB),
    );
    canvas.drawCircle(
      pivot,
      3.5,
      Paint()..color = const Color(0xFF9CA3AF),
    );
  }

  @override
  bool shouldRepaint(covariant _TonearmPainter oldDelegate) => false;
}
