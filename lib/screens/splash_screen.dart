import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/storage_service.dart';
import '../widgets/app_colors.dart';

/// 시작 화면: 투명 배경의 책 읽는 이리 애니메이션(assets/splash/splash_anim.webp)이
/// 부드러운 배경 후광·제목 자간 수렴·시그니처 밑줄·부제 등장과 함께 재생된 뒤 사라짐
class SplashOverlay extends StatefulWidget {
  const SplashOverlay({super.key, required this.onDone});
  final VoidCallback onDone;

  /// 앱 이름 (설치한 앱 이름과 같게)
  static const String appName = '이리ERI';

  @override
  State<SplashOverlay> createState() => _SplashOverlayState();
}

class _SplashOverlayState extends State<SplashOverlay> with SingleTickerProviderStateMixin {
  static const int _totalMs = 4100;
  static const List<String> _animAssets = [
    'assets/splash/splash_anim.webp',
    'assets/splash/splash_anim_2.webp',
    'assets/splash/splash_anim_3.webp',
  ];
  static const String _stillAsset = 'assets/splash/splash_still.webp';

  late final String _chosenAsset = _pickSplashAsset();

  static String _pickSplashAsset() {
    if (Anim.off.value) return _stillAsset;
    if (!StorageService.splashFirstRunDone) {
      StorageService.markSplashFirstRunDone();
      return _animAssets[0];
    }
    return _animAssets[math.Random().nextInt(_animAssets.length)];
  }

  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: _totalMs));

  double _seg(double t, double a, double b, [Curve curve = Curves.linear]) {
    if (t <= a) return 0;
    if (t >= b) return 1;
    return curve.transform((t - a) / (b - a));
  }

  double _ms(int ms) => ms / _totalMs;

  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final String target = _chosenAsset;
    precacheImage(AssetImage(target), context)
        .catchError((_) {})
        .timeout(const Duration(milliseconds: 600), onTimeout: () {})
        .whenComplete(_start);
  }

  void _start() {
    if (!mounted) return;
    if (Anim.off.value) {
      _c.value = _ms(2500);
      Future<void>.delayed(const Duration(milliseconds: 1000), () {
        if (mounted) widget.onDone();
      });
      return;
    }
    _c.forward().whenCompleteOrCancel(() {
      if (mounted) widget.onDone();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  String _tagline() {
    final lang = StorageService.appLangNotifier.value;
    return AppI18n.t(
      lang,
      ko: '나만의 편안한 서재',
      en: 'Your Cozy Digital Library',
      zh: '舒适惬意的个人书房',
      ja: '心地よい自分だけの書斎',
    );
  }

  @override
  Widget build(BuildContext context) {
    final Color bg = Theme.of(context).scaffoldBackgroundColor;
    final Color fg = Theme.of(context).colorScheme.onSurface;
    final Color subFg = Theme.of(context).colorScheme.onSurfaceVariant;
    final Color sig = AppColors.of(context);
    const double animSize = 210;
    final String assetPath = _chosenAsset;

    return Material(
      type: MaterialType.transparency,
      child: AbsorbPointer(
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) {
            final double t = _c.value;
            // 1) 마스코트 등장: 부드러운 페이드 + 탄성 스케일 + 살짝 위로 안착
            final double intro = _seg(t, 0, _ms(560), Curves.easeOutBack);
            final double introFade = _seg(t, 0, _ms(360), Curves.easeOutCubic);
            // 2) 은은한 시그니처 후광 호흡
            final double halo = _seg(t, _ms(120), _ms(1100), Curves.easeOutCubic);
            final double pulse = math.sin(t * math.pi * 2.0) * 0.5 + 0.5;
            // 3) 앱 이름 + 자간 수렴 + 시그니처 밑줄 확장
            final double name = _seg(t, _ms(320), _ms(840), Curves.easeOutCubic);
            final double bar = _seg(t, _ms(560), _ms(1020), Curves.easeOutQuart);
            // 4) 부제 등장
            final double tag = _seg(t, _ms(760), _ms(1220), Curves.easeOutCubic);
            // 5) 퇴장 전환
            final double out = _seg(t, _ms(3700), 1, Curves.easeInCubic);

            final double mascotScale = (0.86 + 0.14 * intro) * (1 + 0.05 * out);
            final double mascotDy = 12 * (1 - introFade) - 8 * out;

            return Opacity(
              opacity: (1 - out).clamp(0.0, 1.0),
              child: ColoredBox(
                color: bg,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: animSize + 36,
                        height: animSize + 24,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            // 은은한 시그니처 후광 링
                            Opacity(
                              opacity: (halo * (1 - out)).clamp(0.0, 1.0),
                              child: Transform.scale(
                                scale: 0.78 + 0.24 * halo + 0.03 * pulse,
                                child: Container(
                                  width: animSize * 0.88,
                                  height: animSize * 0.88,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    gradient: RadialGradient(
                                      colors: [
                                        sig.withValues(alpha: 0.16 + 0.04 * pulse),
                                        sig.withValues(alpha: 0.0),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            Opacity(
                              opacity: introFade.clamp(0.0, 1.0),
                              child: Transform.translate(
                                offset: Offset(0, mascotDy),
                                child: Transform.scale(
                                  scale: mascotScale,
                                  child: SizedBox(
                                    width: animSize,
                                    height: animSize,
                                    child: Image.asset(
                                      assetPath,
                                      fit: BoxFit.contain,
                                      filterQuality: FilterQuality.high,
                                      gaplessPlayback: true,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      Opacity(
                        opacity: name.clamp(0.0, 1.0),
                        child: Transform.translate(
                          offset: Offset(0, 16 * (1 - name) - 6 * out),
                          child: Text(
                            SplashOverlay.appName,
                            style: TextStyle(
                              color: fg,
                              fontSize: 27,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.6 + 2.2 * (1 - name),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Opacity(
                        opacity: bar.clamp(0.0, 1.0),
                        child: Container(
                          width: 44 * bar,
                          height: 3,
                          decoration: BoxDecoration(
                            color: sig,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Opacity(
                        opacity: tag.clamp(0.0, 1.0),
                        child: Transform.translate(
                          offset: Offset(0, 8 * (1 - tag) - 4 * out),
                          child: Text(
                            _tagline(),
                            style: TextStyle(
                              color: subFg.withValues(alpha: 0.85),
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.3,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
