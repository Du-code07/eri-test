import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'package:archive/archive_io.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'services/app_messenger.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'screens/document_scanner_screen.dart';
import 'screens/splash_screen.dart';
import 'screens/pdf_and_image_viewer.dart';
import 'screens/reader_screen.dart';
import 'screens/language_select_screen.dart';
import 'screens/permission_guide_screen.dart';
import 'screens/app_settings_screen.dart';
import 'screens/merge_files_screen.dart';
import 'services/asset_licenses.dart';
import 'services/scan_folders.dart';
import 'screens/button_guide_screen.dart';
import 'widgets/sheet_pull_to_close.dart';
import 'widgets/file_type_icon.dart';
import 'widgets/favorite_ribbon.dart';
import 'widgets/group_stack_icon.dart';
import 'widgets/group_dropdown.dart';
import 'widgets/morph_icons.dart';
import 'widgets/viewer_dialogs.dart';
import 'widgets/toolbar_settings.dart';
import 'widgets/memo_tools.dart' show MemoTools;
import 'widgets/ui_scale.dart';
import 'widgets/app_colors.dart';
import 'widgets/app_toast.dart';
import 'services/library_nav.dart';
import 'services/storage_service.dart';
import 'services/system_bars.dart';
import 'services/user_fonts.dart';
import 'package:flutter_epub_viewer/flutter_epub_viewer.dart' show EpubBookServer;
import 'services/doc_thumbnail_service.dart';
import 'services/page_count_service.dart';
import 'services/app_lock.dart';
import 'services/file_share.dart';
import 'services/pro.dart';
import 'widgets/push_aside_route.dart';
import 'screens/lock_screen.dart';
import 'widgets/pop_dialog.dart';

/// 상태표시줄 본래 높이(기기 픽셀). 태블릿에서 상단바를 이 높이에 맞춰 항상 내려 둔다
final ValueNotifier<int> statusBarHeightPx = ValueNotifier<int>(0);

Future<void> _readStatusBarHeight() async {
  try {
    final px = await const MethodChannel('ebook_reader/volume_control').invokeMethod<int>('statusBarHeight');
    if (px != null && px > 0) statusBarHeightPx.value = px;
  } catch (_) {}
}


/// 모든 배경색 위 흰 글씨 다중 음영 (방법 2: 시그니처·다크·기타 배경색 공통)
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerAssetLicenses(); // 함께 넣은 문서 엔진·글꼴 라이선스 (도움말 → 오픈소스 라이선스)
  // 상태표시줄 본래 높이 (태블릿에서 상단바를 이만큼 항상 내려 둠)
  await _readStatusBarHeight();
  PaintingBinding.instance.imageCache.maximumSize = 3000;
  // 그림 캐시: 표지·지금 보는 쪽 정도면 충분 (예전 300MB는 오래된 쪽 그림까지 붙잡아 둠)
  PaintingBinding.instance.imageCache.maximumSizeBytes = 200 << 20;
  try {
    await UserFonts.dir(); // 사용자가 넣은 글꼴 폴더 (문서 화면이 바로 읽을 수 있게 미리 준비)
    EpubBookServer.userFontDir = UserFonts.cachedDirPath; // EPUB 글꼴도 같은 폴더에서
    await UserFonts.loadAppFont();
  } catch (_) {}
  await StorageService.loadRememberPage();
  await AppLock.init(); // 사생활 보호: 앱 잠금이면 시작할 때부터 잠금 화면
  await ToolbarLayout.load(); // 파일 보기 화면의 상단바·도구 모음 아이콘 배치
  await MemoTools.load(); // 메모 펜·형광펜·테이프·지우개 설정
  await Pro.init(); // 이리ERI 프로: 유료 기능 숨기기 설정
  ComfortTint.filePref = await StorageService.getDocComfort(); // 파일을 열자마자 편안한 모드인지 알게
  await StorageService.loadAppStyle(); // 앱 스타일(기본/심플): 첫 화면부터 그 모양으로
  final initialThemeMode = await StorageService.getAppThemeMode();
  final initialLang = await StorageService.getAppLanguage();
  // 앱 처음 시작 시(언어를 고른 적 없을 때) 언어 선택 화면부터 보여 준다
  final needsLanguage = await StorageService.needsLanguageSelection();
  runApp(MyEbookApp(initialThemeMode: initialThemeMode, initialLang: initialLang, needsLanguage: needsLanguage));
}

/// 문서 폴더·휴지통·표지 폴더의 파일 경로들 (다른 isolate에서 읽음)
Future<({List<String> files, List<String> trash, List<String> thumbs})> _listLibraryFolders(String docs, String trash, String thumbs) {
  return Isolate.run(() {
    List<String> filesIn(String path, {bool create = false}) {
      final d = Directory(path);
      try {
        if (!d.existsSync()) {
          if (create) d.createSync(recursive: true);
          return const [];
        }
        return [for (final e in d.listSync()) if (e is File) e.path];
      } catch (_) {
        return const [];
      }
    }

    // 휴지통: 버릴 때마다 따로 만든 칸(폴더) 안에 파일이 들어 있음 (같은 이름 파일을 여러 번 버려도 서로 다른 파일)
    List<String> trashFiles() {
      final d = Directory(trash);
      try {
        if (!d.existsSync()) return const [];
        return [
          for (final e in d.listSync())
            if (e is File) e.path else if (e is Directory) ...filesIn(e.path),
        ];
      } catch (_) {
        return const [];
      }
    }

    return (files: filesIn(docs), trash: trashFiles(), thumbs: filesIn(thumbs, create: true));
  });
}

class MyEbookApp extends StatefulWidget {
  final String initialThemeMode; // 'system' | 'light' | 'dark'
  final String initialLang;
  final bool needsLanguage;
  const MyEbookApp({
    super.key,
    required this.initialThemeMode,
    required this.initialLang,
    this.needsLanguage = false,
  });

  @override
  State<MyEbookApp> createState() => _MyEbookAppState();
}

class _MyEbookAppState extends State<MyEbookApp> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late String _themeMode;
  bool get _isDarkMode => StorageService.isDarkFor(_themeMode);
  late String _appLang;
  late bool _needsLanguage;
  bool _showSplash = true; // 시작 화면을 보여 주는 중
  bool _needsTheme = false; // 처음 시작: 언어를 고른 다음 앱 테마 고르기
  bool _needsPermGuide = false; // 처음 시작: 테마 다음 앱 접근 권한 안내
  late final AnimationController _rotationAnimController;
  late final Animation<double> _rotationFadeAnim;
  late final Animation<double> _rotationScaleAnim;
  @override
  void initState() {
    super.initState();
    // 없어진 테마(완전 다크·밝은 다크·서재)는 다크로
    _themeMode = const ['black', 'dim', 'library'].contains(widget.initialThemeMode) ? 'dark' : widget.initialThemeMode;
    _appLang = widget.initialLang;
    _needsLanguage = widget.needsLanguage;
    WidgetsBinding.instance.addObserver(this);
    _rotationAnimController = AnimationController(
      vsync: this,
      duration: Anim.ms(240),
      value: 1.0,
    );
    _rotationFadeAnim = Tween<double>(begin: 0.72, end: 1.0).animate(
      CurvedAnimation(parent: _rotationAnimController, curve: Curves.easeOutCubic),
    );
    _rotationScaleAnim = Tween<double>(begin: 0.96, end: 1.0).animate(
      CurvedAnimation(parent: _rotationAnimController, curve: Curves.easeOutCubic),
    );
    StorageService.desiredLandscapeNotifier.addListener(_onDesiredOrientationChanged);
    // 화면이 다 붙은 뒤에 실제 상태표시줄 높이를 한 번 더 읽음 (시작 직후에는 못 읽는 기기가 있음)
    WidgetsBinding.instance.addPostFrameCallback((_) => _readStatusBarHeight());
  }

  void _onDesiredOrientationChanged() {
    if (mounted) {
      _rotationAnimController.duration = Anim.ms(240);
      _rotationAnimController.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    StorageService.desiredLandscapeNotifier.removeListener(_onDesiredOrientationChanged);
    WidgetsBinding.instance.removeObserver(this);
    _rotationAnimController.dispose();
    super.dispose();
  }


  /// 앱 테마 바꾸기 ('system' | 'light' | 'dark')
  Future<void> _changeThemeMode(String mode) async {
    setState(() => _themeMode = mode);
    await StorageService.setAppThemeMode(mode);
  }

  /// [setting]: 'system'(기본 시스템) 또는 'ko'/'en'/'zh'/'ja'
  void _changeAppLanguage(String setting) async {
    setState(() => _appLang = StorageService.resolveAppLanguage(setting));
    await StorageService.setAppLanguage(setting);
  }

  // '기본 시스템' 테마일 때 휴대폰의 밝게/어둡게가 바뀌면 다시 그린다
  @override
  void didChangePlatformBrightness() {
    if (_themeMode == 'system' && mounted) setState(() {});
  }

  // '기본 시스템'일 때 휴대폰 언어를 바꾸면 앱 문구도 따라 바뀐다
  @override
  void didChangeLocales(List<Locale>? locales) {
    final setting = StorageService.appLangSetting ?? 'system';
    if (setting != 'system') return;
    final code = StorageService.resolveSystemLanguage();
    StorageService.appLangNotifier.value = code;
    if (mounted && code != _appLang) setState(() => _appLang = code);
  }

  /// 앱 테마: 다크는 기본(남색 기운) / 완전 다크(검정) / 밝은 다크(회색) 세 가지
  /// 글씨·아이콘은 전체적으로 조금 작게 (아이콘 기본 21)
  // 굵기만 정함 (글꼴은 비워 두어 앱 글꼴이 그대로 적용되게)
  static const TextTheme _boldTitles = TextTheme(
    headlineLarge: TextStyle(fontWeight: FontWeight.w800),
    headlineMedium: TextStyle(fontWeight: FontWeight.w800),
    headlineSmall: TextStyle(fontWeight: FontWeight.w800), // 대화창 제목
    titleLarge: TextStyle(fontWeight: FontWeight.w800), // 상단바 제목
    titleMedium: TextStyle(fontWeight: FontWeight.w700),
    titleSmall: TextStyle(fontWeight: FontWeight.w700),
  );

  ThemeData _appTheme(Brightness b, {String variant = 'dark'}) {
    final String? appFont = UserFonts.appFontName.value;
    // 앱 대표 색: 연두색 — 고른 것·켜짐·버튼 '바탕'에만 (글씨·아이콘은 기본 색), 연두 바탕 위 글씨는 흰색
    final Color sig = b == Brightness.light ? AppColors.signature : AppColors.signatureDark;
    Color mark = b == Brightness.light ? sig : const Color(0xFFE6E6E9);
    // 색이 섞이지 않은 무채색 바탕 (예전 연두빛 바탕 대신): 라이트는 완전 흰색
    var scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF8A8A8A), brightness: b, dynamicSchemeVariant: DynamicSchemeVariant.monochrome);
    if (b == Brightness.light && variant == 'comfort') {
      // 편안한 모드: 푸른빛을 줄인 따뜻한 미색 종이 바탕 + 짙은 갈색 글씨
      scheme = scheme.copyWith(
        surface: const Color(0xFFFAF3E6),
        onSurface: const Color(0xFF3B3328),
        onSurfaceVariant: const Color(0xFF6B5E4D),
        surfaceContainerLowest: const Color(0xFFFFFAF1),
        surfaceContainerLow: const Color(0xFFF6EEDF),
        surfaceContainer: const Color(0xFFF2E9D8),
        surfaceContainerHigh: const Color(0xFFEDE3D0),
        surfaceContainerHighest: const Color(0xFFE7DCC7),
        outline: const Color(0xFFAD9F88),
        outlineVariant: const Color(0xFFD8CCB6),
        primary: const Color(0xFF4A4034),
        onPrimary: Colors.white,
        secondary: const Color(0xFF6E6252),
        primaryContainer: sig,
        onPrimaryContainer: AppColors.onSignature,
        secondaryContainer: sig,
        onSecondaryContainer: AppColors.onSignature,
      );
    } else if (b == Brightness.light) {
      scheme = scheme.copyWith(
        surface: Colors.white,
        onSurface: const Color(0xFF1C1C1E),
        onSurfaceVariant: const Color(0xFF5C5C61),
        surfaceContainerLowest: Colors.white,
        surfaceContainerLow: const Color(0xFFF7F7F8),
        surfaceContainer: const Color(0xFFF2F2F4),
        surfaceContainerHigh: const Color(0xFFECECEF),
        surfaceContainerHighest: const Color(0xFFE6E6E9),
        primary: const Color(0xFF33363A),
        onPrimary: Colors.white,
        primaryContainer: sig,
        onPrimaryContainer: AppColors.onSignature,
        secondary: const Color(0xFF5E6166),
        secondaryContainer: sig,
        onSecondaryContainer: AppColors.onSignature,
      );
    } else {
      // 다크: 순수 검정 다크 모드 켜짐 시 OLED 절전용 #000000 바탕 사용
      final bool oled = StorageService.pureBlackDark.value;
      scheme = scheme.copyWith(
        surface: oled ? Colors.black : const Color(0xFF141416),
        onSurface: const Color(0xFFE6E6E9),
        onSurfaceVariant: const Color(0xFFB4B4BA),
        surfaceContainerLowest: oled ? Colors.black : const Color(0xFF0E0E10),
        surfaceContainerLow: oled ? const Color(0xFF0A0A0A) : const Color(0xFF1A1A1D),
        surfaceContainer: oled ? const Color(0xFF111113) : const Color(0xFF1F1F22),
        surfaceContainerHigh: oled ? const Color(0xFF1A1A1D) : const Color(0xFF29292D),
        surfaceContainerHighest: sig,
        primary: const Color(0xFFE6E6E9),
        onPrimary: const Color(0xFF1A1A1C),
        primaryContainer: sig,
        onPrimaryContainer: Colors.white,
        secondaryContainer: sig,
        onSecondaryContainer: Colors.white,
      );
    }
    final bool oledDark = b == Brightness.dark && StorageService.pureBlackDark.value;
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: oledDark ? Colors.black : null,
      // 애니메이션 멈추기: 화면 넘어갈 때도 바로
      pageTransitionsTheme: Anim.off.value
          ? const PageTransitionsTheme(builders: {
              TargetPlatform.android: _NoPageTransition(),
              TargetPlatform.iOS: _NoPageTransition(),
            })
          : null,
      extensions: [SigColors(sig: sig, mark: mark)],
      // 태블릿에서 S펜·마우스를 화면 위에 띄워 둔 자리의 줄이 고른 것처럼 칠해지지 않게 (올려 두기 표시 끔)
      hoverColor: Colors.transparent,
      // 애니메이션 멈추기: 누를 때 퍼지는 물결·단추 색 바뀜도 바로
      splashFactory: Anim.off.value ? NoSplash.splashFactory : null,
      iconButtonTheme: Anim.off.value ? IconButtonThemeData(style: IconButton.styleFrom(animationDuration: Duration.zero, splashFactory: NoSplash.splashFactory)) : null,
      fontFamily: appFont,
      iconTheme: IconThemeData(size: 21, color: scheme.onSurface),
      // 상단바 아이콘: 테마 글자색 (다크·밝은 다크에서도 보이게)
      // 제목 느낌의 글씨는 모두 굵게 (상단바 제목·창 제목·항목 제목)
      textTheme: _boldTitles,
      appBarTheme: AppBarTheme(
        backgroundColor: oledDark ? Colors.black : null,
        iconTheme: IconThemeData(size: 21, color: scheme.onSurface),
        actionsIconTheme: IconThemeData(size: 21, color: scheme.onSurfaceVariant),
      ),
      // 켜짐 스위치·체크 상자: 연두색 바탕 + 흰 손잡이/체크
      switchTheme: SwitchThemeData(
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? sig : (b == Brightness.dark ? scheme.surfaceContainerLow : null)),
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : null),
        trackOutlineColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? (b == Brightness.dark ? const Color(0xFFC8C8CF) : sig) : null),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? sig : null),
        checkColor: WidgetStatePropertyAll(b == Brightness.dark ? Colors.white : AppColors.onSignature),
      ),
      radioTheme: RadioThemeData(fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? sig : null)),
      // 모든 테마의 배경색 위 흰 글씨에 방법 2 다중 음영 적용 (시그니처·다크·빨간 버튼 등 공통)
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        extendedTextStyle: TextStyle(fontWeight: FontWeight.w700, shadows: AppColors.whiteTextShadowsFor(sig, brightness: b)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.disabled) ? null : sig),
          foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.disabled) ? null : Colors.white),
          textStyle: WidgetStatePropertyAll(TextStyle(fontWeight: FontWeight.w700, shadows: AppColors.whiteTextShadowsFor(sig, brightness: b))),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.disabled) ? null : sig),
          foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.disabled) ? null : Colors.white),
          iconColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.disabled) ? null : Colors.white),
          textStyle: WidgetStatePropertyAll(TextStyle(fontWeight: FontWeight.w700, shadows: AppColors.whiteTextShadowsFor(sig, brightness: b))),
        ),
      ),
      chipTheme: ChipThemeData(
        labelStyle: WidgetStateTextStyle.resolveWith((s) => s.contains(WidgetState.selected)
            ? TextStyle(color: Colors.white, fontWeight: FontWeight.w700, shadows: AppColors.whiteTextShadowsFor(sig, brightness: b))
            : TextStyle(color: scheme.onSurface)),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          textStyle: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected)
              ? TextStyle(fontWeight: FontWeight.w700, shadows: AppColors.whiteTextShadowsFor(sig, brightness: b))
              : null),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: b == Brightness.dark ? const Color(0xFF2B2F2D) : const Color(0xFF242725),
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w500),
        actionTextColor: sig,
        behavior: SnackBarBehavior.floating,
        insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: b == Brightness.dark ? Colors.white.withValues(alpha: 0.14) : Colors.transparent),
        ),
      ),
      // 아래에서 올라오는 창의 회색 막대는 창마다 SheetGrip으로 (제목과의 간격을 모든 창에서 같게)
      bottomSheetTheme: const BottomSheetThemeData(showDragHandle: false),
    );
  }

  /// 사생활 보호: 앱이 잠겨 있으면 모든 화면 위에 잠금 화면
  Widget _withAppLock(Widget app) {
    return ValueListenableBuilder<bool>(
      valueListenable: AppLock.locked,
      builder: (context, locked, child) => Stack(
        fit: StackFit.expand,
        textDirection: TextDirection.ltr,
        children: [
          child!,
          if (locked) const Positioned.fill(child: LockScreen()),
        ],
      ),
      child: app,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: UserFonts.appFontName,
      // 애니메이션 멈추기·순수 검정 다크 모드를 바꾸면 앱 테마와 전환 방식을 즉시 반영
      builder: (context, _, __) => ValueListenableBuilder<bool>(
        valueListenable: Anim.off,
        builder: (context, _, __) => ValueListenableBuilder<bool>(
          valueListenable: StorageService.pureBlackDark,
          builder: (context, _, __) => _buildApp(context),
        ),
      ),
    );
  }

  Widget _buildApp(BuildContext context) {
    return MaterialApp(
      scaffoldMessengerKey: appMessengerKey,
      debugShowCheckedModeBanner: false,
      title: '이리ERI',
      // 테마를 바꿀 때 색을 서서히 섞는 동안 화면 전체를 매번 다시 그려 느려짐 → 바로 바꿈
      themeAnimationDuration: Duration.zero,
      themeMode: _themeMode == 'dark'
          ? ThemeMode.dark
          : (_themeMode == 'light' || _themeMode == 'comfort' ? ThemeMode.light : ThemeMode.system),
      theme: _appTheme(Brightness.light, variant: _themeMode == 'comfort' ? 'comfort' : 'light'),
      darkTheme: _appTheme(Brightness.dark, variant: 'dark'),
      builder: (context, child) {
        // 상태표시줄을 내려 화면 위에 보이는 동안에는 그 높이만큼 위쪽 여백을 늘려
        // 상단바(SafeArea를 쓰는 곳 모두)가 함께 내려와 겹치지 않게 한다
        // 태블릿: 상태표시줄을 내려도 상단바 아이콘을 가리지 않도록 상단바를 상태표시줄 높이만큼 항상 내려 둔다
        // (앱 시작 화면·파일 열람 화면 모두. 휴대폰은 그대로)
        // 상단바 아이콘 위에는 원래 16dp 빈칸이 있으므로, 상태표시줄 높이보다 10dp 덜 내려
        // 상태표시줄 바로 아래(약 6dp 여유)에 아이콘이 오게 한다
        final content = ValueListenableBuilder<int>(
          valueListenable: statusBarHeightPx,
          builder: (context, px, _) {
            final mq = MediaQuery.of(context);
            final bool tablet = mq.size.shortestSide >= 600;
            final double dpr = mq.devicePixelRatio > 0 ? mq.devicePixelRatio : 1.0;
            final double top = px / dpr - 10;
            // 글씨를 전체적으로 약 3pt 작게 (16 → 13.6)
            final scaler = TextScaler.linear((mq.textScaler.scale(16) / 16) * 0.85);
            // 밑에서 올라오는 창은 양옆을 살짝 띄움 (넓은 화면은 파일 추가 창처럼 최대 640)
            final ThemeData theme = Theme.of(context);
            final Widget gapped = Theme(
              data: theme.copyWith(bottomSheetTheme: theme.bottomSheetTheme.copyWith(constraints: BoxConstraints(maxWidth: math.min(640.0, mq.size.width - 16)))),
              child: child ?? const SizedBox.shrink(),
            );
            if (!tablet || top <= mq.padding.top + 0.5) {
              return MediaQuery(data: mq.copyWith(textScaler: scaler), child: gapped);
            }
            return MediaQuery(
              data: mq.copyWith(
                textScaler: scaler,
                padding: mq.padding.copyWith(top: top),
                viewPadding: mq.viewPadding.copyWith(top: math.max(mq.viewPadding.top, top)),
              ),
              child: gapped,
            );
          },
        );
        final Widget app = FadeTransition(
          opacity: _rotationFadeAnim,
          child: ScaleTransition(
            scale: _rotationScaleAnim,
            // 아이콘을 꾹 누르거나 S펜을 가까이 대면 뜨던 이름 말풍선을 모두 끔 (화면 낭독용 이름은 그대로)
            // 화면이 넓으면(태블릿 등) 기준 휴대폰과 같은 비율로 앱 화면 전체를 크게
            // 앱 글꼴: 테마 밖(창 위에 바로 그려지는 글 등)까지 모든 글자에
            child: TooltipVisibility(
              visible: false,
              child: UiScaleBox(
                // 누른 자리 기억 (창이 그 자리에서 커져 나오게)
                child: TapOrigin.track(UserFonts.appFontName.value == null
                    ? content
                    : DefaultTextStyle.merge(style: TextStyle(fontFamily: UserFonts.appFontName.value), child: content)),
              ),
            ),
          ),
        );
        ComfortTint.on = _themeMode == 'comfort';
        if (_themeMode != 'comfort') return _withAppLock(app);
        // 편안한 모드: 앱 화면에 옅은 호박색을 덮어 푸른빛을 줄임. 파일을 볼 때는 덮지 않음 (파일 색은 파일 테마대로)
        // 파일도 편안한 모드면 덮개를 그대로 두어 서재와 파일을 오갈 때 끊기지 않게
        return _withAppLock(Stack(fit: StackFit.expand, textDirection: TextDirection.ltr, children: [
          app,
          IgnorePointer(
            child: ListenableBuilder(
              listenable: Listenable.merge([ComfortTint.viewers, ComfortTint.fileShown]),
              builder: (context, _) => AnimatedOpacity(
                opacity: ComfortTint.appShown ? 1 : 0,
                duration: Anim.ms(220),
                child: const ColoredBox(color: ComfortTint.color),
              ),
            ),
          ),
        ]));
      },
      // 시작 화면: 앱을 켤 때마다 맨 위에 잠깐 (첫 실행이면 언어 선택보다 먼저). 그 아래 화면은 미리 준비됨
      // 앱 설정에서 전체 화면을 열면 서재 화면도 왼쪽으로 함께 밀려남
      home: PushAsideShift(child: Stack(
        fit: StackFit.expand,
        children: [
          // 시작 화면·언어 선택·테마 선택·권한 안내까지는 고른 테마와 상관없이 밝은 화면으로 고정
          _needsLanguage
              ? _firstRunLight(LanguageSelectScreen(
                  onConfirmed: (setting) {
                    _changeAppLanguage(setting);
                    setState(() {
                      _needsLanguage = false;
                      _needsTheme = true;
                    });
                  },
                ))
              : _needsTheme
              ? _firstRunLight(ThemeSelectScreen(
                  lang: _appLang,
                  initial: _themeMode,
                  onChanged: _changeThemeMode,
                  onConfirmed: (mode) {
                    _changeThemeMode(mode);
                    setState(() {
                      _needsTheme = false;
                      _needsPermGuide = true;
                    });
                  },
                ))
              : _needsPermGuide
              ? _firstRunLight(PermissionGuideScreen(
                  lang: _appLang,
                  onDone: () => setState(() => _needsPermGuide = false),
                ))
              : BookshelfScreen(
                  isDarkMode: _isDarkMode,
                  appLang: _appLang,
                  themeMode: _themeMode,
                  splashDone: !_showSplash,
                  onChangeThemeMode: _changeThemeMode,
                  onChangeLanguage: _changeAppLanguage,
                ),
          if (_showSplash) _firstRunLight(SplashOverlay(onDone: () => setState(() => _showSplash = false))),
        ],
      )),
    );
  }

  /// 앱 시작 화면·언어 선택·테마 선택·권한 안내: 다크 모드여도 밝은 테마로 보여 줌
  Widget _firstRunLight(Widget child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: const SystemUiOverlayStyle(statusBarIconBrightness: Brightness.dark, statusBarBrightness: Brightness.light),
        child: Theme(data: _appTheme(Brightness.light, variant: 'light'), child: child),
      );
}

/// 오른쪽 아래 단추가 바뀔 때: 회전·이동 없이 그 자리에서 커지며 나타나고 작아지며 사라짐
/// 아래 오른쪽 단추 자리: 제스처 내비게이션의 아래 막대(얇은 인디케이터)는 단추 자리에 영향을 주지 않음
/// (인디케이터가 나타났다 사라질 때 단추가 오르내리지 않게). 세 버튼 내비게이션처럼 두꺼운 막대는 피해서 둠
class _StableEndFloat extends StandardFabLocation with FabEndOffsetX {
  const _StableEndFloat();

  @override
  double getOffsetY(ScaffoldPrelayoutGeometry g, double adjustment) {
    final double contentBottom = g.contentBottom;
    final double bottomContentHeight = g.scaffoldSize.height - contentBottom;
    final double fabHeight = g.floatingActionButtonSize.height;
    final double pad = g.minViewPadding.bottom;
    final double inset = pad > 32 ? pad : 0; // 제스처 인디케이터(얇음)는 무시
    final double margin = math.max(kFloatingActionButtonMargin, inset - bottomContentHeight + kFloatingActionButtonMargin);
    double y = contentBottom - fabHeight - margin;
    if (g.snackBarSize.height > 0) {
      y = math.min(y, contentBottom - g.snackBarSize.height - fabHeight - kFloatingActionButtonMargin);
    }
    if (g.bottomSheetSize.height > 0) {
      y = math.min(y, contentBottom - g.bottomSheetSize.height - fabHeight / 2.0);
    }
    return y + adjustment;
  }
}

/// 아래 오른쪽 단추 자리 (선택 모드 단추 · 심플 스타일 [+]): 바뀔 때 그 자리에서 빠르게 커지고 작아짐
/// (Scaffold의 기본 움직임은 앞 단추가 다 사라진 뒤에 나와 느려서, 단추 자리는 늘 같은 위젯으로 두고 안에서 바꿈)
class _FastFabSwitcher extends StatelessWidget {
  const _FastFabSwitcher({required this.child});
  final Widget? child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
        duration: Anim.ms(160),
        reverseDuration: Anim.ms(110),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        layoutBuilder: (current, previous) => Stack(alignment: Alignment.bottomRight, children: [...previous, if (current != null) current]),
        transitionBuilder: (child, anim) => FadeTransition(
          opacity: anim,
          child: ScaleTransition(scale: anim, alignment: Alignment.bottomRight, child: child),
        ),
        child: child ?? const SizedBox.shrink(key: ValueKey('fab_none')),
      );
}

/// 그리드/리스트 스크롤 시 화면 밖으로 나간 카드 위젯과 디코딩된 썸네일 GPU 텍스처가 절대 파괴되지 않도록 유지하는 KeepAlive 래퍼
class _KeepAliveBookItem extends StatefulWidget {
  final Widget child;
  const _KeepAliveBookItem({super.key, required this.child});

  @override
  State<_KeepAliveBookItem> createState() => _KeepAliveBookItemState();
}

class _KeepAliveBookItemState extends State<_KeepAliveBookItem>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

class BookshelfScreen extends StatefulWidget {
  final bool isDarkMode;
  final String appLang;
  final String themeMode;
  final bool splashDone;
  final Future<void> Function(String mode) onChangeThemeMode;
  final ValueChanged<String> onChangeLanguage;

  const BookshelfScreen({
    super.key,
    required this.isDarkMode,
    required this.appLang,
    required this.themeMode,
    this.splashDone = true,
    required this.onChangeThemeMode,
    required this.onChangeLanguage,
  });

  @override
  State<BookshelfScreen> createState() => _BookshelfScreenState();
}

class _BookshelfScreenState extends State<BookshelfScreen> with TickerProviderStateMixin {
  static const MethodChannel _pdfChannel = MethodChannel('ebook_reader/pdf_renderer');

  List<File> _allBooks = [];
  // 상단 아이콘 움직임: 휴지통 뚜껑·정렬 막대·설정 톱니바퀴
  final GlobalKey _trashBtnKey = GlobalKey();
  bool _trashPanelOpen = false;
  double _gearTurns = 0;
  List<File> _trashedBooks = [];
  List<String> _groups = List<String>.of(StorageService.defaultGroups);

  // ── 파일 검색 (상단 돋보기) ──
  bool _searchOpen = false;
  String _searchQuery = '';
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  late final AnimationController _searchAnim =
      AnimationController(vsync: this, duration: Anim.ms(300), reverseDuration: Anim.ms(210));
  // 펼칠 때는 빠르게 나가다 천천히 멈추고, 돌아올 때도 빠르게 출발해 제자리에 부드럽게 내려앉음
  late final CurvedAnimation _searchCurve = CurvedAnimation(parent: _searchAnim, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
  // 파일 목록 쪽이 옆으로 밀리는 움직임 (검색을 닫을 때 자판이 올라와 있으면 자판이 다 내려간 뒤에 들어옴)
  late final AnimationController _listAnim = AnimationController(vsync: this, duration: Anim.ms(300), reverseDuration: Anim.ms(210));
  late final CurvedAnimation _listCurve = CurvedAnimation(parent: _listAnim, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);

  /// 앱 스타일(기본/심플)을 바꾸면 메인 화면 모양을 바로 바꿈
  void _onAppStyle() {
    if (!mounted) return;
    _closeSearch();
    setState(() {});
  }

  /// 검색 쪽을 다 펼친 뒤에만 검색 결과를 보여 줌 (펼치는 동안과 닫는 동안은 파일 목록 쪽이 옆으로 밀림)
  bool get _searchBody => _searchOpen && _listAnim.isCompleted;

  /// 파일 목록 쪽: 검색을 열면 밀려 나가고(컴팩트는 왼쪽, 와이드는 아래), 닫으면 다시 밀려 들어옴
  Widget _searchSlide({required Widget child}) => ClipRect(
        child: AnimatedBuilder(
          animation: _listCurve,
          child: child,
          // 컴팩트: 왼쪽으로 / 와이드: 검색 줄이 위에서 펼쳐지며 파일은 아래로 밀려 내려감 (왼쪽 막대는 그대로)
          builder: (context, child) {
            final double v = _searchBody ? 0 : _listCurve.value;
            return FractionalTranslation(translation: StorageService.simpleStyle ? Offset(0, v) : Offset(-v, 0), child: child);
          },
        ),
      );

  void _openSearch() {
    if (_searchOpen) return;
    setState(() {
      _searchOpen = true;
      _searchQuery = '';
    });
    _searchCtrl.clear();
    _searchAnim
      ..duration = Anim.ms(300)
      ..reverseDuration = Anim.ms(210);
    _searchAnim.forward();
    // 다 펼쳐지면 검색 결과 쪽으로 바꿔 그림
    _listAnim.forward().whenComplete(() {
      if (mounted) setState(() {});
    });
    // 줄이 다 그어질 즈음 자판을 올림
    Future<void>.delayed(const Duration(milliseconds: 180), () {
      if (mounted && _searchOpen) _searchFocus.requestFocus();
    });
  }

  /// 처음 상태로: 검색어도 지움 (뒤로 가기, 파일 열기, 다른 아이콘을 누를 때)
  void _closeSearch() {
    if (!_searchOpen) return;
    final bool keyboardUp = MediaQuery.viewInsetsOf(context).bottom > 0;
    _searchFocus.unfocus();
    _searchCtrl.clear();
    setState(() {
      _searchOpen = false;
      _searchQuery = '';
    });
    _searchAnim
      ..duration = Anim.ms(300)
      ..reverseDuration = Anim.ms(210);
    _searchAnim.reverse();
    // 자판이 올라와 있었으면 다 내려간 뒤에 파일 목록 전체가 한 번에 옆에서 들어옴 (자판이 내려가며 목록이 위에서부터 드러나지 않게)
    if (keyboardUp) {
      unawaited(_afterKeyboardDown().then((_) {
        if (mounted && !_searchOpen) _listAnim.reverse();
      }));
    } else {
      _listAnim.reverse();
    }
  }

  /// 자판이 다 내려갈 때까지 (길어도 0.6초)
  Future<void> _afterKeyboardDown() async {
    final sw = Stopwatch()..start();
    while (mounted && sw.elapsedMilliseconds < 600) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || View.of(context).viewInsets.bottom <= 0) break;
    }
  }

  static const TextStyle _searchTextStyle = TextStyle(fontSize: 18, fontWeight: FontWeight.w600);

  /// 검색 줄: 돋보기와 밑줄이 가운데에 (밑줄은 길게, 글자를 많이 치면 더 늘어남).
  /// 열 때는 가운데에서 밑줄이 양옆으로 그어지고, 닫으면 다시 가운데로 말려 들어감
  Widget _buildSearchArea() {
    final Color lineColor = Theme.of(context).colorScheme.onSurface;
    return LayoutBuilder(
      builder: (context, c) {
        final double w = c.maxWidth;
        const double iconSize = 24;
        const double gap = 6;
        // 밑줄 길이: 처음부터 길게 (폭의 70% 정도), 글자가 길면 더 늘어나되 양옆 여백은 남김
        final double maxLine = math.max(60.0, w - iconSize - gap - 16);
        final double minLine = math.min(maxLine, math.max(220.0, w * 0.7) - iconSize - gap);
        final tp = TextPainter(text: TextSpan(text: _searchQuery, style: _searchTextStyle), textDirection: TextDirection.ltr, maxLines: 1)
          ..layout();
        final double lineTarget = (tp.width + 48).clamp(minLine, maxLine).toDouble();
        return TweenAnimationBuilder<double>(
          tween: Tween<double>(end: lineTarget),
          duration: Anim.ms(160),
          curve: Curves.easeOut,
          builder: (context, lineLen, _) => AnimatedBuilder(
          animation: _searchCurve,
          builder: (context, _) {
            final double t = _searchCurve.value;
            if (_searchAnim.isDismissed) return const SizedBox(height: 40);
            // 돋보기 + 밑줄 묶음이 가운데에
            final double groupW = iconSize + gap + lineLen;
            final double left = (w - groupW) / 2;
            final double lineLeft = left + iconSize + gap;
            final double shown = lineLen * t; // 밑줄은 왼쪽(돋보기 옆)부터 그어짐
            final double textOpacity = ((t - 0.55) / 0.45).clamp(0.0, 1.0).toDouble();
            return SizedBox(
              height: 40,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    left: lineLeft,
                    width: shown,
                    bottom: 5,
                    child: Container(height: 2, decoration: BoxDecoration(color: lineColor, borderRadius: BorderRadius.circular(1))),
                  ),
                  Positioned(
                    left: left,
                    top: 8,
                    child: Opacity(opacity: t.clamp(0.0, 1.0), child: Icon(Icons.search, size: iconSize, color: lineColor)),
                  ),
                  Positioned(
                    left: lineLeft + 2,
                    width: lineLen - 2,
                    top: 0,
                    bottom: 10,
                    child: Opacity(
                      opacity: textOpacity,
                      child: TextField(
                        controller: _searchCtrl,
                        focusNode: _searchFocus,
                        textInputAction: TextInputAction.search,
                        style: _searchTextStyle,
                        // 깜빡이는 세로 막대가 밑줄에 닿지 않게 짧게
                        cursorHeight: 17,
                        decoration: const InputDecoration(border: InputBorder.none, isCollapsed: true, contentPadding: EdgeInsets.only(top: 6)),
                        // 한 글자 칠 때마다 결과가 바뀜
                        onChanged: (v) => setState(() => _searchQuery = v),
                        // 자판의 확인(검색)을 눌러도 검색 화면은 그대로 (자판만 내림)
                        onSubmitted: (_) => _searchFocus.unfocus(),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
          ),
        );
      },
    );
  }
  final GlobalKey _allGroupChipKey = GlobalKey();
  String _selectedGroup = '전체';
  Map<String, String> _bookGroupMap = {};
  Map<String, String> _bookPageLabelMap = {}; // 마지막으로 읽은 쪽 '지금/전체'
  Set<String> _favoritePaths = {};
  bool _hideFileExtension = false;
  bool _hideGroupName = false; // 파일 아래 [그룹 이름] 숨기기
  bool _hidePageCount = false; // 파일 아래 페이지 수 숨기기
  Map<String, int> _addedDates = {}; // 파일 추가 날짜 (밀리초)
  // 파일 정렬: 기준 'name'(이름) | 'date'(추가 날짜), 오름차순(이름 가→하 / 오래된 순)
  String _sortBy = 'name';
  bool _sortAsc = true;
  bool _sortRemember = true;
  bool _sortLoaded = false;

  /// 파일 정렬 창: 정렬 기준(이름 / 추가 날짜) · 순서 · 정렬 기억하기. 고르면 바로 적용
  /// 정렬 창 (파일 추가 창 오른쪽 위 [정렬]에서): 컴팩트는 밑에서 위로, 와이드는 화면 가운데 창
  /// 이름을 고르면 그 아래 오름차순·내림차순, 파일 추가 날짜를 고르면 그 아래 최신순·오래된 순
  Future<void> _showSortSheet() async {
    Future<void> apply() async {
      setState(() => _allBooks = List<File>.of(_allBooks)..sort((a, b) => _libCompare(a, b, _favoritePaths)));
      await StorageService.setLibrarySort(_sortBy, _sortAsc, _sortRemember);
    }

    void reset(StateSetter setSheet) {
      setSheet(() {
        _sortBy = 'name';
        _sortAsc = true;
        _sortRemember = true;
      });
      apply();
    }

    // 정렬 창 내용 ([basic]: 기본 스타일 = 밑에서 올라오는 창, 초기화는 오른쪽 위)
    Widget sheet(BuildContext ctx, StateSetter setSheet, bool basic) {
          final cs = Theme.of(ctx).colorScheme;
          final bool byName = _sortBy == 'name';
          Widget byRow(String value, String text) => InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () {
                  // 기준을 바꾸면 순서는 기본값으로: 이름은 오름차순, 추가 날짜는 최신순
                  setSheet(() {
                    if (_sortBy != value) _sortAsc = value == 'name';
                    _sortBy = value;
                  });
                  apply();
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Row(
                    children: [
                      Expanded(child: Text(text, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
                      Icon(_sortBy == value ? Icons.check_circle : Icons.circle_outlined, size: 24, color: _sortBy == value ? AppColors.mark(ctx) : cs.outline),
                    ],
                  ),
                ),
              );
          // 고른 기준 바로 아래에만 순서 고르기가 펼쳐짐
          Widget orders(bool forName) => AnimatedSize(
                duration: Anim.ms(220),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: byName != forName
                    ? const SizedBox(width: double.infinity, height: 0)
                    : Padding(
                        // 위 기준 줄(누를 때 회색으로 칠해지는 칸)과 맞닿지 않게 살짝 띄움
                        padding: const EdgeInsets.only(top: 6, bottom: 10),
                        child: SettingGroup(children: [
                          SettingOption(
                            label: Text(forName ? _tr('오름차순', 'Ascending', '升序', '昇順') : _tr('최신순', 'Newest', '最新', '新しい順')),
                            selected: forName ? _sortAsc : !_sortAsc,
                            onSelected: (_) {
                              setSheet(() => _sortAsc = forName);
                              apply();
                            },
                          ),
                          SettingOption(
                            label: Text(forName ? _tr('내림차순', 'Descending', '降序', '降順') : _tr('오래된 순', 'Oldest', '最早', '古い順')),
                            selected: forName ? !_sortAsc : _sortAsc,
                            onSelected: (_) {
                              setSheet(() => _sortAsc = !forName);
                              apply();
                            },
                          ),
                        ]),
                      ),
              );
          return Padding(
            padding: basic ? const EdgeInsets.fromLTRB(20, 0, 20, 14) : const EdgeInsets.fromLTRB(20, 20, 20, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (basic) const SheetGrip(),
                Row(children: [
                  Expanded(child: Text(_tr('정렬', 'Sort', '排序', '並べ替え'), style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800))),
                  // 초기화는 오른쪽 위 (바탕 없이 아이콘과 글자만, 기본값이면 비활성화)
                  TextButton.icon(
                      style: TextButton.styleFrom(foregroundColor: cs.onSurface, padding: const EdgeInsets.symmetric(horizontal: 10)),
                      icon: const Icon(Icons.restart_alt_rounded, size: 20),
                      onPressed: (_sortBy == 'name' && _sortAsc && _sortRemember)
                          ? null
                          : () async {
                              final ok = await confirmResetDialog(
                                ctx,
                                title: _tr('설정 초기화', 'Reset Settings', '重置设置', '設定をリセット'),
                                message: _tr('현재 설정을 기본값으로 되돌릴까요?', 'Reset the current settings to default?', '要将当前设置恢复为默认值吗？', '現在の設定を初期値に戻しますか？'),
                                cancelLabel: _tr('취소', 'Cancel', '取消', 'キャンセル'),
                                resetLabel: _tr('초기화', 'Reset', '重置', 'リセット'),
                              );
                              if (!ok) return;
                              reset(setSheet);
                            },
                      label: Text(_tr('초기화', 'Reset', '重置', 'リセット'), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                    ),
                ]),
                const SizedBox(height: 10),
                byRow('name', _tr('이름', 'Name', '名称', '名前')),
                orders(true),
                Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.5)),
                byRow('date', _tr('파일 추가 날짜', 'Date added', '添加日期', '追加日')),
                orders(false),
                const SizedBox(height: 4),
                SettingToggle(
                  label: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_tr('정렬 기억하기', 'Remember sort', '记住排序', '並べ替えを記憶')),
                      const SizedBox(height: 2),
                      Text(
                        _tr('다시 열어도 이 정렬을 유지해요', 'Keeps this order when you reopen the app', '重新打开后仍保持此排序', '再度開いてもこの並べ替えを保ちます'),
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w400, color: cs.onSurfaceVariant),
                      ),
                    ],
                  ),
                  selected: _sortRemember,
                  onSelected: (v) {
                    setSheet(() => _sortRemember = v);
                    apply();
                  },
                ),
              ],
            ),
          );
    }

    if (!StorageService.simpleStyle) {
      // 기본 스타일: 밑에서 올라오는 창
      // 앱 설정 창처럼 아래로 끌어 내릴 수 있음
      await showPullSheet<void>(
        context,
        sheetAnimationStyle: Anim.off.value ? AnimationStyle.noAnimation : null,
        builder: (ctx, scroll, physics) => SingleChildScrollView(
          controller: scroll,
          physics: physics,
          child: SafeArea(top: false, child: StatefulBuilder(builder: (ctx, setSheet) => sheet(ctx, setSheet, true))),
        ),
      );
    } else {
      // 와이드 스타일: 컴팩트와 같은 내용을 화면 가운데 창으로
      await showViewerDialog<void>(
        context,
        (ctx) => Center(
          child: viewerPanel(
            ctx,
            color: Theme.of(ctx).colorScheme.surfaceContainerLow,
            elevation: 6,
            width: math.min(460, MediaQuery.sizeOf(ctx).width - 40),
            child: SingleChildScrollView(child: StatefulBuilder(builder: (ctx, setSheet) => sheet(ctx, setSheet, false))),
          ),
        ),
      );
    }
  }

  /// 북마크한 파일 먼저, 그다음 고른 정렬 (이름 / 추가 날짜)
  int _libCompare(File a, File b, Set<String> favs) {
    final aFav = favs.contains(a.path), bFav = favs.contains(b.path);
    if (aFav != bFav) return aFav ? -1 : 1;
    String nameOf(File f) => f.path.split(Platform.pathSeparator).last;
    int c;
    if (_sortBy == 'date') {
      c = (_addedDates[a.path] ?? 0).compareTo(_addedDates[b.path] ?? 0);
      if (c == 0) c = LibraryNav.naturalCompare(nameOf(a), nameOf(b));
    } else {
      c = LibraryNav.naturalCompare(nameOf(a), nameOf(b));
    }
    return _sortAsc ? c : -c;
  }

  /// 파일 아래 작은 글: [그룹] • 마지막으로 읽은 쪽(6/983)
  String _fileMetaText(String path, String grpDisplay, bool showGroup) {
    final parts = <String>[];
    if (showGroup) parts.add('[$grpDisplay]');
    if (!_hidePageCount) {
      final p = _pageLabelText(path);
      if (p.isNotEmpty) parts.add(p);
    }
    return parts.join('  •  ');
  }
  bool _hideThumbnails = false; // 표지형: 표지 그림 끄기 (아이콘만)
  Map<String, String> _customCovers = {}; // 사용자가 고른 표지
  String _bookshelfViewMode = 'list'; // 기본값: 'list' (목록형)
  static final Map<String, ImageProvider> _globalThumbMemoryCache = {};
  final Map<String, ValueNotifier<ImageProvider?>> _thumbNotifiers = {};
  final Set<String> _thumbnailGeneratingPaths = {};
  final Set<String> _noCoverPaths = {}; // 표지 그림이 없는 EPUB·CBZ (이번 실행 동안 다시 찾지 않음)

  bool _isSelectionMode = false;
  final Set<String> _selectedFilePaths = {};
  final ScrollController _bookshelfScrollController = ScrollController();
  final Map<String, GlobalKey> _fileRowKeys = {};
  bool _isDragSelecting = false;
  bool _dragTargetSelectState = true;
  String? _lastDragTouchedPath;
  final Map<int, Offset> _activeBookshelfPointers = {};
  Timer? _dragEdgeScrollTimer;
  Offset? _lastDragGlobalPos;

  // 메모장(.txt), 워드(.docx, .doc), 한글(.hwpx, .hwp), 파워포인트(.pptx, .ppt)도 열람 (모두 기기 안에서 처리)
  static const _supportedExts = [
    'epub', 'txt', 'pdf', 'cbz',
    'docx', 'doc', 'hwpx', 'hwp', 'pptx', 'ppt', 'xlsx', 'xlsm', 'xls',
  ];

  /// 글 문서(리더 화면에서 여는 형식)
  static const _readerExts = ['epub', 'txt', 'docx', 'doc', 'hwpx', 'hwp', 'pptx', 'ppt', 'xlsx', 'xlsm', 'xls'];

  String? _findFileRowPathAtGlobalPos(Offset globalPos) {
    for (final entry in _fileRowKeys.entries) {
      final ctx = entry.value.currentContext;
      if (ctx == null) continue;
      final box = ctx.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize || !box.attached) continue;
      final topLeft = box.localToGlobal(Offset.zero);
      final rect = topLeft & box.size;
      if (rect.contains(globalPos)) {
        return entry.key;
      }
    }
    return null;
  }

  void _applyDragSelectionAtGlobalPos(Offset globalPos) {
    final hitPath = _findFileRowPathAtGlobalPos(globalPos);
    if (hitPath != null && hitPath != _lastDragTouchedPath) {
      _lastDragTouchedPath = hitPath;
      setState(() {
        if (_dragTargetSelectState) {
          _selectedFilePaths.add(hitPath);
        } else {
          _selectedFilePaths.remove(hitPath);
        }
      });
    }
    // 손가락이 화면 위/아래 가장자리에 머무는 동안 일정 속도로 부드럽게 자동 스크롤
    _lastDragGlobalPos = globalPos;
    _dragEdgeScrollTimer ??= Timer.periodic(const Duration(milliseconds: 16), (t) {
      final g = _lastDragGlobalPos;
      if (!mounted || !_isDragSelecting || g == null || !_bookshelfScrollController.hasClients) {
        t.cancel();
        _dragEdgeScrollTimer = null;
        return;
      }
      final screenH = MediaQuery.of(context).size.height;
      double step = 0.0;
      if (g.dy < 160) {
        step = -(2.0 + 18.0 * ((160 - g.dy) / 160).clamp(0.0, 1.0));
      } else if (g.dy > screenH - 120) {
        step = 2.0 + 18.0 * ((g.dy - (screenH - 120)) / 120).clamp(0.0, 1.0);
      }
      if (step == 0.0) return;
      final pos = _bookshelfScrollController.position;
      final double target = (pos.pixels + step).clamp(pos.minScrollExtent, pos.maxScrollExtent).toDouble();
      if (target != pos.pixels) {
        _bookshelfScrollController.jumpTo(target);
        final hitPath = _findFileRowPathAtGlobalPos(g);
        if (hitPath != null && hitPath != _lastDragTouchedPath) {
          _lastDragTouchedPath = hitPath;
          setState(() {
            if (_dragTargetSelectState) {
              _selectedFilePaths.add(hitPath);
            } else {
              _selectedFilePaths.remove(hitPath);
            }
          });
        }
      }
    });
  }

  String _tr(String ko, String en, String zh, String ja) =>
      AppI18n.t(widget.appLang, ko: ko, en: en, zh: zh, ja: ja);

  // ── 새로 고침: 목록·표지를 맨 위에서 아래로 당기면 서재를 다시 읽음 (기본·심플 스타일 모두) ──
  bool _refreshing = false;

  Future<void> _refreshLibrary() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await _loadLibrary();
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  /// 목록·표지를 맨 위에서 아래로 당기면 새로 고침 (고르는 중에는 끔)
  Widget _withPullRefresh(Widget child) {
    if (_isSelectionMode) return child;
    return RefreshIndicator(
      color: AppColors.onSig(context),
      backgroundColor: AppColors.of(context),
      onRefresh: _refreshLibrary,
      child: child,
    );
  }

  /// 목록형 카드를 미는 중인 방향 (파일마다, 밀지 않을 때는 null)
  final Map<String, ValueNotifier<DismissDirection?>> _swipeDirs = {};
  ValueNotifier<DismissDirection?> _swipeDirOf(String path) => _swipeDirs.putIfAbsent(path, () => ValueNotifier<DismissDirection?>(null));

  /// 목록형 카드를 밀 때 뒤에 보이는 색 (카드와 같은 자리·같은 둥근 모양)
  Widget _listCardBack({required Color color, required Alignment alignment, required Widget child}) => Container(
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(14)),
        alignment: alignment,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: child,
      );

  String _localizeGroupName(String g) {
    if (g == '전체') return _tr('내 서재', 'My Library', '我的书架', 'マイライブラリ'); // 모든 파일 (저장 이름은 '전체' 그대로)
    if (g == '미분류') return _tr('미분류', 'Uncategorized', '未分类', '未分類');
    return g;
  }

  String _formatDisplayFileName(String rawFileName) {
    if (!_hideFileExtension) return rawFileName;
    final dotIdx = rawFileName.lastIndexOf('.');
    if (dotIdx > 0) {
      return rawFileName.substring(0, dotIdx);
    }
    return rawFileName;
  }

  @override
  void initState() {
    super.initState();
    _loadLibrary().then((_) => _takeExternalFile());
    StorageService.listSwipeOff.addListener(_onListSwipeSetting);
    StorageService.appStyle.addListener(_onAppStyle);
    // 다른 앱에서 '연결 앱'으로 이 앱을 골라 연 파일 (앱이 이미 켜져 있을 때 알림이 옴)
    _openFileChannel.setMethodCallHandler((call) async {
      if (call.method == 'ping') _takeExternalFile();
      return null;
    });
    _maybePromptGuide();
  }

  @override
  void didUpdateWidget(covariant BookshelfScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.splashDone && !oldWidget.splashDone) {
      _maybePromptGuide();
      _maybeShowUpdateNotes();
    }
  }

  bool _guidePromptQueued = false;
  bool _updateNotesQueued = false;

  void _maybeShowUpdateNotes() {
    if (!widget.splashDone || _updateNotesQueued) return;
    // 이미 설치되어 있던 이전 버전에서 새 버전으로 업데이트한 경우에만 표시
    if (StorageService.lastSeenAppVersion == null ||
        StorageService.lastSeenAppVersion == StorageService.currentAppVersion) {
      return;
    }
    _updateNotesQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await StorageService.markAppVersionSeen();
      if (!mounted) return;
      final cs = Theme.of(context).colorScheme;
      final Color sig = AppColors.of(context);
      final List<String> notes = [
        _tr('스크롤·슬라이드 모드 바깥 여백과 배경색을 통일하고, 상단바 이동에 맞춰 페이지가 함께 움직이도록 개선',
            'Unified outer margins and background colors across scroll/slide modes, with pages moving smoothly alongside the top bar',
            '统一滚动与滑动模式的外边距和背景色，并使页面随顶部栏平滑联动',
            'スクロール・スライドモードの外余白と背景色を統一し、上部バーに合わせてページが連動するよう改善'),
        _tr('메모 도구에 모든 메모 숨기기 기능을 추가하고, 워드 스크롤 편집 후 사진 표시 및 줌 아웃 버벅임을 수정',
            'Added Hide All Memos to memo tools and fixed Word scroll-mode image display & pinch-zoom stutter after editing',
            '在笔记工具中新增隐藏所有笔记功能，并修复 Word 滚动模式编辑后图片显示与缩放卡顿问题',
            'メモツールにすべてのメモを隠す機能を追加し、Wordスクロール編集後の画像表示とズームのカクつきを修正'),
        _tr('도구 설정에 메모·편집 도구 순서 변경과 4단 미리보기를 추가하고, 상단바 단추를 개수 제한 없이 슬라이드할 수 있게 개선',
            'Added memo/edit tool reordering with 4-bar preview in Tool Settings and unlimited horizontal-scrolling top bar buttons',
            '在工具设置中新增笔记与编辑工具排序及四栏预览，并支持顶部栏按钮无限添加与横向滑动',
            'ツール設定にメモ・編集ツールの並べ替えと4段プレビューを追加し、上部バーのボタンを無制限でスライド可能に改善'),
        _tr('설정창 하위 메뉴를 인라인 펼침 방식으로 개편하고, 잠금 초기화·가이드·상단 단일 알림을 정비',
            'Redesigned settings submenus with inline top-scroll expansion, added Lock Reset, updated Guide screens and unified top alerts',
            '将设置子菜单改版为顶部联动内联展开样式，新增锁定重置、更新指南并统一顶部单条提示',
            '設定のサブメニューを上端連動のインライン展開に変更し、ロック初期化・ガイド・上部単一通知を整備'),
        _tr('PDF·이미지 합치기를 순서 드래그와 결과 미리보기를 지원하는 전용 화면으로 전면 개편',
            'Redesigned PDF & Image Merge into a dedicated screen with drag-to-reorder handles and live output file preview',
            '将 PDF 与图片合并全面改版为支持拖动排序与结果预览的专用界面',
            'PDF・画像結合をドラッグ並べ替えと出力プレビュー対応の専用画面に全面刷新'),
        _tr('시작 화면 애니메이션을 리뉴얼하고 3가지 이리 애니메이션 랜덤 재생 추가',
            'Refreshed the splash screen animation and added 3 randomized mascot animations',
            '焕新启动画面动画并新增 3 种随机播放动画',
            '起動画面アニメーションを刷新し、3種類のランダム再生を追加'),
      ];
      await showCenterDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                decoration: BoxDecoration(color: sig, borderRadius: BorderRadius.circular(10)),
                child: Text(
                  'v${StorageService.currentAppVersion}',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Colors.white, shadows: AppColors.whiteTextShadows),
                ),
              ),
              const SizedBox(height: 8),
              Text(_tr('업데이트 내역', "What's New", '更新内容', 'アップデート内容'), style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final item in notes)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('• ', style: TextStyle(fontWeight: FontWeight.w800, color: sig)),
                      Expanded(child: Text(item, style: TextStyle(fontSize: 14, height: 1.45, color: cs.onSurface))),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(_tr('확인', 'OK', '确定', 'OK')),
            ),
          ],
        ),
      );
    });
  }

  void _maybePromptGuide() {
    if (!widget.splashDone || _guidePromptQueued || StorageService.guidePromptShown) return;
    _guidePromptQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || StorageService.guidePromptShown) return;
      await StorageService.markGuidePromptShown();
      if (!mounted) return;
      final bool? openGuide = await showCenterDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(_tr('처음이신가요?', 'New here?', '初次使用吗？', '初めてですか？'), style: const TextStyle(fontWeight: FontWeight.w800)),
          content: Text(_tr(
            '가이드에서 앱의 모든 사용법을 한눈에 볼 수 있어요',
            'You can view all instructions for the app at a glance in the Guide',
            '可以在指南中一目了然地查看应用的全部使用方法',
            'ガイドでアプリのすべての使い方をひと目で見られます',
          )),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(_tr('나중에', 'Later', '稍后', 'あとで'))),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.of(ctx)),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(
                _tr('가이드 보기', 'View Guide', '查看指南', 'ガイドを見る'),
                style: TextStyle(color: AppColors.onSig(ctx), fontWeight: FontWeight.w700, shadows: AppColors.sigShadows(ctx)),
              ),
            ),
          ],
        ),
      );
      if (openGuide == true && mounted) {
        await Navigator.of(context).push(PushAsideRoute(builder: (_) => ButtonGuideScreen(appLang: widget.appLang)));
      }
    });
  }

  static const MethodChannel _openFileChannel = MethodChannel('ebook_reader/open_file');
  bool _takingExternal = false;

  /// 파일 앞부분을 보고 형식을 알아냄 (모르면 null)
  Future<String?> _sniffFileType(File f) async {
    try {
      final raf = await f.open();
      final head = await raf.read(8);
      await raf.close();
      if (head.length >= 4 && head[0] == 0x25 && head[1] == 0x50 && head[2] == 0x44 && head[3] == 0x46) return 'pdf';
      if (head.length >= 2 && head[0] == 0x50 && head[1] == 0x4B) {
        // ZIP으로 묶인 형식: 안에 든 파일 이름으로 구별
        final input = InputFileStream(f.path);
        final archive = ZipDecoder().decodeBuffer(input);
        final List<String> names = [for (final ArchiveFile e in archive.files) e.name];
        final mimetype = archive.findFile('mimetype');
        final String mt = mimetype == null ? '' : String.fromCharCodes(mimetype.content as List<int>).trim();
        await input.close();
        if (mt == 'application/epub+zip') return 'epub';
        if (mt.contains('hwp') || names.any((n) => n.startsWith('Contents/'))) return 'hwpx';
        if (names.any((n) => n.startsWith('word/'))) return 'docx';
        if (names.any((n) => n.startsWith('xl/'))) return 'xlsx';
        if (names.any((n) => n.startsWith('ppt/'))) return 'pptx';
        if (names.isNotEmpty && names.every((n) => n.endsWith('/') || RegExp(r'\.(jpe?g|png|webp|gif)$', caseSensitive: false).hasMatch(n))) return 'cbz';
      }
    } catch (_) {}
    return null;
  }

  /// 연결 앱으로 받은 파일: 서재에 넣고(같은 파일이 있으면 그것을) 바로 엶
  Future<void> _takeExternalFile() async {
    if (_takingExternal || !mounted) return;
    _takingExternal = true;
    try {
      final String? path = await _openFileChannel.invokeMethod<String>('take').catchError((_) => null);
      if (path == null || !mounted) return;
      if (path.isEmpty) {
        // 보낸 앱이 읽기 허락 없이 파일 경로만 넘긴 경우 (옛날 파일 관리자 등)
        _showNotice(_tr('실패', 'Failed', '失败', '失敗'));
        return;
      }
      File src = File(path);
      if (!await src.exists()) return;
      String name = src.path.split(Platform.pathSeparator).last;
      String ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
      // 이름에 형식이 없거나 모르는 형식이면 파일 내용으로 알아봄 (PDF·EPUB·워드·한글·엑셀·PPT·만화)
      if (!_supportedExts.contains(ext)) {
        final sniffed = await _sniffFileType(src);
        if (sniffed != null) {
          final base = name.contains('.') ? name.substring(0, name.lastIndexOf('.')) : name;
          final renamed = File('${src.parent.path}/$base.$sniffed');
          src = await src.rename(renamed.path);
          name = '$base.$sniffed';
          ext = sniffed;
        }
      }
      if (!_supportedExts.contains(ext)) {
        _showNotice(_tr('미지원 형식', 'Unsupported format', '不支持的格式', '非対応形式'));
        return;
      }
      final appDir = await getApplicationDocumentsDirectory();
      final int len = await src.length();
      final String base = name.substring(0, name.length - ext.length - 1);
      File target = File('${appDir.path}/$name');
      int n = 2;
      // 같은 이름·같은 크기면 이미 넣어 둔 파일, 이름만 같으면 '(2)'처럼 새 이름으로
      while (await target.exists() && await target.length() != len) {
        target = File('${appDir.path}/$base ($n).$ext');
        n++;
      }
      if (!await target.exists()) {
        await src.copy(target.path);
        await StorageService.setBookGroup(target.path, '미분류');
        await _loadLibrary();
      }
      try {
        await src.delete();
      } catch (_) {}
      if (!mounted) return;
      // 서재로 돌아오면 [전체]에서 새 파일이 보이게
      setState(() {
        _selectedGroup = '전체';
        _favoritesOnly = false;
      });
      // 다른 파일을 보던 중이면 서재로 돌아와서 엶
      Navigator.of(context).popUntil((r) => r.isFirst);
      await _openFile(target);
    } finally {
      _takingExternal = false;
    }
  }

  void _onListSwipeSetting() {
    if (mounted) setState(() {});
  }

  ValueNotifier<ImageProvider?> _getThumbNotifier(String bookPath) {
    return _thumbNotifiers.putIfAbsent(
      bookPath,
      () => ValueNotifier<ImageProvider?>(_globalThumbMemoryCache[bookPath]),
    );
  }

  void _cacheThumbnailFromFileSync(String bookPath, String thumbPath, {bool isRawOriginalImage = false}) {
    if (_globalThumbMemoryCache.containsKey(bookPath)) {
      _getThumbNotifier(bookPath).value = _globalThumbMemoryCache[bookPath];
      return;
    }
    try {
      final f = File(thumbPath);
      if (!f.existsSync()) return;
      // 표지는 화면에 작게 보이므로 작은 크기로 풀어 둔다 (큰 그림을 통째로 풀면 목록·화면 전환이 버벅임).
      // 파일은 백그라운드에서 읽는다. 표지를 새로 만든 경우를 위해 예전 그림 캐시는 비운다.
      if (!isRawOriginalImage && f.lengthSync() < 64) return;
      final ImageProvider provider = ResizeImage(FileImage(f), width: isRawOriginalImage ? 360 : 420, allowUpscaling: false);
      provider.evict().catchError((_) => false);
      _globalThumbMemoryCache[bookPath] = provider;
      _getThumbNotifier(bookPath).value = provider;
      if (mounted) {
        precacheImage(provider, context).catchError((_) {});
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    StorageService.listSwipeOff.removeListener(_onListSwipeSetting);
    StorageService.appStyle.removeListener(_onAppStyle);
    _searchCurve.dispose();
    _searchAnim.dispose();
    _listAnim.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _dragEdgeScrollTimer?.cancel();
    for (final notifier in _thumbNotifiers.values) {
      notifier.dispose();
    }
    _bookshelfScrollController.dispose();
    super.dispose();
  }


  Future<Directory> _getTrashDirectory() async {
    final appDir = await getApplicationDocumentsDirectory();
    final trashDir = Directory('${appDir.path}/.trash_bin');
    if (!await trashDir.exists()) {
      await trashDir.create(recursive: true);
    }
    return trashDir;
  }

  Future<void> _loadLibrary() async {
    final dir = await getApplicationDocumentsDirectory();
    final trashDir = await _getTrashDirectory();
    // 폴더 목록 읽기는 따로(백그라운드)에서: 파일·표지가 많아도 화면 전환이 버벅이지 않게
    final listed = await _listLibraryFolders(dir.path, trashDir.path, '${dir.path}/.thumbnails');

    final entities = <FileSystemEntity>[for (final p in listed.files) File(p)];
    final files = <File>[];

    for (final e in entities) {
      if (e is File) {
        final lower = e.path.toLowerCase();
        if (lower.endsWith('_translated.epub') ||
            lower.endsWith('.converted.epub') ||
            lower.endsWith('_converted.epub')) continue;
        final ext = lower.split('.').last;
        if (_supportedExts.contains(ext)) {
          files.add(e);
        }
      }
    }

    final trashEntities = <FileSystemEntity>[for (final p in listed.trash) File(p)];
    final trashed = <File>[];
    for (final e in trashEntities) {
      if (e is File) {
        trashed.add(e);
      }
    }

    final favs = await StorageService.getFavoriteBooks();
    final hideExt = await StorageService.getHideFileExtension();
    final hideGroup = await StorageService.getHideGroupName();
    final hideThumbs = await StorageService.getHideThumbnails();

    await StorageService.loadListSwipeOff();
    final covers = await StorageService.getCustomCovers();
    final viewMode = await StorageService.getBookshelfViewMode();
    final hidePages = await StorageService.getHidePageCount();
    // 파일 추가 날짜: 처음 보는 파일은 지금 파일 시각으로 정해 저장 (이후 그대로)
    final dates = await StorageService.getAddedDates();
    bool datesChanged = false;
    for (final f in files) {
      if (dates.containsKey(f.path)) continue;
      int ms;
      try {
        ms = f.statSync().modified.millisecondsSinceEpoch;
      } catch (_) {
        ms = DateTime.now().millisecondsSinceEpoch;
      }
      dates[f.path] = ms;
      datesChanged = true;
    }
    if (datesChanged) await StorageService.setAddedDates(dates);
    _addedDates = dates;
    if (!_sortLoaded) {
      final (by, asc, remember) = await StorageService.getLibrarySort();
      _sortBy = by;
      _sortAsc = asc;
      _sortRemember = remember;
      _sortLoaded = true;
    }

    files.sort((a, b) => _libCompare(a, b, favs));

    trashed.sort((a, b) => LibraryNav.naturalCompare(
          a.path.split(Platform.pathSeparator).last,
          b.path.split(Platform.pathSeparator).last,
        ));

    final groups = await StorageService.getGroups();
    final grpMap = <String, String>{};
    final pageMap = <String, String>{};

    for (final f in files) {
      grpMap[f.path] = await StorageService.getBookGroup(f.path);
      final lbl = await StorageService.getPageLabel(f.path);
      if (lbl != null) pageMap[f.path] = lbl;
    }

    // 디스크에 이미 생성되어 있는 썸네일 바이트(MemoryImage)를 setState 전에 동기식으로 즉시 메모리에 고정하여 스크롤 시 재로딩 원천 차단
    final thumbDir = Directory('${dir.path}/.thumbnails');
    final Map<String, String> existingThumbBySafeKey = {};
    final Map<String, String> existingDocThumbBySafeKey = {}; // 한글·워드 표지 (흐린 옛 표지와 구분)
    final Map<String, String> existingSlideThumbBySafeKey = {}; // 슬라이드 표지 (흰 화면으로 찍힌 옛 표지와 구분)
    final Map<String, String> existingEpubThumbBySafeKey = {}; // EPUB 표지 (책에 적힌 표지만, 옛 '첫 그림' 표지와 구분)
    for (final entity in <FileSystemEntity>[for (final p in listed.thumbs) File(p)]) {
      if (entity is File) {
        final name = entity.path.split(Platform.pathSeparator).last;
        if (name.startsWith('thumb_v36_') && name.endsWith('.jpg')) {
          final k = name.substring('thumb_v36_'.length, name.length - 4);
          existingThumbBySafeKey[k] = entity.path;
        } else if ((name.startsWith('thumb_d2_') || name.startsWith('thumb_d3_')) && name.endsWith('.jpg')) {
          final k = name.substring('thumb_d2_'.length, name.length - 4);
          // 한글(HWP)은 깨져 보이던 옛 표지(d2) 대신 다시 그린 표지(d3)만 씀
          if (name.startsWith('thumb_d3_')) {
            existingDocThumbBySafeKey[k] = entity.path;
          } else {
            existingDocThumbBySafeKey.putIfAbsent(k, () => entity.path);
          }
        } else if (name.startsWith('thumb_s3_') && name.endsWith('.jpg')) {
          final k = name.substring('thumb_s3_'.length, name.length - 4);
          existingSlideThumbBySafeKey[k] = entity.path;
        } else if (name.startsWith('thumb_e1_') && name.endsWith('.jpg')) {
          final k = name.substring('thumb_e1_'.length, name.length - 4);
          existingEpubThumbBySafeKey[k] = entity.path;
        } else if (name.startsWith('thumb_hq26_') && name.endsWith('.jpg')) {
          final parts = name.split('_');
          if (parts.length >= 3) {
            existingThumbBySafeKey.putIfAbsent(parts[2], () => entity.path);
          }
        }
      }
    }

    for (final f in files) {
      final path = f.path;
      if (_globalThumbMemoryCache.containsKey(path)) {
        _getThumbNotifier(path).value = _globalThumbMemoryCache[path];
        continue;
      }
      final ext = path.split('.').last.toLowerCase();
      // 사용자가 고른 표지가 있으면 그것
      final custom = covers[path];
      if (custom != null && File(custom).existsSync()) {
        _cacheThumbnailFromFileSync(path, custom, isRawOriginalImage: true);
        continue;
      }
      final safeKey = path.hashCode.toUnsigned(32).toString();
      final existingThumbPath = (ext == 'pptx' || ext == 'ppt')
          ? existingSlideThumbBySafeKey[safeKey]
          : ext == 'epub'
              ? existingEpubThumbBySafeKey[safeKey]
              : DocThumbnailService.supportedExts.contains(ext)
              // 한글(HWP)은 깨져 보이던 옛 표지(d2)는 쓰지 않고 다시 그림(d3)
              ? ((ext == 'hwp' && !(existingDocThumbBySafeKey[safeKey]?.contains('thumb_d3_') ?? false)) ? null : existingDocThumbBySafeKey[safeKey])
              : existingThumbBySafeKey[safeKey];
      if (existingThumbPath != null) {
        _cacheThumbnailFromFileSync(path, existingThumbPath);
        if (DocThumbnailService.supportedExts.contains(ext)) _noteDocThumbQuality(path, existingThumbPath);
      }
    }

    if (mounted) {
      setState(() {
        _allBooks = files;
        _trashedBooks = trashed;
        _groups = groups;
        _favoritePaths = favs;
        _hideFileExtension = hideExt;
        _hideGroupName = hideGroup;
        _hidePageCount = hidePages;
        _hideThumbnails = hideThumbs;
        _customCovers = covers;
        _bookshelfViewMode = viewMode;
        if (!_groups.contains(_selectedGroup)) {
          _selectedGroup = '전체';
        }
        _bookGroupMap = grpMap;
        _bookPageLabelMap = pageMap;
        _selectedFilePaths.removeWhere((p) => !_allBooks.any((f) => f.path == p));
        if (_selectedFilePaths.isEmpty) {
          _isSelectionMode = false;
        }
      });
      for (final f in files) {
        if (!_globalThumbMemoryCache.containsKey(f.path) || _wantsSharpDocThumb(f.path)) {
          _ensureBookThumbnail(f, thumbDir.path);
        }
      }
      // 열어 보지 않은 파일도 전체 쪽 수를 세어 '(1/전체)'로 (한 번 세면 저장해 두고 다시 세지 않음)
      for (final f in files) {
        if (pageMap.containsKey(f.path)) continue;
        PageCountService.ensureLabel(f.path).then((lbl) {
          if (lbl != null && mounted) setState(() => _bookPageLabelMap[f.path] = lbl);
        });
      }
    }
  }

  /// 한글·워드 표지를 화면 밖에서 그리다 실패한 파일 (앱을 다시 켤 때까지 다시 시도하지 않음)
  static final Set<String> _docThumbFailed = {};

  /// 파일 안의 작은 미리보기 그림으로 임시 표지를 쓴 한글·워드 (표지형 보기에서 첫 페이지를 다시 그림)
  static final Set<String> _docThumbLowRes = {};

  void _noteDocThumbQuality(String bookPath, String thumbPath) {
    if (File('$thumbPath.low').existsSync()) {
      _docThumbLowRes.add(bookPath);
    } else {
      _docThumbLowRes.remove(bookPath);
    }
  }

  bool _wantsSharpDocThumb(String bookPath) =>
      _bookshelfViewMode == 'grid' && _docThumbLowRes.contains(bookPath) && !_docThumbFailed.contains(bookPath);

  /// 각 파일의 가장 첫 페이지를 초고속 네이티브 스레드 풀에서 썸네일 이미지로 생성 및 MemoryImage로 영구 고정
  Future<void> _ensureBookThumbnail(File file, [String? cachedThumbDirPath]) async {
    final path = file.path;
    if (_globalThumbMemoryCache.containsKey(path) && !_wantsSharpDocThumb(path)) return;
    if (_thumbnailGeneratingPaths.contains(path)) return;
    _thumbnailGeneratingPaths.add(path);

    try {
      final custom = _customCovers[path];
      if (custom != null && File(custom).existsSync()) {
        _cacheThumbnailFromFileSync(path, custom, isRawOriginalImage: true);
        return;
      }
      final ext = path.split('.').last.toLowerCase();

      final String thumbDirPath = cachedThumbDirPath ??
          '${(await getApplicationDocumentsDirectory()).path}/.thumbnails';
      final safeKey = path.hashCode.toUnsigned(32).toString();
      final bool isDocType = DocThumbnailService.supportedExts.contains(ext);
      final bool isSlideType = ext == 'pptx' || ext == 'ppt';
      final thumbPath = isSlideType
          ? '$thumbDirPath/thumb_s3_$safeKey.jpg'
          : isDocType
              ? (ext == 'hwp' ? '$thumbDirPath/thumb_d3_$safeKey.jpg' : '$thumbDirPath/thumb_d2_$safeKey.jpg')
              : ext == 'epub'
                  ? '$thumbDirPath/thumb_e1_$safeKey.jpg'
                  : '$thumbDirPath/thumb_v36_$safeKey.jpg';
      final thumbFile = File(thumbPath);

      if (thumbFile.existsSync() && thumbFile.lengthSync() > 64) {
        _cacheThumbnailFromFileSync(path, thumbPath);
        // 작은 미리보기로 임시 표지를 쓴 한글·워드는 표지형 보기에서 첫 페이지를 다시 선명하게 그린다
        if (isDocType) _noteDocThumbQuality(path, thumbPath);
        if (!isDocType || !_wantsSharpDocThumb(path)) return;
      }
      if (ext == 'pdf') {
        final rendered = await _pdfChannel.invokeMethod<String>(
          'renderPdfFirstPageThumbnail',
          {
            'filePath': path,
            'outPath': thumbPath,
            'maxWidth': 420,
          },
        );
        if (rendered != null) {
          _cacheThumbnailFromFileSync(path, rendered);
          return;
        }
      } else if (DocThumbnailService.supportedExts.contains(ext)) {
        // 한글·워드: 파일 안의 미리보기 그림 → 없으면 (표지형 보기일 때만) 첫 페이지를 화면 밖에서 그림
        if (_docThumbFailed.contains(path)) return;
        final bool allowRender = _bookshelfViewMode == 'grid';
        final ok = await DocThumbnailService.make(path, thumbPath, allowRender: allowRender);
        if (ok) {
          _globalThumbMemoryCache.remove(path); // 임시(흐린) 표지를 새 표지로 바꾼다
          _cacheThumbnailFromFileSync(path, thumbPath);
          _noteDocThumbQuality(path, thumbPath);
          return;
        }
        if (allowRender) _docThumbFailed.add(path);
      } else if (ext == 'cbz' || ext == 'epub') {
        if (_noCoverPaths.contains(path)) return;
        final rendered = await _pdfChannel.invokeMethod<String>(
          'extractArchiveFirstImageThumbnail',
          {
            'filePath': path,
            'outPath': thumbPath,
            'maxWidth': 420,
          },
        );
        if (rendered != null) {
          _cacheThumbnailFromFileSync(path, rendered);
          return;
        }
        _noCoverPaths.add(path); // 표지 없음: 파일 아이콘으로 보여 주고 다시 찾지 않음
      }
    } catch (_) {
    } finally {
      _thumbnailGeneratingPaths.remove(path);
    }
  }

  /// 파일 고르기: 고른 파일을 앱으로 가져오는 동안(파일이 많으면 오래 걸림) 안내 창을 띄운다
  Future<FilePickerResult?> _pickFilesWithNotice({
    FileType type = FileType.any,
    bool allowMultiple = false,
    List<String>? allowedExtensions,
  }) async {
    bool shown = false;
    void hide() {
      if (!shown || !mounted) return;
      shown = false;
      Navigator.of(context, rootNavigator: true).pop();
    }

    try {
      return await FilePicker.platform.pickFiles(
        type: type,
        allowMultiple: allowMultiple,
        allowedExtensions: allowedExtensions,
        onFileLoading: (status) {
          if (status == FilePickerStatus.picking && !shown && mounted) {
            shown = true;
            showPopDialog<void>(
              context: context,
              barrierDismissible: false,
              useRootNavigator: true,
              builder: (ctx) => PopScope(
                canPop: false,
                child: AlertDialog(
                  // 위아래 여백을 똑같이 → 문구가 네모칸 한가운데에
                  contentPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
                  content: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
                      const SizedBox(width: 18),
                      Flexible(
                        child: Text(
                          _tr(
                            '파일을 불러오는 중...\n시간이 조금 걸릴 수 있어요',
                            'Loading files...\nThis may take a moment',
                            '正在读取文件...\n可能需要一点时间',
                            'ファイルを読み込み中...\n少し時間がかかることがあります',
                          ),
                          style: const TextStyle(fontSize: 14, height: 1.4, leadingDistribution: TextLeadingDistribution.even),
                          textHeightBehavior: const TextHeightBehavior(applyHeightToFirstAscent: false, applyHeightToLastDescent: false),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          } else if (status == FilePickerStatus.done) {
            hide();
          }
        },
      );
    } finally {
      hide();
    }
  }

  Future<void> _pickAndImportFiles() async {
    final result = await _pickFilesWithNotice(
      type: FileType.any,
      allowMultiple: true,
    );

    if (result == null || result.files.isEmpty) return;

    final validPicked = result.files.where((pf) {
      if (pf.path == null) return false;
      final ext = pf.name.split('.').last.toLowerCase();
      return _supportedExts.contains(ext);
    }).toList();

    if (validPicked.isEmpty) {
      if (mounted) {
        _showNotice(_tr('미지원 형식', 'Unsupported format', '不支持的格式', '非対応形式'));
      }
      return;
    }

    final pdfPicked = validPicked.where((pf) {
      final ext = pf.name.split('.').last.toLowerCase();
      return ext == 'pdf';
    }).toList();

    if (pdfPicked.length >= 2 && pdfPicked.length == validPicked.length && mounted) {
      final action = await showPopDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(_tr('PDF ${pdfPicked.length}개 추가 방식 선택', 'Import ${pdfPicked.length} PDFs', '选择导入 ${pdfPicked.length} 个 PDF 的方式', 'PDF ${pdfPicked.length}個の追加方法を選択')),
          content: Text(
            _tr(
              '선택한 PDF 파일들을 하나로 합쳐서 단일 PDF 파일로 추가할까요?',
              'Would you like to merge the selected PDFs into a single PDF file?',
              '是否将所选 PDF 合并为单个 PDF 文件添加？',
              '選択したPDFを1つのPDFファイルに結合して追加しますか？',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'separate'),
              child: Text(_tr('개별 파일로 추가', 'Add Separately', '单独添加', '個別に追加')),
            ),
            ElevatedButton.icon(
              icon: const Icon(Icons.picture_as_pdf, size: 16),
              onPressed: () => Navigator.pop(ctx, 'merge_pdf'),
              label: Text(_tr('하나의 PDF로 합치기', 'Merge into One PDF', '合并为一个 PDF', '1つのPDFに結合')),
            ),
          ],
        ),
      );

      if (action == 'merge_pdf') {
        final paths = pdfPicked.map((e) => File(e.path!)).toList();
        await _createMergedPdfFromFiles(paths, deleteSourceAfter: false);
        return;
      }
    }

    final appDir = await getApplicationDocumentsDirectory();
    final importedFiles = <File>[];
    int alreadyIn = 0; // 이름·크기가 같은 파일이 이미 서재에 있어 넣지 않은 수

    for (final pf in validPicked) {
      if (pf.path == null) continue;
      final targetGrp = _selectedGroup == '전체' ? '미분류' : _selectedGroup;
      final existing = File('${appDir.path}/${pf.name}');
      try {
        if (await existing.exists() && await existing.length() == await File(pf.path!).length()) {
          alreadyIn++;
          continue;
        }
      } catch (_) {}
      final saved = await File(pf.path!).copy('${appDir.path}/${pf.name}');
      await StorageService.setBookGroup(saved.path, targetGrp);
      importedFiles.add(saved);
    }

    await _loadLibrary();
    if (mounted && importedFiles.isEmpty && alreadyIn > 0) {
      _showNotice(_tr('이미 있음', 'Already exists', '已存在', 'すでにあります'));
      return;
    }
    if (mounted) {
      final String msg = _tr('저장', 'Saved', '已保存', '保存');
      if (importedFiles.length == 1) {
        _showCreatedSnack(msg, importedFiles.first);
      } else {
        _showNotice(msg);
      }
    }
  }

  /// 형식 그룹의 파일 찾기: 기기 저장소에서 그 형식 파일을 모두 찾아 이 그룹에 넣음 (권한이 없으면 먼저 허용 받기)
  bool _groupScanBusy = false;
  Future<void> _scanFilesIntoGroup(String group, String ext) async {
    if (_groupScanBusy) return;
    const extsOf = {
      'pdf': ['pdf'],
      'epub': ['epub'],
      'txt': ['txt'],
      'docx': ['docx', 'doc'],
      'hwp': ['hwp', 'hwpx'],
      'pptx': ['pptx', 'ppt'],
      'xlsx': ['xlsx', 'xlsm', 'xls'],
      'cbz': ['cbz'],
    };
    final exts = extsOf[ext] ?? [ext];
    // 찾을 곳: 사용자가 등록한 폴더 (없으면 먼저 하나 고르게 함) — 저장소 전체 접근 권한 없이
    final folders = await ScanFolders.ensure(context, _tr);
    if (folders.isEmpty || !mounted) return;
    setState(() => _groupScanBusy = true);
    try {
      final groupLabel = _localizeGroupName(group);
      // 찾는 동안은 [파일 탐색] 단추가 도는 표시로 바뀜 (따로 알림은 띄우지 않음)
      // 너무 오래 걸리면 (폴더에 파일이 아주 많을 때) 20초에서 멈춤
      List<FoundFile> found;
      try {
        found = await ScanFolders.scan(folders, exts).timeout(const Duration(seconds: 20));
      } catch (e) {
        if (e is! TimeoutException) rethrow;
        if (mounted) {
          _showNotice(_tr('시간 초과', 'Timed out', '超时', 'タイムアウト'));
        }
        return;
      }
      final appDir = await getApplicationDocumentsDirectory();
      // 서재에 이미 있는 같은 형식 파일 (이름 기준) → 복사하지 않고 이 그룹으로만 옮김
      final library = <String, File>{for (final f in _allBooks) f.path.split('/').last: f};
      final seen = <String>{};
      final newFiles = <FoundFile>[];
      final inLibrary = <File>[];
      for (final f in found) {
        final name = f.name;
        if (name.isEmpty || name.contains('/') || !seen.add(name)) continue;
        final have = library[name];
        if (have != null) {
          if (await StorageService.getBookGroup(have.path) != group) inLibrary.add(have);
        } else {
          newFiles.add(f);
        }
      }
      for (final f in _allBooks) {
        final name = f.path.split('/').last;
        final e = name.contains('.') ? name.split('.').last.toLowerCase() : '';
        if (exts.contains(e) && seen.add(name) && await StorageService.getBookGroup(f.path) != group) inLibrary.add(f);
      }
      if (!mounted) return;
      if (newFiles.isEmpty && inLibrary.isEmpty) {
        _showNotice(_tr('새 파일 없음', 'No new files', '没有新文件', '新しいファイルなし'));
        return;
      }
      final n = newFiles.length + inLibrary.length;
      final ok = await showPopDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(_tr('파일 $n개를 찾았어요', 'Found $n file(s)', '找到 $n 个文件', 'ファイルが$n個見つかりました')),
          content: Text([
            _tr("'$groupLabel' 그룹에 모두 넣을까요?", "Put them all in '$groupLabel'?", "全部放入“$groupLabel”分组吗？", "「$groupLabel」グループにすべて入れますか？"),
            if (inLibrary.isNotEmpty)
              _tr('(서재에 있던 파일 ${inLibrary.length}개는 그룹만 옮겨요)', '(${inLibrary.length} file(s) already in the library will just be moved)', '（书架中已有的 ${inLibrary.length} 个文件只移动分组）', '（ライブラリにある${inLibrary.length}個はグループだけ移します）'),
          ].join('\n')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(_tr('취소', 'Cancel', '取消', 'キャンセル'))),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text(_tr('넣기', 'Add', '放入', '入れる'))),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      int added = 0;
      for (final f in inLibrary) {
        await StorageService.setBookGroup(f.path, group);
        added++;
      }
      for (final f in newFiles) {
        final dest = '${appDir.path}/${f.name}';
        if (await ScanFolders.copyTo(f, dest)) {
          await StorageService.setBookGroup(dest, group);
          added++;
        }
      }
      await _loadLibrary();
      if (!mounted) return;
      _showNotice(_tr('저장', 'Saved', '已保存', '保存'));
    } catch (e) {
      if (mounted) {
        _showNotice(_tr('실패', 'Failed', '失败', '失敗'));
      }
    } finally {
      if (mounted) setState(() => _groupScanBusy = false);
    }
  }

  Future<void> _createMangaBookFromImages(List<File> sourceImages) async {
    final now = DateTime.now();
    final dateStr = '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final rand4 = (1000 + math.Random().nextInt(9000)).toString();
    final defaultFileName = '파일_${dateStr}_$rand4';

    final titleController = TextEditingController(text: defaultFileName);
    bool sortByName = true;

    final confirmed = await showPopDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: Text(_tr('이미지 합치기', 'Merge Images', '合并图片', '画像結合')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: titleController,
                  decoration: InputDecoration(
                    labelText: _tr('파일 제목', 'File Title', '文件标题', 'ファイル名'),
                    suffixText: '.cbz',
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  _tr('합치는 순서 선택', 'Merge Order', '合并顺序', '結合順序の選択'),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                ),
                // 합치는 순서: 둘 중 하나 고르기
                RadioGroup<bool>(
                  groupValue: sortByName,
                  onChanged: (v) => setModalState(() => sortByName = v ?? true),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      RadioListTile<bool>(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(_tr('파일 이름 순서대로 합치기', 'Sort by Filename', '按文件名顺序合并', 'ファイル名順に結合'), style: const TextStyle(fontSize: 13)),
                        value: true,
                      ),
                      RadioListTile<bool>(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(_tr('파일을 선택한 순서대로 합치기', 'Keep Selected Order', '按选择顺序合并', '選択した順番通りに結合'), style: const TextStyle(fontSize: 13)),
                        value: false,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(_tr('취소', 'Cancel', '取消', 'キャンセル'))),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(_tr('확인', 'OK', '确定', 'OK')),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true || !mounted) return;

    final bookTitle = titleController.text.trim().isEmpty ? defaultFileName : titleController.text.trim();
    final orderedImages = List<File>.from(sourceImages);
    if (sortByName) {
      orderedImages.sort((a, b) => LibraryNav.naturalCompare(
            a.path.split(Platform.pathSeparator).last,
            b.path.split(Platform.pathSeparator).last,
          ));
    }

    int currentStep = 0;
    final int totalSteps = orderedImages.length + 1;
    String progressStatus = _tr('이미지 준비 중...', 'Preparing images...', '正在准备图片...', '画像を準備中...');
    StateSetter? progressSetState;

    showPopDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          progressSetState = setDialogState;
          final double ratio = totalSteps > 0 ? (currentStep / totalSteps).clamp(0.0, 1.0).toDouble() : 0.0;
          return AlertDialog(
            title: Text(_tr('이미지 합치는 중', 'Merging Images', '正在合并图片', '画像結合中')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(value: ratio),
                const SizedBox(height: 12),
                Text(
                  '${(ratio * 100).toStringAsFixed(0)}% ($currentStep / ${orderedImages.length})',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 6),
                Text(progressStatus, style: const TextStyle(fontSize: 12)),
              ],
            ),
          );
        },
      ),
    );

    await Future.delayed(const Duration(milliseconds: 50));

    final archive = Archive();
    for (int i = 0; i < orderedImages.length; i++) {
      final img = orderedImages[i];
      final fileName = img.path.split(Platform.pathSeparator).last;
      final ext = img.path.split('.').last.toLowerCase();

      progressSetState?.call(() {
        currentStep = i + 1;
        progressStatus = fileName;
      });
      await Future.delayed(const Duration(milliseconds: 15));

      final bytes = await img.readAsBytes();
      final entryName = 'page_${i.toString().padLeft(4, '0')}.$ext';
      archive.addFile(ArchiveFile(entryName, bytes.length, bytes));
    }

    final appDir = await getApplicationDocumentsDirectory();
    final safeTitle = bookTitle.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final outFile = File('${appDir.path}/$safeTitle.cbz');
    final zipBytes = ZipEncoder().encode(archive);
    await outFile.writeAsBytes(zipBytes!);

    final targetGroup = _selectedGroup == '전체' ? '미분류' : _selectedGroup;
    await StorageService.setBookGroup(outFile.path, targetGroup);

    if (mounted) {
      Navigator.pop(context);
    }

    await _loadLibrary();
    if (mounted) {
      _showCreatedSnack(_tr('저장', 'Saved', '已保存', '保存'), outFile);
    }
  }

  /// 이미지 합치기: 전용 화면에서 이미지를 추가·순서 변경하고 CBZ 파일로 압축 저장
  Future<void> _showMergeExistingImagesDialog() async {
    if (!await Pro.ensure(context, widget.appLang) || !mounted) return;
    final now = DateTime.now();
    final dateStr = '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final rand4 = (1000 + math.Random().nextInt(9000)).toString();
    final defaultName = '이미지묶음_${dateStr}_$rand4';

    final res = await Navigator.of(context).push<MergeFilesResult>(
      PushAsideRoute(
        builder: (_) => MergeFilesScreen(
          kind: MergeKind.image,
          tr: _tr,
          defaultOutputName: defaultName,
          onPickFiles: () async {
            final picked = await _pickFilesWithNotice(type: FileType.image, allowMultiple: true);
            if (picked == null) return const [];
            return picked.files.where((f) => f.path != null).map((f) => File(f.path!)).toList();
          },
        ),
      ),
    );
    if (res == null || res.files.isEmpty || !mounted) return;
    await _runCreateMangaBookFromImages(res.files, res.outputName);
  }

  Future<void> _runCreateMangaBookFromImages(List<File> orderedImages, String bookTitle) async {
    int currentStep = 0;
    final int totalSteps = orderedImages.length + 1;
    String progressStatus = _tr('이미지 준비 중...', 'Preparing images...', '正在准备图片...', '画像を準備中...');
    StateSetter? progressSetState;

    showPopDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          progressSetState = setDialogState;
          final double ratio = totalSteps > 0 ? (currentStep / totalSteps).clamp(0.0, 1.0).toDouble() : 0.0;
          return AlertDialog(
            title: Text(_tr('이미지 합치는 중', 'Merging Images', '正在合并图片', '画像結合中')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(value: ratio),
                const SizedBox(height: 12),
                Text(
                  '${(ratio * 100).toStringAsFixed(0)}% ($currentStep / ${orderedImages.length})',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 6),
                Text(progressStatus, style: const TextStyle(fontSize: 12)),
              ],
            ),
          );
        },
      ),
    );

    try {
      await Future.delayed(const Duration(milliseconds: 50));
      final archive = Archive();
      for (int i = 0; i < orderedImages.length; i++) {
        final img = orderedImages[i];
        final fileName = img.path.split(Platform.pathSeparator).last;
        final ext = img.path.split('.').last.toLowerCase();

        progressSetState?.call(() {
          currentStep = i + 1;
          progressStatus = fileName;
        });
        await Future.delayed(const Duration(milliseconds: 15));

        final bytes = await img.readAsBytes();
        final entryName = 'page_${i.toString().padLeft(4, '0')}.$ext';
        archive.addFile(ArchiveFile(entryName, bytes.length, bytes));
      }

      final appDir = await getApplicationDocumentsDirectory();
      final cleanTitle = bookTitle.replaceAll(RegExp(r'\.cbz$', caseSensitive: false), '').trim();
      final safeTitle = (cleanTitle.isEmpty ? 'merged' : cleanTitle).replaceAll(RegExp(r'[\/:*?"<>|]'), '_');
      final outFile = File('${appDir.path}/$safeTitle.cbz');
      final zipBytes = ZipEncoder().encode(archive);
      await outFile.writeAsBytes(zipBytes!);

      final targetGroup = _selectedGroup == '전체' ? '미분류' : _selectedGroup;
      await StorageService.setBookGroup(outFile.path, targetGroup);

      if (mounted) Navigator.pop(context);
      await _loadLibrary();
      if (mounted) {
        _showCreatedSnack(_tr('저장', 'Saved', '已保存', '保存'), outFile);
      }
    } catch (_) {
      if (mounted) {
        Navigator.pop(context);
        _showNotice(_tr('실패', 'Failed', '失败', '失敗'));
      }
    }
  }

  Future<void> _createMergedPdfFromFiles(List<File> sourcePdfs, {bool deleteSourceAfter = false}) async {
    final now = DateTime.now();
    final dateStr = '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final rand4 = (1000 + math.Random().nextInt(9000)).toString();
    final defaultFileName = '통합PDF_${dateStr}_$rand4';

    final titleController = TextEditingController(text: defaultFileName);
    bool deleteOriginals = deleteSourceAfter;
    bool sortByName = true;

    final confirmed = await showPopDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: Text(_tr('PDF 합치기', 'Merge PDFs', '合并 PDF', 'PDF結合')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: titleController,
                  decoration: InputDecoration(
                    labelText: _tr('PDF 파일 이름', 'PDF Filename', 'PDF 文件名称', 'PDFファイル名'),
                    suffixText: '.pdf',
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  _tr('합치는 순서 선택', 'Merge Order', '合并顺序', '結合順序の選択'),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                ),
                // 합치는 순서: 둘 중 하나 고르기
                RadioGroup<bool>(
                  groupValue: sortByName,
                  onChanged: (v) => setModalState(() => sortByName = v ?? true),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      RadioListTile<bool>(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(_tr('파일 이름 순서대로 합치기', 'Sort by Filename', '按文件名顺序合并', 'ファイル名順に結合'), style: const TextStyle(fontSize: 13)),
                        value: true,
                      ),
                      RadioListTile<bool>(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(_tr('파일을 선택한 순서대로 합치기', 'Keep Selected Order', '按选择顺序合并', '選択した順番通りに結合'), style: const TextStyle(fontSize: 13)),
                        value: false,
                      ),
                    ],
                  ),
                ),
                if (deleteSourceAfter) ...[
                  const Divider(height: 12),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: deleteOriginals,
                    title: Text(
                      _tr('기존 PDF 파일 휴지통으로 이동', 'Move original PDFs to Trash', '将原 PDF 移至回收站', '元のPDFをゴミ箱へ移動'),
                      style: const TextStyle(fontSize: 13),
                    ),
                    onChanged: (v) => setModalState(() => deleteOriginals = v ?? false),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(_tr('취소', 'Cancel', '取消', 'キャンセル'))),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(_tr('확인', 'OK', '确定', 'OK')),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true || !mounted) return;

    final rawTitle = titleController.text.trim().isEmpty ? defaultFileName : titleController.text.trim();
    final cleanTitle = rawTitle.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
    final safeTitle = cleanTitle.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

    final orderedPdfs = List<File>.from(sourcePdfs);
    if (sortByName) {
      orderedPdfs.sort((a, b) => LibraryNav.naturalCompare(
            a.path.split(Platform.pathSeparator).last,
            b.path.split(Platform.pathSeparator).last,
          ));
    }

    int currentStep = 0;
    final int totalSteps = orderedPdfs.length;
    String progressStatus = _tr('PDF 준비 중...', 'Preparing PDFs...', '正在准备 PDF...', 'PDFを準備中...');
    StateSetter? progressSetState;

    _pdfChannel.setMethodCallHandler((call) async {
      if (call.method == 'onPdfMergeProgress') {
        final args = call.arguments as Map?;
        if (args != null) {
          final int cur = (args['current'] as num?)?.toInt() ?? 1;
          final String fName = (args['fileName'] ?? '').toString();
          progressSetState?.call(() {
            currentStep = cur;
            progressStatus = fName;
          });
        }
      }
      return null;
    });

    showPopDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          progressSetState = setDialogState;
          final double ratio = totalSteps > 0 ? (currentStep / totalSteps).clamp(0.0, 1.0).toDouble() : 0.0;
          return AlertDialog(
            title: Text(_tr('PDF 합치는 중', 'Merging PDFs', '正在合并 PDF', 'PDF結合中')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(value: currentStep > 0 ? ratio : null),
                const SizedBox(height: 12),
                Text(
                  '${(ratio * 100).toStringAsFixed(0)}% ($currentStep / ${orderedPdfs.length})',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 6),
                Text(progressStatus, style: const TextStyle(fontSize: 12)),
              ],
            ),
          );
        },
      ),
    );

    try {
      final appDir = await getApplicationDocumentsDirectory();
      final outPath = '${appDir.path}/$safeTitle.pdf';

      await _pdfChannel.invokeMethod('mergePdfs', {
        'inputPaths': orderedPdfs.map((f) => f.path).toList(),
        'outputPath': outPath,
      });

      final outFile = File(outPath);
      final targetGroup = _selectedGroup == '전체' ? '미분류' : _selectedGroup;
      await StorageService.setBookGroup(outFile.path, targetGroup);

      if (deleteOriginals) {
        for (final pdf in orderedPdfs) {
          if (pdf.path != outFile.path && await pdf.exists()) {
            await _moveFileToTrash(pdf, reloadAfter: false);
          }
        }
      }

      if (mounted) Navigator.pop(context);
      await _loadLibrary();

      if (mounted) {
        _showCreatedSnack(_tr('저장', 'Saved', '已保存', '保存'), outFile);
      }
    } catch (e) {
      if (mounted) {
        Navigator.pop(context);
        _showNotice(_tr('실패', 'Failed', '失败', '失敗'));
      }
    } finally {
      _pdfChannel.setMethodCallHandler(null);
    }
  }

  Future<void> _showMergeExistingPdfsDialog() async {
    if (!await Pro.ensure(context, widget.appLang) || !mounted) return;
    final now = DateTime.now();
    final dateStr = '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final rand4 = (1000 + math.Random().nextInt(9000)).toString();
    final defaultName = '통합PDF_${dateStr}_$rand4';

    final res = await Navigator.of(context).push<MergeFilesResult>(
      PushAsideRoute(
        builder: (_) => MergeFilesScreen(
          kind: MergeKind.pdf,
          tr: _tr,
          defaultOutputName: defaultName,
          onPickFiles: () async {
            final picked = await _pickFilesWithNotice(
              type: FileType.custom,
              allowedExtensions: ['pdf'],
              allowMultiple: true,
            );
            if (picked == null) return const [];
            return picked.files.where((f) => f.path != null).map((f) => File(f.path!)).toList();
          },
        ),
      ),
    );
    if (res == null || res.files.isEmpty || !mounted) return;
    await _runMergePdfsDirect(res.files, res.outputName);
  }

  Future<void> _runMergePdfsDirect(List<File> orderedPdfs, String rawTitle) async {
    final cleanTitle = rawTitle.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '').trim();
    final safeTitle = (cleanTitle.isEmpty ? 'merged' : cleanTitle).replaceAll(RegExp(r'[\/:*?"<>|]'), '_');

    int currentStep = 0;
    final int totalSteps = orderedPdfs.length;
    String progressStatus = _tr('PDF 준비 중...', 'Preparing PDFs...', '正在准备 PDF...', 'PDFを準備中...');
    StateSetter? progressSetState;

    _pdfChannel.setMethodCallHandler((call) async {
      if (call.method == 'onPdfMergeProgress') {
        final args = call.arguments as Map?;
        if (args != null) {
          final int cur = (args['current'] as num?)?.toInt() ?? 1;
          final String fName = (args['fileName'] ?? '').toString();
          progressSetState?.call(() {
            currentStep = cur;
            progressStatus = fName;
          });
        }
      }
      return null;
    });

    showPopDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          progressSetState = setDialogState;
          final double ratio = totalSteps > 0 ? (currentStep / totalSteps).clamp(0.0, 1.0).toDouble() : 0.0;
          return AlertDialog(
            title: Text(_tr('PDF 합치는 중', 'Merging PDFs', '正在合并 PDF', 'PDF結合中')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(value: currentStep > 0 ? ratio : null),
                const SizedBox(height: 12),
                Text(
                  '${(ratio * 100).toStringAsFixed(0)}% ($currentStep / ${orderedPdfs.length})',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 6),
                Text(progressStatus, style: const TextStyle(fontSize: 12)),
              ],
            ),
          );
        },
      ),
    );

    try {
      final appDir = await getApplicationDocumentsDirectory();
      final outPath = '${appDir.path}/$safeTitle.pdf';

      await _pdfChannel.invokeMethod('mergePdfs', {
        'inputPaths': orderedPdfs.map((f) => f.path).toList(),
        'outputPath': outPath,
      });

      final outFile = File(outPath);
      final targetGroup = _selectedGroup == '전체' ? '미분류' : _selectedGroup;
      await StorageService.setBookGroup(outFile.path, targetGroup);

      if (mounted) Navigator.pop(context);
      await _loadLibrary();

      if (mounted) {
        _showCreatedSnack(_tr('저장', 'Saved', '已保存', '保存'), outFile);
      }
    } catch (_) {
      if (mounted) {
        Navigator.pop(context);
        _showNotice(_tr('실패', 'Failed', '失败', '失敗'));
      }
    } finally {
      _pdfChannel.setMethodCallHandler(null);
    }
  }

  Future<void> _renameFileDialog(File file) async {
    final fullName = file.path.split(Platform.pathSeparator).last;
    final dotIdx = fullName.lastIndexOf('.');
    final baseName = dotIdx > 0 ? fullName.substring(0, dotIdx) : fullName;
    final ext = dotIdx > 0 ? fullName.substring(dotIdx + 1) : '';

    final ctrl = TextEditingController(text: baseName);
    String? error; // 같은 이름의 파일이 있을 때 입력칸 아래에 띄우는 알림 (자판에 가리지 않게)
    String targetName(String raw) {
      final safe = raw.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      return ext.isNotEmpty ? '$safe.$ext' : safe;
    }

    final confirmed = await showPopDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(_tr('이름 수정', 'Rename File', '重命名文件', 'ファイル名変更')),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            onChanged: (_) {
              if (error != null) setDlg(() => error = null);
            },
            decoration: InputDecoration(
              labelText: _tr('새 파일 이름', 'New Filename', '新文件名', '新しいファイル名'),
              suffixText: ext.isNotEmpty ? '.$ext' : null,
              border: const OutlineInputBorder(),
              errorText: error,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(_tr('취소', 'Cancel', '取消', 'キャンセル')),
            ),
            ElevatedButton(
              onPressed: () async {
                final String name = targetName(ctrl.text);
                if (ctrl.text.trim().isNotEmpty && name != fullName && await File('${file.parent.path}/$name').exists()) {
                  setDlg(() => error = _tr('같은 이름의 파일이 이미 있어요', 'A file with that name already exists', '同名文件已存在', '同じ名前のファイルが既に存在します'));
                  return;
                }
                if (ctx.mounted) Navigator.pop(ctx, true);
              },
              child: Text(_tr('변경', 'Rename', '确定', '変更')),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true || !mounted) return;

    final rawNewBase = ctrl.text.trim();
    if (rawNewBase.isEmpty) return;

    final newFileName = targetName(rawNewBase);
    if (newFileName == fullName) return;

    final newPath = '${file.parent.path}/$newFileName';
    if (await File(newPath).exists()) {
      if (mounted) {
        _showNotice(_tr('이미 있음', 'Already exists', '已存在', 'すでにあります'));
      }
      return;
    }

    try {
      final oldPath = file.path;
      await file.rename(newPath);
      await StorageService.migrateBookMetadata(oldPath, newPath);
      await _loadLibrary();
    } catch (_) {}
  }

  /// 지금 화면에 보이는 파일 목록 (파일 화면의 이전·다음 파일 순서로 씀)
  List<File> _visibleBooksNow = const [];

  /// 메인 화면 하단 안내 막대 (하단 내비게이션 막대 뒤에서 위로 올라왔다가 아래로 사라짐)
  void _showNotice(
    String message, {
    Duration duration = const Duration(milliseconds: 2200),
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    if (!mounted) return;
    showAppToast(
      context,
      message,
      fromTop: true,
      duration: duration,
      actionLabel: actionLabel,
      onAction: onAction,
    );
  }

  /// 파일을 만들었다·넣었다는 상단 알림 (열기 버튼 없음)
  void _showCreatedSnack(String message, File file) {
    _showNotice(message);
  }

  Future<void> _openFile(File file) async {
    // 사생활 보호: 모든 파일 잠금이면 먼저 풀어야 열림
    if (!await AppLock.unlockForFile(context, () => LockScreen(asRoute: true, onCheck: () {}))) return;
    if (!mounted) return;
    // 이전·다음 파일 이동은 지금 보이는 목록 순서대로 (검색 결과에서 열면 그 그룹 순서로)
    LibraryNav.order = _searchOpen ? const [] : [for (final f in _visibleBooksNow) f.path];
    _closeSearch(); // 파일을 열면 검색은 처음 상태로
    final rawName = file.path.split(Platform.pathSeparator).last;
    final displayName = _formatDisplayFileName(rawName);
    final ext = rawName.split('.').last.toLowerCase();

    // WebView/PlatformView를 가로로 밀어낼 때 생기는 깜빡임·닫기 흰 화면 번쩍임을 막기 위해 부드러운 페이드 전환 사용
    PageRoute<void> fileRoute(Widget page) => PageRouteBuilder<void>(
          opaque: false,
          transitionDuration: Anim.off.value ? Duration.zero : const Duration(milliseconds: 160),
          reverseTransitionDuration: Anim.off.value ? Duration.zero : const Duration(milliseconds: 140),
          pageBuilder: (_, __, ___) => page,
          transitionsBuilder: (_, animation, __, child) {
            if (Anim.off.value) return child;
            return FadeTransition(
              opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut, reverseCurve: Curves.easeIn),
              child: child,
            );
          },
        );

    if (_readerExts.contains(ext)) {
      await Navigator.push(
        context,
        fileRoute(ReaderScreen(filePath: file.path, bookTitle: displayName)),
      );
    } else if (ext == 'pdf') {
      await Navigator.push(
        context,
        fileRoute(UniversalMediaReaderScreen(
          files: [file],
          title: displayName,
          isPdf: true,
        )),
      );
    } else {
      await Navigator.push(
        context,
        fileRoute(UniversalMediaReaderScreen(
          files: [file],
          title: displayName,
          isPdf: false,
        )),
      );
    }

    // 뷰어 종료 후 서재로 돌아올 때 화면 회전 상태 초기화
    if (StorageService.desiredLandscapeNotifier.value != null) {
      StorageService.desiredLandscapeNotifier.value = null;
    }
    try {
      await _pdfChannel.invokeMethod('setScreenOrientation', {'mode': 'unspecified'});
    } catch (_) {}
    SystemChrome.setPreferredOrientations([]);

    // 파일 화면이 닫히는 움직임이 끝난 뒤에 목록을 새로 읽음 (닫히는 도중에 목록을 다시 그리면 버벅임)
    if (!Anim.off.value) await Future<void>.delayed(const Duration(milliseconds: 300));
    if (mounted) _loadLibrary();
  }

  /// 설정 창에서 켜고 끌 때: 스위치가 움직이는 동안은 뒤의 파일 목록을 다시 그리지 않고, 끝난 뒤에 한 번
  Timer? _toggleTimer;
  final List<VoidCallback> _toggleQueue = [];
  void _afterToggle(VoidCallback change) {
    _toggleQueue.add(change);
    _toggleTimer?.cancel();
    _toggleTimer = Timer(const Duration(milliseconds: 260), () {
      if (!mounted) return;
      final pending = List.of(_toggleQueue);
      _toggleQueue.clear();
      setState(() {
        for (final c in pending) {
          c();
        }
      });
    });
  }

  Future<String?> _createNewGroupDialog() async {
    final controller = TextEditingController();
    String? created;
    String? error; // 같은 이름이 있을 때 입력칸 아래에 띄우는 알림 (자판에 가리지 않게)
    await showPopDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(_tr('새 그룹 만들기', 'Create New Group', '新建分组', '新規グループ作成')),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 16, // 그룹 이름은 16글자까지
            onChanged: (_) {
              if (error != null) setDlg(() => error = null);
            },
            decoration: InputDecoration(
              hintText: _tr('그룹 이름 입력', 'Enter group name', '输入分组名称', 'グループ名を入力'),
              border: const OutlineInputBorder(),
              errorText: error,
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(_tr('취소', 'Cancel', '取消', 'キャンセル'))),
            ElevatedButton(
              onPressed: () async {
                final text = controller.text.trim();
                // 이미 있는 그룹 이름(내 서재·미분류 포함)이면 만들지 않고 입력칸에 알림
                if (text == '전체' || text == '미분류' || text == _localizeGroupName('전체') || text == _localizeGroupName('미분류') || _groups.contains(text)) {
                  setDlg(() => error = _tr('같은 이름의 그룹이 있어요', 'A group with that name already exists', '已有同名分组', '同じ名前のグループがあります'));
                  return;
                }
                if (text.isNotEmpty) {
                  await StorageService.addGroup(text);
                  created = text;
                  if (ctx.mounted) Navigator.pop(ctx);
                  await _loadLibrary();
                }
              },
              child: Text(_tr('추가', 'Add', '添加', '追加')),
            ),
          ],
        ),
      ),
    );
    return created;
  }

  /// 그룹 막대: [전체](고정) + 순서를 바꿀 수 있는 그룹들 + 새 그룹 추가
  /// - 그룹을 꾹 누르면 편집 상태(우상단 빨간 - 버튼)가 되고, 그대로 끌어 순서를 바꿀 수 있다
  /// - 편집 상태에서는 바로 끌어 순서를 바꾸고, - 를 누르면 그룹 삭제
  bool _favoritesOnly = false; // 즐겨찾기만 보는 중

  /// 문서 스캔: 카메라로 찍어 보정한 뒤 PDF 한 개로 만들어 지금 그룹에 넣음
  Future<void> _openDocumentScanner() async {
    // 유료 기능 (이리ERI 프로): 무료 체험이 끝났고 사지 않았으면 구매 화면부터
    if (!await Pro.ensure(context, widget.appLang) || !mounted) return;
    final targetGroup = _selectedGroup == '전체' ? '미분류' : _selectedGroup;
    final File? createdPdf = await Navigator.push<File?>(
      context,
      MaterialPageRoute(
        builder: (_) => DocumentScannerScreen(appLang: widget.appLang, targetGroup: targetGroup),
      ),
    );
    if (createdPdf == null || !await createdPdf.exists() || !mounted) return;
    await StorageService.setBookGroup(createdPdf.path, targetGroup);
    await _loadLibrary();
    if (!mounted) return;
    final fileName = createdPdf.path.split(Platform.pathSeparator).last;
    _showCreatedSnack(_tr('저장', 'Saved', '已保存', '保存'), createdPdf);
  }

  /// 파일 탐색을 지금 쓸 수 없는 이유 (찾는 중이거나, 그룹 이름이 파일 형식 이름이 아님)
  Future<void> _explainScanOff(BuildContext ctx) => showPopDialog<void>(
        context: ctx,
        builder: (dctx) => AlertDialog(
          title: Text(_tr('파일 탐색', 'Find Files', '查找文件', 'ファイル検索')),
          content: Text(_groupScanBusy
              ? _tr('지금 파일을 찾고 있어요\n다 찾은 뒤에 다시 쓸 수 있어요', 'Already searching for files\nYou can use it again when it finishes', '正在查找文件\n查找完成后可再次使用', 'いまファイルを探しています\n終わったらまた使えます')
              : _tr('그룹 이름이 파일 형식(예: PDF, EPUB, HWP)인 그룹에서 쓸 수 있어요\n그 형식의 파일을 기기에서 찾아 그룹에 넣어요',
                  'Available in groups named after a file type (e.g. PDF, EPUB, HWP)\nIt finds files of that type on the device and adds them to the group',
                  '可在以文件格式命名的分组（如 PDF、EPUB、HWP）中使用\n会在设备中查找该格式的文件并加入分组',
                  'グループ名がファイル形式(例: PDF、EPUB、HWP)のグループで使えます\nその形式のファイルを端末から探してグループに入れます')),
          actions: [TextButton(onPressed: () => Navigator.pop(dctx), child: Text(_tr('확인', 'OK', '确定', 'OK')))],
        ),
      );

  /// 그룹 이름이 파일 형식 이름이면 그 형식(아이콘용 확장자), 아니면 null
  static String? _groupFormatExt(String name) {
    final n = name.trim().toLowerCase().replaceAll(RegExp(r'^\.'), '');
    const map = {
      'pdf': 'pdf',
      'epub': 'epub', '이펍': 'epub', '전자책': 'epub',
      'txt': 'txt', '텍스트': 'txt', '메모장': 'txt',
      'doc': 'docx', 'docx': 'docx', 'word': 'docx', '워드': 'docx',
      'hwp': 'hwp', 'hwpx': 'hwp', '한글': 'hwp', '한글 문서': 'hwp', '한글문서': 'hwp',
      'ppt': 'pptx', 'pptx': 'pptx', 'powerpoint': 'pptx', '파워포인트': 'pptx', 'ppt 문서': 'pptx',
      'xls': 'xlsx', 'xlsx': 'xlsx', 'xlsm': 'xlsx', 'excel': 'xlsx', '엑셀': 'xlsx',
      'cbz': 'cbz', '만화': 'cbz', 'comic': 'cbz', 'comics': 'cbz',
    };
    return map[n];
  }

  /// [그룹] 단추 하나 (예전 [전체] 단추와 같은 크기·아이콘): 누르면 아이콘이 펼쳐지며 바로 아래로 그룹 목록
  /// 지금 고른 그룹의 아이콘과 이름 (전체도 아이콘 + '전체', 즐겨찾기도)
  (Widget, String) _currentGroupLook() {
    final cs = Theme.of(context).colorScheme;
    final String label = _favoritesOnly ? _tr('즐겨찾기', 'Favorites', '收藏', 'お気に入り') : _localizeGroupName(_selectedGroup);
    final String? ext = _favoritesOnly || _selectedGroup == '전체' ? null : _groupFormatExt(_selectedGroup);
    final Widget icon = _favoritesOnly
        ? const FavoritesIcon(size: 18)
        : _selectedGroup == '전체'
            ? const FolderDocsIcon(size: 20)
            // 그룹 목록에 보이는 아이콘 그대로 (같은 크기·같은 선 색)
            : ext == null
                ? GroupFolderIcon(size: 20, color: cs.onSurfaceVariant)
                : FileTypeIcon(ext: ext, size: 20);
    return (icon, label);
  }

  bool _railPinTouching = false;
  double _railHeight = 520;

  /// 와이드 스타일: 좌우로 옮길 수 있는 아이콘 막대(둥근 네모 판) + 파일 영역. 검색을 열어도 막대는 그대로, 파일만 아래로 밀림
  Widget _simpleFrame(Widget content) {
    if (!StorageService.simpleStyle) return content;
    final bool railRight = StorageService.railPosition == 'right';
    final Widget rail = Padding(
      padding: railRight ? const EdgeInsets.fromLTRB(6, 10, 10, 10) : const EdgeInsets.fromLTRB(10, 10, 6, 10),
      // 여러 개 고르는 동안에는 막대를 흐리게 (누르지 않게)
      child: IgnorePointer(
        ignoring: _isSelectionMode,
        child: AnimatedOpacity(
          opacity: _isSelectionMode ? 0.35 : 1,
          duration: Anim.ms(150),
          child: HoldToMove(
            sides: const ['left', 'right'],
            current: StorageService.railPosition,
            canStart: () => !_railPinTouching && !_isSelectionMode,
            feedback: (side) => SizedBox(
              width: 76,
              height: _railHeight,
              child: _buildSimpleRail(sideOverride: side),
            ),
            onDrop: (side) {
              if (side == StorageService.railPosition) return;
              StorageService.setRailPosition(side);
              setState(() {});
            },
            child: _buildSimpleRail(),
          ),
        ),
      ),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: railRight ? [Expanded(child: content), rail] : [rail, Expanded(child: content)],
    );
  }

  /// 와이드 스타일 왼쪽 아이콘 막대 (막대 자체는 스크롤 없음)
  /// 위: [그룹(지금 그룹 이름)] [즐겨찾기]
  /// 가운데(스크롤): 꺼내 둔 그룹들 + [+] (누르면 막대에 둘 그룹 고르기)
  /// 아래(파일 추가 위로): [검색] [휴지통] [설정] [+ 파일 추가]
  final GlobalKey _railAddGroupKey = GlobalKey();

  Widget _groupLeading(String g, double size) {
    if (g == '전체') return FolderDocsIcon(size: size);
    final String ext = _groupFormatExt(g) ?? '';
    return ext.isEmpty ? GroupFolderIcon(size: size, color: Theme.of(context).colorScheme.onSurfaceVariant) : FileTypeIcon(ext: ext, size: size);
  }

  Widget _buildSimpleRail({String? sideOverride}) {
    final bool isFeedback = sideOverride != null;
    final bool onRight = (sideOverride ?? StorageService.railPosition) == 'right';
    final cs = Theme.of(context).colorScheme;
    final bool dark = widget.isDarkMode;
    final double uiScale = UiScale.of(context);
    // 꺼내 둔 그룹 (지워진 그룹은 빼고)
    final List<String> pins = StorageService.railGroups.where((g) => _groups.contains(g) && g != '전체').toList();
    return LayoutBuilder(builder: (context, c) {
      if (!isFeedback && c.maxHeight.isFinite && c.maxHeight > 0) _railHeight = c.maxHeight;
      // 화면이 낮으면(가로 휴대폰) 칸 높이를 줄여 막대 안에 다 들어가게
      const double addBox = 52 + 8 + 14; // [+] 파일 추가 + 위아래 여백
      // 이름이 있는 칸 2개(그룹·즐겨찾기) + 아이콘만 있는 칸 3개(검색·휴지통·설정) + 구분선 2개 + 가운데 [+] 한 칸
      final double itemH = ((c.maxHeight - 10 - addBox - 2 * 4 - 3 * 48 - 2 * 13 - 48) / 2).clamp(40.0, 58.0).toDouble();
      final bool showLabel = itemH >= 46;
      final Color mark = AppColors.mark(context);

      // 막대 칸: 바탕색 없이, 지금 보고 있는 칸은 아이콘 왼쪽에 아이콘 높이만 한 굵은 시그니처 색 선 (그룹 목록과 같게)
      // 문구 색은 바꾸지 않음
      Widget item({Key? key, required Widget icon, String? label, required VoidCallback onTap, bool selected = false, double? height}) {
        final Color fg = cs.onSurface;
        final bool withLabel = label != null && showLabel;
        final double cellH = height ?? (label == null ? 48 : itemH);
        return Padding(
          key: key,
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(16),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: SizedBox(
                height: cellH,
                child: Row(
                  children: [
                    if (onRight) const SizedBox(width: 4) else
                    // 선: 아이콘과 문구를 합친 높이의 가운데에 (칸 높이 안에서 잘리지 않게, 너무 길지 않게)
                    AnimatedContainer(
                      duration: Anim.ms(160),
                      width: 4,
                      height: selected ? (withLabel ? (cellH - 12).clamp(24.0, 34.0).toDouble() : 24) : 0,
                      decoration: BoxDecoration(color: mark, borderRadius: BorderRadius.circular(2)),
                    ),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(
                            height: 26,
                            child: Center(child: IconTheme.merge(data: IconThemeData(size: 24, color: fg), child: icon)),
                          ),
                          if (withLabel) ...[
                            const SizedBox(height: 3),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 2),
                              child: Text(label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg)),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (onRight)
                    AnimatedContainer(
                      duration: Anim.ms(160),
                      width: 4,
                      height: selected ? (withLabel ? (cellH - 12).clamp(24.0, 34.0).toDouble() : 24) : 0,
                      decoration: BoxDecoration(color: mark, borderRadius: BorderRadius.circular(2)),
                    ) else const SizedBox(width: 4),
                  ],
                ),
              ),
            ),
          ),
        );
      }

      // 구분: 가운데 1/3 길이의 옅은 회색 선
      Widget divider() => Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Center(child: Container(width: 22, height: 1, color: cs.outlineVariant)),
          );

      final bool pinnedNow = !_favoritesOnly && pins.contains(_selectedGroup);
      // 맨 위 칸 (누르면 그룹 목록): 꺼내 두지 않은 그룹을 보고 있으면 그 그룹의 아이콘·이름으로, 아니면 [내 서재]
      final String topGroup = pins.contains(_selectedGroup) || !_groups.contains(_selectedGroup) ? '전체' : _selectedGroup;
      final top = [
        item(
          key: isFeedback ? null : _allGroupChipKey,
          icon: _groupLeading(topGroup, 22),
          label: _localizeGroupName(topGroup),
          // 꺼내 둔 그룹을 보고 있으면 그 그룹 칸이 표시됨
          selected: !_favoritesOnly && !pinnedNow,
          onTap: () {
            _closeSearch();
            _showGroupJumpMenu();
          },
        ),
        // 즐겨찾기: 그룹 목록과 따로 (누르면 즐겨찾기만 / 다시 누르면 고른 그룹으로)
        item(
          icon: const FavoritesIcon(size: 22),
          label: _tr('즐겨찾기', 'Favorites', '收藏', 'お気に入り'),
          selected: _favoritesOnly,
          onTap: () {
            _closeSearch();
            setState(() => _favoritesOnly = !_favoritesOnly);
          },
        ),
      ];
      // 가운데: 꺼내 둔 그룹(길게 눌러 끌어 순서 바꾸기) + 맨 끝 [+]
      final Widget addPin = Padding(
        key: isFeedback ? null : _railAddGroupKey,
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: _showRailGroupPicker,
            child: SizedBox(height: 44, child: Center(child: Icon(Icons.add, size: 24, color: cs.onSurfaceVariant))),
          ),
        ),
      );
      final Widget middle = ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(overscroll: false),
        child: ReorderableListView.builder(
          buildDefaultDragHandles: false,
          padding: EdgeInsets.zero,
          itemCount: pins.length,
          footer: addPin,
          onReorderStart: (_) => HapticFeedback.selectionClick(),
          // ignore: deprecated_member_use
          onReorder: (oldIndex, newIndex) {
            if (newIndex > oldIndex) newIndex -= 1;
            if (newIndex == oldIndex) return;
            final List<String> next = List<String>.of(pins);
            next.insert(newIndex, next.removeAt(oldIndex));
            // 지워진 그룹 등 목록에 안 보이는 것은 뒤에 그대로
            StorageService.setRailGroups([...next, ...StorageService.railGroups.where((g) => !next.contains(g))]);
            setState(() {});
          },
          proxyDecorator: (child, index, animation) => Material(
            type: MaterialType.transparency,
            child: AnimatedBuilder(
              animation: animation,
              builder: (_, ch) => UiScaleDragFix(
                scale: uiScale,
                grab: _railGrab,
                dropT: animation.status == AnimationStatus.reverse ? animation.value : null,
                child: Material(
                  color: dark ? cs.surfaceContainerHighest : cs.surfaceContainerLow,
                  elevation: 4 * animation.value,
                  borderRadius: BorderRadius.circular(16),
                  child: ch!,
                ),
              ),
              child: child,
            ),
          ),
          itemBuilder: (context, i) {
            final String g = pins[i];
            return Builder(
              key: ValueKey('rail:$g'),
              builder: (rowCtx) => Listener(
                onPointerDown: (e) {
                  _railPinTouching = true;
                  final box = rowCtx.findRenderObject();
                  if (box is RenderBox && box.hasSize) _railGrab = box.globalToLocal(e.position);
                },
                onPointerUp: (_) => _railPinTouching = false,
                onPointerCancel: (_) => _railPinTouching = false,
                child: ReorderableDelayedDragStartListener(
                  index: i,
                  child: item(
                  icon: _groupLeading(g, 22),
                  label: _localizeGroupName(g),
                  selected: !_favoritesOnly && _selectedGroup == g,
                  onTap: () {
                    _closeSearch();
                    setState(() {
                      _favoritesOnly = false;
                      _selectedGroup = g;
                    });
                  },
                ),
                ),
              ),
            );
          },
        ),
      );
      // 아래: 검색·휴지통·설정은 아이콘만
      final bottom = [
        // 검색·휴지통·설정도 열려 있는 동안 왼쪽에 시그니처 색 선
        item(
          icon: const Icon(Icons.search),
          selected: _searchOpen,
          onTap: _searchOpen ? _closeSearch : _openSearch,
        ),
        item(
          key: isFeedback ? null : _trashBtnKey,
          icon: Badge(
            isLabelVisible: _trashedBooks.isNotEmpty,
            largeSize: 13,
            padding: const EdgeInsets.symmetric(horizontal: 3.5),
            textStyle: const TextStyle(fontSize: 8.5, fontWeight: FontWeight.w700, height: 1.0),
            label: Text('${_trashedBooks.length}'),
            child: TrashLidIcon(open: _trashPanelOpen),
          ),
          selected: _trashPanelOpen,
          onTap: () {
            _closeSearch();
            _showTrashBinDialog();
          },
        ),
        item(
          icon: SpinGearIcon(turns: _gearTurns),
          selected: _settingsOpen,
          onTap: () {
            _closeSearch();
            _showGlobalSettingsDialog();
          },
        ),
        // 맨 아래 [+]: 파일 추가 창 (열린 동안 ×). 막대 아래 끝에서 살짝 띄움
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 14),
          child: Center(
            child: Material(
              color: AppColors.of(context),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () {
                  _closeSearch();
                  _showAddSheet();
                },
                child: SizedBox.square(
                  dimension: 52,
                  child: Center(child: PlusCloseIcon(open: _addOpen, size: 32, color: AppColors.onSig(context), shadows: AppColors.addIconShadows)),
                ),
              ),
            ),
          ),
        ),
      ];
      // 네모 판: 모서리는 목록형 파일 카드와 같게. 판은 고정, 즐겨찾기 밑 ~ 검색 위만 스크롤
      return Container(
        width: 76,
        decoration: BoxDecoration(
          color: dark ? cs.surfaceContainerHigh : cs.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(14),
          border: dark ? null : Border.all(color: cs.outlineVariant, width: 1.6),
        ),
        clipBehavior: Clip.antiAlias,
        padding: const EdgeInsets.fromLTRB(6, 10, 6, 0),
        child: Column(children: [
          ...top,
          divider(),
          Expanded(child: middle),
          divider(),
          ...bottom,
        ]),
      );
    });
  }

  /// 막대의 꺼내 둔 그룹을 끌 때 손가락이 잡은 자리 (화면 크기 조절 중에도 끄는 칸이 손가락을 따라오게)
  Offset _railGrab = Offset.zero;

  /// 와이드: 막대 가운데 [+] → 그룹 꺼내기 (화면 가운데에서 '파일 추가'와 동일한 애니메이션으로 열림)
  Future<void> _showRailGroupPicker() async {
    _closeSearch();
    final List<String> groups = _groups.where((g) => g != '전체').toList();
    await showViewerDialog<void>(
      context,
      (ctx) => Center(
        child: viewerPanel(
          ctx,
          color: Theme.of(ctx).colorScheme.surfaceContainerLow,
          elevation: 6,
          width: math.min(440, MediaQuery.sizeOf(ctx).width - 40),
          child: StatefulBuilder(
        builder: (ctx, setPanel) {
          final cs = Theme.of(ctx).colorScheme;
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
                  child: Text(_tr('그룹 꺼내기', 'Pin Groups', '放出分组', 'グループを置く'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(_tr('누르면 줄에 놓이고, 다시 누르면 빠져요', 'Tap to place it on the bar, tap again to remove it', '点击放到栏中，再次点击移除', 'タップするとバーに置き、もう一度タップすると外れます'),
                      style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                ),
                if (groups.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                    child: Text(_tr('만든 그룹이 없어요', 'No groups yet', '还没有分组', 'グループがありません'), style: TextStyle(color: cs.onSurfaceVariant)),
                  )
                else
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.only(bottom: 8),
                      children: [
                        for (final g in groups)
                          ListTile(
                            leading: _groupLeading(g, 22),
                            title: Text(_localizeGroupName(g), maxLines: 1, overflow: TextOverflow.ellipsis),
                            trailing: StorageService.railGroups.contains(g) ? Icon(Icons.check, color: AppColors.mark(ctx)) : null,
                            onTap: () {
                              final List<String> next = List<String>.of(StorageService.railGroups);
                              if (!next.remove(g)) next.add(g);
                              StorageService.setRailGroups(next);
                              setPanel(() {});
                              if (mounted) setState(() {});
                            },
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
          ),
        ),
      ),
    );
  }

  /// 심플 스타일: 검색을 열면 파일 위에 펼쳐지는 검색 줄
  Widget _buildSimpleSearchStrip() => SizeTransition(
        sizeFactor: _searchCurve,
        alignment: Alignment.topCenter,
        child: Padding(padding: const EdgeInsets.fromLTRB(14, 8, 14, 4), child: _buildSearchArea()),
      );

  /// 기본 스타일 아래 막대: [그룹(지금 그룹 이름)] [검색] [+] [휴지통] [설정]
  Widget _buildBottomBar() {
    final cs = Theme.of(context).colorScheme;
    // 아래 막대의 그룹 칸은 늘 [내 서재] (고른 그룹·즐겨찾기는 위 제목 옆에 표시)
    final Widget groupIcon = const FolderDocsIcon(size: 20);
    final String groupLabel = _localizeGroupName('전체');
    Widget item({Key? key, required Widget icon, required String label, required VoidCallback onTap}) => Expanded(
          child: InkWell(
            key: key,
            onTap: onTap,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(height: 26, child: Center(child: icon)),
                const SizedBox(height: 3),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: cs.onSurface)),
                ),
              ],
            ),
          ),
        );
    return Material(
      color: cs.surfaceContainerLow,
      child: Container(
        decoration: BoxDecoration(border: Border(top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.6)))),
        // 제스처 내비게이션의 얇은 인디케이터가 나타났다 사라져도 아이콘 자리는 그대로 (세 버튼 막대처럼 두꺼우면 비켜 둠)
        child: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewPaddingOf(context).bottom > 32 ? MediaQuery.viewPaddingOf(context).bottom : 0),
          child: SizedBox(
            height: 66,
            child: Row(
              children: [
                item(
                  key: _allGroupChipKey,
                  icon: groupIcon,
                  label: groupLabel,
                  onTap: () {
                    _closeSearch();
                    _showGroupJumpMenu();
                  },
                ),
                item(
                  icon: Icon(Icons.search, size: 24, color: cs.onSurface),
                  label: _tr('검색', 'Search', '搜索', '検索'),
                  onTap: _searchOpen ? _closeSearch : _openSearch,
                ),
                // 가운데 [+]: 파일 추가 창
                Expanded(
                  child: Center(
                    child: Material(
                      color: AppColors.of(context),
                      shape: const CircleBorder(),
                      elevation: 1,
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () {
                          _closeSearch();
                          _showAddSheet();
                        },
                        child: SizedBox.square(
                          dimension: 44,
                          child: Tooltip(
                            message: _tr('파일 추가', 'Add Files', '添加文件', 'ファイル追加'),
                            child: Icon(Icons.add, size: 26, color: AppColors.onSig(context), shadows: AppColors.addIconShadows),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                item(
                  key: _trashBtnKey,
                  icon: Badge(
                    isLabelVisible: _trashedBooks.isNotEmpty,
                    largeSize: 13,
                    padding: const EdgeInsets.symmetric(horizontal: 3.5),
                    textStyle: const TextStyle(fontSize: 8.5, fontWeight: FontWeight.w700, height: 1.0),
                    label: Text('${_trashedBooks.length}'),
                    child: TrashLidIcon(open: _trashPanelOpen),
                  ),
                  label: _tr('휴지통', 'Trash', '回收站', 'ゴミ箱'),
                  onTap: () {
                    _closeSearch();
                    _showTrashBinDialog();
                  },
                ),
                item(
                  icon: SpinGearIcon(turns: _gearTurns),
                  label: _tr('설정', 'Settings', '设置', '設定'),
                  onTap: () {
                    _closeSearch();
                    _showGlobalSettingsDialog();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 기본 스타일 [+]: 밑에서 위로 파일 추가 창 (위 줄: 파일 탐색·파일 추가·스캔 / 아래 줄: PDF 합치기·이미지 합치기)
  Future<void> _showAddSheet() async {
    // 파일 탐색: 그룹 이름이 파일 형식 이름일 때만 (기기에서 그 형식 파일을 찾아 이 그룹에 넣음)
    final String? scanExt = _favoritesOnly || _selectedGroup == '전체' ? null : _groupFormatExt(_selectedGroup);
    final VoidCallback? scan = scanExt == null || _groupScanBusy ? null : () => _scanFilesIntoGroup(_selectedGroup, scanExt);
    // 컴팩트: 밑에서 위로 / 와이드: 화면 가운데에서 커지며 (왼쪽 막대의 [+]는 열린 동안 ×)
    final bool wide = StorageService.simpleStyle;
    Widget content(BuildContext ctx) {
        final cs = Theme.of(ctx).colorScheme;
        // [onTap]이 없으면 흐리게 (누를 수 없음)
        Widget tile(Widget icon, String label, VoidCallback? onTap, {VoidCallback? whyOff}) => Expanded(
              child: Opacity(
                opacity: onTap == null ? 0.45 : 1,
                child: Material(
                  color: cs.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(18),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    // 흐린 칸을 누르면 왜 못 쓰는지 알려 줌 (창은 그대로)
                    onTap: onTap == null ? whyOff : () => Navigator.pop(ctx, onTap),
                    child: SizedBox(
                      height: 96,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(height: 30, child: Center(child: icon)),
                          const SizedBox(height: 8),
                          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: cs.onSurface)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
        final Color ic = cs.onSurface;
        return SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, wide ? 20 : 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 맨 위 회색 막대 + 제목까지 간격 (가운데 창은 막대 없이)
                if (!wide) const SheetGrip(),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 16),
                  child: Row(children: [
                    // 제목 앞 [+] 아이콘
                    Icon(Icons.add, size: 26, color: cs.onSurface),
                    const SizedBox(width: 8),
                    Expanded(child: Text(_tr('파일 추가', 'Add Files', '添加文件', 'ファイル追加'), style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800))),
                    // 오른쪽 위: 정렬 (누르면 이 창을 닫고 정렬 창)
                    TextButton.icon(
                      style: TextButton.styleFrom(foregroundColor: cs.onSurface, padding: const EdgeInsets.symmetric(horizontal: 10)),
                      icon: SortBarsIcon(flipped: false, color: cs.onSurface),
                      onPressed: () => Navigator.pop(ctx, _showSortSheet),
                      label: Text(_tr('정렬', 'Sort', '排序', '並べ替え'), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                    ),
                  ]),
                ),
                Row(children: [
                  tile(FolderSearchIcon(size: 28, color: ic), _tr('파일 탐색', 'Find Files', '查找文件', 'ファイル検索'), scan, whyOff: () => _explainScanOff(ctx)),
                  const SizedBox(width: 10),
                  tile(Icon(Icons.create_new_folder_outlined, size: 28, color: ic), _tr('파일 추가', 'Add Files', '添加文件', 'ファイル追加'), _pickAndImportFiles),
                  // 유료 기능 (앱 설정 > 유료 기능 숨기기를 켜면 감춤)
                  if (!Pro.hidesPaid) ...[
                    const SizedBox(width: 10),
                    tile(Icon(Icons.document_scanner_outlined, size: 28, color: ic), _tr('스캔', 'Scan', '扫描', 'スキャン'), _openDocumentScanner),
                  ],
                ]),
                if (!Pro.hidesPaid) ...[
                  const SizedBox(height: 10),
                  Row(children: [
                    tile(Icon(Icons.picture_as_pdf_outlined, size: 28, color: ic), _tr('PDF 합치기', 'Merge PDFs', '合并 PDF', 'PDF結合'), _showMergeExistingPdfsDialog),
                    const SizedBox(width: 10),
                    tile(Icon(Icons.photo_library_outlined, size: 28, color: ic), _tr('이미지 합치기', 'Merge Images', '合并图片', '画像結合'), _showMergeExistingImagesDialog),
                  ]),
                ],
              ],
            ),
          ),
        );
    }

    final VoidCallback? picked;
    if (!wide) {
      picked = await showPullSheet<VoidCallback>(
        context,
        sheetAnimationStyle: Anim.off.value ? AnimationStyle.noAnimation : null,
        builder: (ctx, scroll, physics) => SingleChildScrollView(controller: scroll, physics: physics, child: content(ctx)),
      );
    } else {
      setState(() => _addOpen = true);
      picked = await showViewerDialog<VoidCallback>(
        context,
        (ctx) => Center(
          child: viewerPanel(
            ctx,
            color: Theme.of(ctx).colorScheme.surfaceContainerLow,
            elevation: 6,
            width: math.min(560, MediaQuery.sizeOf(ctx).width - 40),
            child: SingleChildScrollView(child: content(ctx)),
          ),
        ),
      );
      if (mounted) setState(() => _addOpen = false);
    }
    if (!mounted || picked == null) return;
    picked();
  }

  /// 창 안의 한 줄을 휴지통의 파일처럼 둥근 카드로 (창 바탕보다 한 단계 밝게, 옅은 그림자)
  Widget _sheetCard(BuildContext ctx, Widget child) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 5, 12, 5),
        child: Container(
          decoration: BoxDecoration(
            color: widget.isDarkMode ? const Color(0xFF34343A) : Theme.of(ctx).colorScheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(14),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: widget.isDarkMode ? 0.28 : 0.13), blurRadius: 8, offset: const Offset(0, 2))],
          ),
          child: Material(type: MaterialType.transparency, child: child),
        ),
      );

  /// 서재의 설정 창 띄우기: 컴팩트는 밑에서 위로, 와이드는 화면 가운데에서 커지며 (회색 막대 없이)
  Future<T?> _showMainSheet<T>(WidgetBuilder builder, {double maxWidth = 480}) {
    if (!StorageService.simpleStyle) {
      // 앱 설정 창처럼 아래로 끌어 내릴 수 있음 (안쪽 스크롤이 맨 위일 때)
      return showPullSheet<T>(
        context,
        sheetAnimationStyle: Anim.off.value ? AnimationStyle.noAnimation : null,
        builder: (ctx, scroll, physics) => pullSheetScope(scroll, physics, builder(ctx)),
      );
    }
    return showViewerDialog<T>(
      context,
      (ctx) => Center(
        child: viewerPanel(
          ctx,
          color: Theme.of(ctx).colorScheme.surfaceContainerLow,
          elevation: 6,
          width: math.min(maxWidth, MediaQuery.sizeOf(ctx).width - 40),
          maxHeight: MediaQuery.sizeOf(ctx).height * 0.8,
          child: builder(ctx),
        ),
      ),
    );
  }

  /// 와이드: 파일 추가 창이 열려 있는 동안 왼쪽 막대의 [+]가 ×로
  bool _addOpen = false;

  /// 심플 스타일 [그룹] 단추 하나 (예전 [전체] 단추와 같은 크기·아이콘): 누르면 아이콘이 펼쳐지며 바로 아래로 그룹 목록
  /// 파일 정보: 파일 이름 · 경로 · 추가 날짜 · 크기 (기본: 밑에서 위로 / 심플: 가운데 창)
  Future<void> _showFileInfo(File file) async {
    final String name = file.path.split(Platform.pathSeparator).last;
    int bytes = 0;
    DateTime? added;
    try {
      final st = await file.stat();
      bytes = st.size;
      added = DateTime.fromMillisecondsSinceEpoch(_addedDates[file.path] ?? st.modified.millisecondsSinceEpoch);
    } catch (_) {}
    if (!mounted) return;
    String two(int v) => v.toString().padLeft(2, '0');
    final String date = added == null ? '-' : '${added.year}.${two(added.month)}.${two(added.day)} ${two(added.hour)}:${two(added.minute)}';
    final String size = bytes < 1024
        ? '${bytes}B'
        : bytes < 1024 * 1024
            ? '${(bytes / 1024).toStringAsFixed(1)}KB'
            : bytes < 1024 * 1024 * 1024
                ? '${(bytes / 1024 / 1024).toStringAsFixed(1)}MB'
                : '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)}GB';
    final rows = [
      (_tr('파일 이름', 'Name', '文件名', 'ファイル名'), name),
      (_tr('경로', 'Path', '路径', 'パス'), file.path),
      (_tr('추가 날짜', 'Added', '添加日期', '追加日'), date),
      (_tr('크기', 'Size', '大小', 'サイズ'), size),
    ];
    Widget body(BuildContext ctx, {bool sheet = false}) {
      final cs = Theme.of(ctx).colorScheme;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 밑에서 올라오는 창: 맨 위 회색 막대 + 제목까지 간격
          if (sheet) const SheetGrip(),
          Padding(
            padding: EdgeInsets.fromLTRB(24, sheet ? 0 : 22, 24, 10),
            child: Row(children: [
              Icon(Icons.error_outline, size: 22, color: cs.onSurface),
              const SizedBox(width: 10),
              Text(_tr('파일 정보', 'File Info', '文件信息', 'ファイル情報'), style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
            ]),
          ),
          for (final (label, value) in rows)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 84, child: Text(label, style: TextStyle(fontSize: 14.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600))),
                // 길게 눌러 복사할 수 있게
                Expanded(child: SelectableText(value, style: const TextStyle(fontSize: 15))),
              ]),
            ),
          const SizedBox(height: 18),
        ],
      );
    }

    if (StorageService.simpleStyle) {
      await showPopDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 480), child: body(ctx)),
        ),
      );
    } else {
      await showModalBottomSheet<void>(
        sheetAnimationStyle: Anim.off.value ? AnimationStyle.noAnimation : null,
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (ctx) => SafeArea(top: false, child: body(ctx, sheet: true)),
      );
    }
  }

  /// 파일 메뉴 창: 파일 추가 창과 동일하게 컴팩트는 밑에서 위로(SheetGrip), 와이드는 화면 가운데 카드로 표시
  Future<void> _showFileMenu(BuildContext anchor, File file, {bool withTrash = false}) async {
    final bool wide = StorageService.simpleStyle;
    final bool grid = _bookshelfViewMode == 'grid';
    final bool customCover = _customCovers.containsKey(file.path);

    final List<(String, String, IconData, Color?)> items = [
      ('info', _tr('파일 정보', 'File Info', '文件信息', 'ファイル情報'), Icons.error_outline, null),
      ('share', _tr('공유', 'Share', '分享', '共有'), Icons.share_outlined, null),
      ('rename', _tr('이름 수정', 'Rename', '重命名', '名前変更'), Icons.edit_outlined, null),
      ('move_group', _tr('그룹 이동', 'Move Group', '移动分组', 'グループ移動'), Icons.drive_file_move_outline, null),
      if (grid) ('cover', _tr('표지 변경', 'Change Cover', '更换封面', '表紙を変更'), Icons.image_outlined, null),
      if (grid && customCover) ('cover_reset', _tr('원래 표지로', 'Original Cover', '恢复原封面', '元の表紙に戻す'), Icons.restore, null),
      if (withTrash) ('trash', _tr('휴지통 이동', 'Move to Trash', '移至回收站', 'ゴミ箱へ移動'), Icons.delete_outline, Colors.redAccent),
    ];

    // 4개면 2+2, 그 외에는 한 줄에 최대 3개씩 (파일 추가 창과 같은 96px 둥근 타일 배치)
    final int perRow = items.length == 4 ? 2 : 3;
    final List<List<(String, String, IconData, Color?)>> rows = [
      for (int i = 0; i < items.length; i += perRow)
        items.sublist(i, math.min(i + perRow, items.length)),
    ];

    Widget content(BuildContext ctx) {
      final cs = Theme.of(ctx).colorScheme;
      Widget tile((String, String, IconData, Color?) item) {
        final (id, label, icon, color) = item;
        final Color fg = color ?? cs.onSurface;
        return Expanded(
          child: Material(
            color: cs.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(18),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => Navigator.pop(ctx, id),
              child: SizedBox(
                height: 96,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(height: 30, child: Center(child: Icon(icon, size: 28, color: fg))),
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: fg)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }

      return SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, wide ? 20 : 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!wide) const SheetGrip(),
              Padding(
                padding: const EdgeInsets.only(left: 4, right: 4, bottom: 16),
                child: Row(
                  children: [
                    Icon(Icons.more_horiz_rounded, size: 26, color: cs.onSurface),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(_tr('파일 메뉴', 'File Menu', '文件菜单', 'ファイルメニュー'), style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
                    ),
                  ],
                ),
              ),
              for (int r = 0; r < rows.length; r++) ...[
                if (r > 0) const SizedBox(height: 10),
                Row(
                  children: [
                    for (int c = 0; c < rows[r].length; c++) ...[
                      if (c > 0) const SizedBox(width: 10),
                      tile(rows[r][c]),
                    ],
                  ],
                ),
              ],
            ],
          ),
        ),
      );
    }

    final String? action;
    if (!wide) {
      action = await showPullSheet<String>(
        context,
        sheetAnimationStyle: Anim.off.value ? AnimationStyle.noAnimation : null,
        builder: (ctx, scroll, physics) => SingleChildScrollView(controller: scroll, physics: physics, child: content(ctx)),
      );
    } else {
      action = await showViewerDialog<String>(
        context,
        (ctx) => Center(
          child: viewerPanel(
            ctx,
            color: Theme.of(ctx).colorScheme.surfaceContainerLow,
            elevation: 6,
            width: math.min(560, MediaQuery.sizeOf(ctx).width - 40),
            child: SingleChildScrollView(child: content(ctx)),
          ),
        ),
      );
    }
    if (!mounted || action == null) return;
    if (action == 'info') {
      _showFileInfo(file);
    } else if (action == 'share') {
      // PDF는 메모를 넣어서 (뷰어의 공유와 같음)
      shareFile(context, file.path, title: _formatDisplayFileName(file.path.split(Platform.pathSeparator).last));
    } else if (action == 'rename') {
      _renameFileDialog(file);
    } else if (action == 'move_group') {
      _assignGroupDialog(file);
    } else if (action == 'trash') {
      _moveFileToTrash(file);
    } else if (action == 'cover') {
      _changeCover(file);
    } else if (action == 'cover_reset') {
      _resetCover(file);
    }
  }

  /// 표지 변경: 갖고 있는 그림을 골라 이 파일의 표지로 씀 (앱 안에 복사해 둠)
  Future<void> _changeCover(File file) async {
    final result = await _pickFilesWithNotice(type: FileType.image, allowMultiple: false);
    final picked = result?.files.firstOrNull?.path;
    if (picked == null || !mounted) return;
    try {
      final dir = Directory('${(await getApplicationDocumentsDirectory()).path}/.covers');
      await dir.create(recursive: true);
      final ext = picked.split('.').last.toLowerCase();
      final out = File('${dir.path}/${DateTime.now().millisecondsSinceEpoch}.${ext.length <= 4 ? ext : 'jpg'}');
      await File(picked).copy(out.path);
      final old = _customCovers[file.path];
      await StorageService.setCustomCover(file.path, out.path);
      if (old != null) {
        try {
          await File(old).delete();
        } catch (_) {}
      }
      _customCovers = await StorageService.getCustomCovers();
      _globalThumbMemoryCache.remove(file.path);
      _cacheThumbnailFromFileSync(file.path, out.path, isRawOriginalImage: true);
      if (mounted) setState(() {});
    } catch (_) {
      if (!mounted) return;
      _showNotice(_tr('실패', 'Failed', '失败', '失敗'));
    }
  }

  /// 원래 표지로: 고른 표지를 지우고 파일에서 만든 표지를 다시 씀
  Future<void> _resetCover(File file) async {
    final old = _customCovers[file.path];
    await StorageService.setCustomCover(file.path, null);
    if (old != null) {
      try {
        await File(old).delete();
      } catch (_) {}
    }
    _customCovers = await StorageService.getCustomCovers();
    _globalThumbMemoryCache.remove(file.path);
    _getThumbNotifier(file.path).value = null;
    if (mounted) setState(() {});
    _ensureBookThumbnail(file);
  }

  /// [☰ 그룹] 단추를 눌렀을 때: 바로 아래로 그룹 목록 (고르기·끌어 순서 바꾸기·꾹 눌러 이름 수정/삭제·추가)
  Future<void> _showGroupJumpMenu() async {
    if (StorageService.simpleStyle) {
      final List<String> groups = _groups.where((g) => g != '전체').toList();
      final String? picked = await showViewerDialog<String>(
        context,
        (ctx) => Center(
          child: viewerPanel(
            ctx,
            color: Theme.of(ctx).colorScheme.surfaceContainerLow,
            elevation: 6,
            width: math.min(440, MediaQuery.sizeOf(ctx).width - 40),
            child: StatefulBuilder(
              builder: (ctx, setPanel) {
                final cs = Theme.of(ctx).colorScheme;
                return ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.65),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                _tr('그룹 목록', 'Groups', '分组列表', 'グループ一覧'),
                                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: () => Navigator.of(ctx).pop('__add__'),
                              icon: const Icon(Icons.add, size: 18),
                              label: Text(_tr('그룹 추가', 'Add Group', '添加分组', 'グループ追加')),
                            ),
                          ],
                        ),
                      ),
                      Flexible(
                        child: ListView(
                          shrinkWrap: true,
                          padding: const EdgeInsets.only(bottom: 12),
                          children: [
                            ListTile(
                              leading: const FolderDocsIcon(size: 20),
                              title: Text(_localizeGroupName('전체'), style: const TextStyle(fontWeight: FontWeight.w600)),
                              trailing: !_favoritesOnly && _selectedGroup == '전체' ? Icon(Icons.check, color: AppColors.mark(ctx)) : null,
                              onTap: () => Navigator.of(ctx).pop('전체'),
                            ),
                            for (final g in groups)
                              ListTile(
                                leading: _groupLeading(g, 20),
                                title: Text(_localizeGroupName(g), maxLines: 1, overflow: TextOverflow.ellipsis),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (!_favoritesOnly && _selectedGroup == g) Icon(Icons.check, color: AppColors.mark(ctx)),
                                    if (g != '미분류')
                                      PopupMenuButton<String>(
                                        icon: Icon(Icons.more_horiz, size: 20, color: cs.onSurfaceVariant),
                                        onSelected: (act) async {
                                          if (act == 'rename') {
                                            final next = await _renameGroupDialog(g);
                                            if (next != null) {
                                              final i = groups.indexOf(g);
                                              if (i >= 0) groups[i] = next;
                                              setPanel(() {});
                                            }
                                          } else if (act == 'delete') {
                                            final ok = await _confirmDeleteGroup(g);
                                            if (ok) {
                                              groups.remove(g);
                                              setPanel(() {});
                                            }
                                          }
                                        },
                                        itemBuilder: (_) => [
                                          PopupMenuItem(value: 'rename', child: Text(_tr('이름 수정', 'Rename', '重命名', '名前を変更'))),
                                          PopupMenuItem(value: 'delete', child: Text(_tr('그룹 삭제', 'Delete Group', '删除分组', 'グループ削除'))),
                                        ],
                                      ),
                                  ],
                                ),
                                onTap: () => Navigator.of(ctx).pop(g),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );
      if (!mounted || picked == null) return;
      if (picked == '__add__') {
        await _createNewGroupDialog();
        return;
      }
      setState(() {
        _closeSearch();
        _favoritesOnly = false;
        _selectedGroup = picked;
      });
      return;
    }
    final box = _allGroupChipKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    // 앱 전체를 크게 보는 태블릿에서도 단추 바로 아래에 오도록 (메뉴가 놓이는 화면 기준 좌표)
    final RenderObject? overlayBox = Navigator.of(context).overlay?.context.findRenderObject();
    final Offset topLeft = box.localToGlobal(Offset.zero, ancestor: overlayBox);
    final Rect anchor = topLeft & box.size;
    final picked = await Navigator.of(context).push<String>(
      GroupDropdownRoute(
        anchor: anchor,
        // 기본 스타일(아래 막대): 같은 목록이 밑에서 위로 / 심플(왼쪽 막대): 단추 오른쪽 옆으로
        fromBottom: !StorageService.simpleStyle,
        beside: StorageService.simpleStyle,
        showFav: !StorageService.simpleStyle, // 와이드: 즐겨찾기는 왼쪽 막대에 따로
        barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
        groups: _groups.where((g) => g != '전체').toList(),
        selected: _favoritesOnly && !StorageService.simpleStyle ? kFavoritesGroupKey : _selectedGroup,
        labelOf: _localizeGroupName,
        leadingOf: (g) {
          final ext = _groupFormatExt(g);
          return ext == null ? GroupFolderIcon(size: 20, color: Theme.of(context).colorScheme.onSurfaceVariant) : FileTypeIcon(ext: ext, size: 20);
        },
        allLeading: const FolderDocsIcon(size: 20),
        allLabel: _localizeGroupName('전체'),
        favLabel: _tr('즐겨찾기', 'Favorites', '收藏', 'お気に入り'),
        addLabel: _tr('그룹 추가', 'Add Group', '添加分组', 'グループ追加'),
        renameLabel: _tr('이름 수정', 'Rename', '重命名', '名前を変更'),
        deleteLabel: _tr('그룹 삭제', 'Delete Group', '删除分组', 'グループ削除'),
        onReorder: (order) {
          setState(() => _groups = ['전체', ...order]);
          StorageService.setGroupOrder(order);
        },
        onRename: _renameGroupDialog,
        onDelete: _confirmDeleteGroup,
        onAdd: _createNewGroupDialog,
      ),
    );
    if (!mounted) return;
    setState(() {
      if (picked == null) return;
      _closeSearch();
      if (picked == kFavoritesGroupKey) {
        _favoritesOnly = true;
      } else {
        _favoritesOnly = false;
        _selectedGroup = picked;
      }
    });
  }

  /// 그룹 이름 수정 (새 이름을 돌려줌, 취소하면 null)
  Future<String?> _renameGroupDialog(String group) async {
    final controller = TextEditingController(text: group);
    final name = await showPopDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_tr('이름 수정', 'Rename Group', '重命名分组', 'グループ名を変更'), style: const TextStyle(fontWeight: FontWeight.w800)),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 16, // 그룹 이름은 16글자까지
          decoration: InputDecoration(
            hintText: _tr('그룹 이름 입력', 'Enter group name', '输入分组名称', 'グループ名を入力'),
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(_tr('취소', 'Cancel', '取消', 'キャンセル'))),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: Text(_tr('저장', 'Save', '保存', '保存')),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || name == group || !mounted) return null;
    if (name == '전체' || name == '미분류' || name == _localizeGroupName('전체') || name == _localizeGroupName('미분류') || _groups.contains(name)) {
      _showNotice(_tr('이미 있음', 'Already exists', '已存在', 'すでにあります'));
      return null;
    }
    final ok = await StorageService.renameGroup(group, name);
    if (!ok) return null;
    if (_selectedGroup == group) _selectedGroup = name;
    await _loadLibrary();
    return name;
  }

  Future<bool> _confirmDeleteGroup(String groupName) async {
    if (groupName == '전체') {
      // '전체'는 편집 메뉴가 없어 실제로는 여기까지 오지 않음 (안전장치: 알림 없이 무시)
      return false;
    }

    final confirmed = await showPopDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_tr('그룹 삭제', 'Delete Group', '删除分组', 'グループ削除')),
        content: Text(
          _tr(
            '"$groupName" 그룹을 삭제할까요?\n그룹 안의 파일은 지워지지 않고 미분류로 옮겨져 [내 서재]에서 볼 수 있어요',
            'Delete group "$groupName"?\nFiles inside are kept, moved to Uncategorized and shown in [My Library]',
            '确定删除 "$groupName" 分组吗？\n组内文件不会删除，将移至未分类，可在[我的书架]中查看',
            '「$groupName」を削除しますか？\n中のファイルは削除されず、未分類に移り[マイライブラリ]で見られます',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(_tr('취소', 'Cancel', '取消', 'キャンセル'))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_tr('그룹 삭제', 'Delete', '删除分组', '削除')),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await StorageService.removeGroup(groupName);
      if (_selectedGroup == groupName) {
        _selectedGroup = '전체';
      }
      await _loadLibrary();
      return true;
    }
    return false;
  }

  /// 휴지통으로: 버릴 때마다 새 칸에 넣고, 메모·책갈피·읽던 자리·표지도 휴지통 파일 쪽으로 옮김
  /// → 같은 이름 파일을 다시 추가해도 새 파일로 따로 다루고, 휴지통에서 지워도 새로 추가한 파일은 그대로
  Future<void> _moveFileToTrash(File file, {bool reloadAfter = true}) async {
    final fileName = file.path.split(Platform.pathSeparator).last;
    final trashDir = await _getTrashDirectory();
    if (await file.exists()) {
      Directory slot = Directory('${trashDir.path}/${DateTime.now().microsecondsSinceEpoch}');
      while (slot.existsSync()) {
        slot = Directory('${slot.path}_');
      }
      await slot.create(recursive: true);
      final targetPath = '${slot.path}/$fileName';
      await file.copy(targetPath);
      await file.delete();
      await _moveBookIdentity(file.path, targetPath);
    }
    if (reloadAfter) {
      await _loadLibrary();
    }
  }

  /// 휴지통 파일을 서재로 되돌림 (같은 이름 파일이 서재에 있으면 '이름 (2)'처럼 새 이름으로)
  Future<void> _restoreFromTrash(File tf) async {
    if (!await tf.exists()) return;
    final appDir = await getApplicationDocumentsDirectory();
    final fileName = tf.path.split(Platform.pathSeparator).last;
    final restoredPath = _freeLibraryPath(appDir.path, fileName);
    await tf.copy(restoredPath);
    await tf.delete();
    await _moveBookIdentity(tf.path, restoredPath);
    _dropTrashSlot(tf);
  }

  /// 휴지통 파일을 영구 삭제 (그 파일의 메모·표지 등도 함께)
  Future<void> _deleteFromTrash(File tf) async {
    await StorageService.removeBookMetadata(tf.path);
    await _moveThumbs(tf.path, null);
    if (await tf.exists()) await tf.delete();
    _dropTrashSlot(tf);
  }

  void _dropTrashSlot(File tf) {
    try {
      final slot = tf.parent;
      if (slot.path.endsWith('.trash_bin')) return;
      if (slot.existsSync() && slot.listSync().isEmpty) slot.deleteSync();
    } catch (_) {}
  }

  static String _freeLibraryPath(String dir, String fileName) {
    String candidate = '$dir/$fileName';
    if (!File(candidate).existsSync()) return candidate;
    final dot = fileName.lastIndexOf('.');
    final base = dot > 0 ? fileName.substring(0, dot) : fileName;
    final ext = dot > 0 ? fileName.substring(dot) : '';
    for (int n = 2;; n++) {
      candidate = '$dir/$base ($n)$ext';
      if (!File(candidate).existsSync()) return candidate;
    }
  }

  /// 파일 경로에 묶인 정보(메모·책갈피·읽던 자리·그룹·즐겨찾기·추가 날짜·표지)를 새 경로로 옮김
  Future<void> _moveBookIdentity(String from, String to) async {
    await StorageService.migrateBookMetadata(from, to);
    await _moveThumbs(from, to);
    _customCovers = await StorageService.getCustomCovers();
  }

  /// 표지 그림 파일을 새 경로 이름으로 옮김 (to가 null이면 지움). 메모리에 올려 둔 표지도 비움
  Future<void> _moveThumbs(String from, String? to) async {
    final dir = '${(await getApplicationDocumentsDirectory()).path}/.thumbnails';
    final a = from.hashCode.toUnsigned(32).toString();
    final b = to?.hashCode.toUnsigned(32).toString();
    for (final pre in const ['thumb_v36_', 'thumb_d2_', 'thumb_d3_', 'thumb_s3_', 'thumb_e1_']) {
      final f = File('$dir/$pre$a.jpg');
      try {
        if (!f.existsSync()) continue;
        if (b == null) {
          f.deleteSync();
        } else {
          f.renameSync('$dir/$pre$b.jpg');
        }
      } catch (_) {}
    }
    _globalThumbMemoryCache.remove(from);
    _thumbNotifiers.remove(from);
  }

  Future<void> _moveSelectedFilesBatch() async {
    if (_selectedFilePaths.isEmpty) return;
    final candidateGroups = [
      ..._groups.where((g) => g != '전체'),
      if (!_groups.contains('미분류')) '미분류',
    ];

    final chosenGroup = await _showMainSheet<String>(
      (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 맨 위 회색 막대 + 제목까지 간격 (앱 설정 창과 같은 높이)
              const SheetGrip(below: 14),
              ListTile(
                leading: const Icon(Icons.drive_file_move_outline),
                title: Text(
                  _tr(
                    '선택한 ${_selectedFilePaths.length}개 파일 그룹 이동',
                    'Move ${_selectedFilePaths.length} Selected File(s)',
                    '移动所选 ${_selectedFilePaths.length} 个文件',
                    '選択した${_selectedFilePaths.length}個のファイルを移動',
                  ),
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              // 그룹마다 둥근 카드 (휴지통의 파일처럼), 이름 앞에 아이콘 (파일 형식 그룹은 형식 아이콘)
              ...candidateGroups.map((g) => _sheetCard(
                    ctx,
                    ListTile(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      leading: _groupLeading(g, 22),
                      title: Text(_localizeGroupName(g)),
                      onTap: () => Navigator.pop(ctx, g),
                    ),
                  )),
              const SizedBox(height: 10),
            ],
          ),
        ),
      ),
    );

    if (chosenGroup == null) return;

    for (final path in _selectedFilePaths) {
      await StorageService.setBookGroup(path, chosenGroup);
    }

    setState(() {
      _selectedFilePaths.clear();
      _isSelectionMode = false;
    });

    await _loadLibrary();
  }

  /// 고른 파일들을 즐겨찾기: 모두 이미 즐겨찾기면 빼고, 아니면 모두 넣음
  Future<void> _favoriteSelectedFilesBatch() async {
    if (_selectedFilePaths.isEmpty) return;
    final paths = Set<String>.of(_selectedFilePaths);
    final bool on = !paths.every(_favoritePaths.contains);
    await StorageService.setFavoriteBooks(paths, on);
    if (!mounted) return;
    setState(() {
      _favoritePaths = Set<String>.of(_favoritePaths);
      if (on) {
        _favoritePaths.addAll(paths);
      } else {
        _favoritePaths.removeAll(paths);
      }
      _selectedFilePaths.clear();
      _isSelectionMode = false;
    });
    await _loadLibrary();
  }

  Future<void> _deleteSelectedFilesBatch() async {
    if (_selectedFilePaths.isEmpty) return;
    final count = _selectedFilePaths.length;

    final confirmed = await showPopDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_tr('선택한 파일 삭제', 'Delete Selected Files', '删除所选文件', '選択したファイルを削除')),
        content: Text(
          _tr(
            '선택한 $count개의 파일을 휴지통으로 이동할까요?',
            'Move $count selected file(s) to Trash?',
            '是否将所选 $count 个文件移至回收站？',
            '選択した$count個のファイルをゴミ箱へ移動しますか？',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(_tr('취소', 'Cancel', '取消', 'キャンセル'))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_tr('삭제', 'Delete', '删除', '削除')),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    final targets = _allBooks.where((f) => _selectedFilePaths.contains(f.path)).toList();
    for (final f in targets) {
      await _moveFileToTrash(f, reloadAfter: false);
    }

    setState(() {
      _selectedFilePaths.clear();
      _isSelectionMode = false;
    });

    await _loadLibrary();
  }

  Future<void> _showTrashBinDialog() async {
    await _loadLibrary();
    if (!mounted) return;
    final double panelH = MediaQuery.of(context).size.height * 0.62;
    Widget buildTrashContent(BuildContext ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => SizedBox(
            height: panelH,
            child: Column(
              children: [
                // 머리줄(휴지통·모두 복원·비우기)을 살짝 아래로, 아래 회색 선 없이
                const SizedBox(height: 8),
                ListTile(
                  leading: const TrashLidIcon(open: false),
                  title: Text(
                    '${_tr("휴지통", "Trash", "回收站", "ゴミ箱")} (${_trashedBooks.length})',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  trailing: _trashedBooks.isNotEmpty
                      ? Row(mainAxisSize: MainAxisSize.min, children: [
                        // 모두 복원: 휴지통의 파일을 모두 서재로 되돌림 (비우기 왼쪽)
                        TextButton.icon(
                          style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8)),
                          icon: const Icon(Icons.restore_from_trash, size: 16),
                          label: Text(_tr('모두 복원', 'Restore All', '全部恢复', 'すべて復元')),
                          onPressed: () async {
                            for (final tf in List<File>.of(_trashedBooks)) {
                              await _restoreFromTrash(tf);
                            }
                            await _loadLibrary();
                            setModalState(() {});
                          },
                        ),
                        TextButton.icon(
                          style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8)),
                          icon: const TrashLidIcon(open: false, color: Colors.redAccent, size: 16),
                          label: Text(_tr('비우기', 'Empty', '清空', '空にする'), style: const TextStyle(color: Colors.redAccent)),
                          onPressed: () async {
                            final confirmEmpty = await showPopDialog<bool>(
                              context: ctx,
                              builder: (dCtx) => AlertDialog(
                                title: Text(_tr('비우기', 'Empty', '清空', '空にする')),
                                content: Text(_tr('휴지통의 모든 파일을 영구 삭제할까요?', 'Permanently delete all files in Trash?', '确定永久删除回收站中的所有文件吗？', 'ゴミ箱内のすべてのファイルを完全に削除しますか？')),
                                actions: [
                                  TextButton(onPressed: () => Navigator.pop(dCtx, false), child: Text(_tr('취소', 'Cancel', '取消', 'キャンセル'))),
                                  ElevatedButton(
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: Colors.redAccent,
                                      foregroundColor: Colors.white,
                                    ),
                                    onPressed: () => Navigator.pop(dCtx, true),
                                    child: Text(_tr('영구 삭제', 'Delete Forever', '永久删除', '完全削除')),
                                  ),
                                ],
                              ),
                            );
                            if (confirmEmpty == true) {
                              for (final tf in List<File>.of(_trashedBooks)) {
                                await _deleteFromTrash(tf);
                              }
                              await _loadLibrary();
                              setModalState(() {});
                            }
                          },
                        ),
                      ])
                      : null,
                ),
                Expanded(
                  child: _trashedBooks.isEmpty
                      ? Center(child: Text(_tr('휴지통이 비어 있어요', 'Trash is empty', '回收站为空', 'ゴミ箱は空です')))
                      // 메인 화면 목록형처럼 파일마다 둥근 카드
                      : ListView.builder(
                          // 창 위쪽에 생기던 빈 간격(상태표시줄 높이만큼 자동으로 들어가던 여백) 없앰
                          padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                          itemCount: _trashedBooks.length,
                          itemBuilder: (_, idx) {
                            final tf = _trashedBooks[idx];
                            final fileName = tf.path.split(Platform.pathSeparator).last;
                            final trashExt = fileName.contains('.') ? fileName.split('.').last.toLowerCase() : '';
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 5),
                              child: Container(
                              decoration: BoxDecoration(
                                // 창 바탕(회색)보다 한 단계 밝게
                                color: widget.isDarkMode ? const Color(0xFF34343A) : Theme.of(ctx).colorScheme.surfaceContainerLowest,
                                borderRadius: BorderRadius.circular(14),
                                boxShadow: [
                                  BoxShadow(color: Colors.black.withValues(alpha: widget.isDarkMode ? 0.28 : 0.13), blurRadius: 8, offset: const Offset(0, 2)),
                                ],
                              ),
                              child: Material(
                              type: MaterialType.transparency,
                              child: ListTile(
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                              contentPadding: const EdgeInsets.only(left: 16, right: 6),
                              // 파일 이름 앞: 그 파일 형식 아이콘
                              leading: FileTypeIcon(ext: trashExt),
                              title: Text(_formatDisplayFileName(fileName), maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: trashExt.isEmpty ? null : Text('[$trashExt]', style: const TextStyle(fontSize: 12)),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  TextButton.icon(
                                    icon: const Icon(Icons.restore_from_trash, size: 16),
                                    label: Text(_tr('복원', 'Restore', '恢复', '復元')),
                                    onPressed: () async {
                                      await _restoreFromTrash(tf);
                                      await _loadLibrary();
                                      setModalState(() {});
                                    },
                                  ),
                                  IconButton(
                                    icon: const TrashLidIcon(open: false),
                                    tooltip: _tr('영구 삭제', 'Delete Forever', '永久删除', '完全削除'),
                                    onPressed: () async {
                                      final confirmDelete = await showPopDialog<bool>(
                                        context: ctx,
                                        builder: (dCtx) => AlertDialog(
                                          title: Text(_tr('영구 삭제', 'Delete Forever', '永久删除', '完全削除')),
                                          content: Text(_tr('"$fileName" 파일을 영구 삭제할까요?', 'Permanently delete "$fileName"?', '确定永久删除 "$fileName" 吗？', '「$fileName」を完全に削除しますか？')),
                                          actions: [
                                            TextButton(
                                              onPressed: () => Navigator.pop(dCtx, false),
                                              child: Text(_tr('취소', 'Cancel', '取消', 'キャンセル')),
                                            ),
                                            ElevatedButton(
                                              style: ElevatedButton.styleFrom(
                                                backgroundColor: Colors.redAccent,
                                                foregroundColor: Colors.white,
                                              ),
                                              onPressed: () => Navigator.pop(dCtx, true),
                                              child: Text(_tr('영구 삭제', 'Delete Forever', '永久删除', '完全削除')),
                                            ),
                                          ],
                                        ),
                                      );
                                      if (confirmDelete == true) {
                                        await _deleteFromTrash(tf);
                                        await _loadLibrary();
                                        setModalState(() {});
                                      }
                                    },
                                  ),
                                ],
                              ),
                            ),
                            ),
                            ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
    setState(() => _trashPanelOpen = true);
    if (StorageService.simpleStyle) {
      await showViewerDialog<void>(
        context,
        (ctx) => Center(
          child: viewerPanel(
            ctx,
            color: Theme.of(ctx).colorScheme.surfaceContainerLow,
            elevation: 6,
            width: math.min(500, MediaQuery.sizeOf(ctx).width - 40),
            child: buildTrashContent(ctx),
          ),
        ),
      );
    } else {
      final box = _trashBtnKey.currentContext?.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        final RenderObject? overlayBox = Navigator.of(context).overlay?.context.findRenderObject();
        final Rect anchor = box.localToGlobal(Offset.zero, ancestor: overlayBox) & box.size;
        await Navigator.of(context).push<void>(PopPanelRoute<void>(
          anchor: anchor,
          width: 400,
          fromBottom: true,
          beside: false,
          barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
          builder: buildTrashContent,
        ));
      }
    }
    if (mounted) setState(() => _trashPanelOpen = false);
  }

  Future<void> _assignGroupDialog(File file) async {
    final candidateGroups = [
      ..._groups.where((g) => g != '전체'),
      if (!_groups.contains('미분류')) '미분류',
    ];
    await _showMainSheet<void>(
      (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 맨 위 회색 막대 + 제목까지 간격 (앱 설정 창과 같은 높이)
              const SheetGrip(below: 14),
              ListTile(
                leading: const Icon(Icons.drive_file_move_outline),
                title: Text(_tr('파일 그룹 이동', 'Move to Group', '移动分组', 'グループ移動'), style: const TextStyle(fontWeight: FontWeight.w800)),
              ),
              // 그룹마다 둥근 카드 (휴지통의 파일처럼), 이름 앞에 아이콘 (파일 형식 그룹은 형식 아이콘)
              ...candidateGroups.map((g) => _sheetCard(
                    ctx,
                    ListTile(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      leading: _groupLeading(g, 22),
                      title: Text(_localizeGroupName(g)),
                      onTap: () async {
                        await StorageService.setBookGroup(file.path, g);
                        if (ctx.mounted) Navigator.pop(ctx);
                        _loadLibrary();
                      },
                    ),
                  )),
              const SizedBox(height: 10),
            ],
          ),
        ),
      ),
    );
  }

  /// 우측 상단 톱니바퀴 '앱 설정' 화면 (항목을 누르면 아래에서 고르기 창이 올라옴)
  /// 화면 전체 높이의 창으로 띄워서, 맨 위에서 아래로 끌면 내려가며 닫힌다.
  /// 앱 설정 창이 열려 있는지 (와이드 막대의 설정 칸 표시)
  bool _settingsOpen = false;

  Future<void> _showGlobalSettingsDialog() async {
    if (!mounted) return;
    setState(() {
      _gearTurns += 0.5;
      _settingsOpen = true;
    });
    try {
      await _showGlobalSettingsDialogInner();
    } finally {
      if (mounted) {
        setState(() {
          _gearTurns -= 0.5;
          _settingsOpen = false;
        });
      }
    }
  }

  Future<void> _showGlobalSettingsDialogInner() async {
    // 앱 설정 내용 (스크롤 컨트롤러·스크롤 방식은 창 모양에 따라)
    Widget settings(ScrollController? scroll, ScrollPhysics? physics) => AppSettingsScreen(
      asSheet: true,
      scrollController: scroll,
      scrollPhysics: physics,
      appLang: widget.appLang,
      themeMode: widget.themeMode,
      onChangeThemeMode: widget.onChangeThemeMode,
      viewMode: _bookshelfViewMode,
      hideExtension: _hideFileExtension,
      hideGroupName: _hideGroupName,
      hideThumbnails: _hideThumbnails,
      onChangeHideThumbnails: (hide) async {
        await StorageService.setHideThumbnails(hide);
        _afterToggle(() => _hideThumbnails = hide);
      },
      onChangeHideGroupName: (hide) async {
        await StorageService.setHideGroupName(hide);
        _afterToggle(() => _hideGroupName = hide);
      },
      hidePageCount: _hidePageCount,
      onChangeHidePageCount: (hide) async {
        await StorageService.setHidePageCount(hide);
        _afterToggle(() => _hidePageCount = hide);
      },
      onChangeLanguage: widget.onChangeLanguage,
      onChangeViewMode: (mode) async {
        await StorageService.setBookshelfViewMode(mode);
        _afterToggle(() => _bookshelfViewMode = mode);
        // 표지형으로 바꾸면 아직 표지가 없는 한글·워드 문서의 첫 페이지를 만든다
        if (mode == 'grid') {
          for (final f in _allBooks) {
            if (!_globalThumbMemoryCache.containsKey(f.path) || _wantsSharpDocThumb(f.path)) _ensureBookThumbnail(f);
          }
        }
      },
      onChangeHideExtension: (hide) async {
        await StorageService.setHideFileExtension(hide);
        _afterToggle(() => _hideFileExtension = hide);
      },
      onOpenGuide: (lang) => Navigator.push(
        context,
        PushAsideRoute(builder: (_) => ButtonGuideScreen(appLang: lang)),
      ),
    );

    if (StorageService.simpleStyle) {
      // 와이드: 화면 가운데에서 커지며 (회색 막대 없이)
      await showViewerDialog<void>(
        context,
        (ctx) {
          final Size size = MediaQuery.sizeOf(ctx);
          // 전체 화면 설정을 열면 창(둥근 네모)째로 함께 왼쪽으로 밀려남
          return PushAsideShift(
            child: Center(
              child: viewerPanel(
                ctx,
                color: Theme.of(ctx).colorScheme.surface,
                elevation: 6,
                width: math.min(560, size.width - 40),
                child: SizedBox(height: math.min(size.height * 0.82, 760), child: settings(null, null)),
              ),
            ),
          );
        },
      );
      return;
    }
    final sheetCtrl = BottomSheet.createAnimationController(this);
    if (Anim.off.value) {
      sheetCtrl.duration = Duration.zero;
      sheetCtrl.reverseDuration = Duration.zero;
    }
    await showModalBottomSheet(
      sheetAnimationStyle: Anim.off.value ? AnimationStyle.noAnimation : null,
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      enableDrag: false,
      // 창 바탕은 안쪽에서 직접 그림: 전체 화면 설정을 열 때 창(둥근 네모)째로 함께 밀려나게
      backgroundColor: Colors.transparent,
      elevation: 0,
      clipBehavior: Clip.none,
      // 화면 아래쪽 72% 정도까지만 올라옴 (위쪽 서재가 조금 더 보이게). 양옆은 살짝 띄움 (다른 아래 창과 같게)
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.72, maxWidth: math.min(640.0, MediaQuery.of(context).size.width - 16)),
      transitionAnimationController: sheetCtrl,
      // 앱 설정에서 전체 화면을 열면 설정 창도 왼쪽으로 함께 밀려남
      builder: (sheetCtx) => PushAsideShift(
        child: Material(
          color: Theme.of(sheetCtx).colorScheme.surfaceContainerLow,
          elevation: 1,
          shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
          clipBehavior: Clip.antiAlias,
          child: SheetPullToClose(
            controller: sheetCtrl,
            builder: (ctx, scroll, physics) => settings(scroll, physics),
          ),
        ),
      ),
    );
    disposeSheetControllerWhenDone(sheetCtrl);
  }

  /// 즐겨찾기 켜기/끄기: 책갈피가 먼저 움직이고, 잠시 뒤 즐겨찾기 순서로 목록을 다시 정렬한다
  // 즐겨찾기로 자리가 바뀔 때: 가운데로 작아지며 사라졌다가, 새 자리에서 가운데부터 커지며 나타남
  final Set<String> _favShrinking = {};
  final Map<String, DateTime> _favGrowAt = {};

  Future<void> _toggleFavorite(File file) async {
    final path = file.path;
    setState(() {
      _favoritePaths = Set<String>.of(_favoritePaths);
      if (!_favoritePaths.remove(path)) _favoritePaths.add(path);
    });
    await StorageService.toggleFavoriteBook(path);
    // 지금 보이는 목록에서 자리가 그대로면 (예: 맨 위 파일을 즐겨찾기) 줄어들었다 커지는 움직임 없이 책갈피만 바꿈
    if (!_favoriteMovesFile(path)) {
      if (!mounted) return;
      await _loadLibrary();
      return;
    }
    // 책갈피가 움직이는 모습을 잠깐 보여 준 뒤
    await Future<void>.delayed(const Duration(milliseconds: 160));
    if (!mounted) return;
    setState(() => _favShrinking.add(path));
    await Future<void>.delayed(const Duration(milliseconds: 170));
    if (!mounted) return;
    await _loadLibrary();
    if (!mounted) return;
    setState(() {
      _favShrinking.remove(path);
      _favGrowAt[path] = DateTime.now();
    });
  }

  /// 목록형에서 오른쪽으로 밀어 즐겨찾기: 밀려 나간 줄은 바로 빠지고(같은 화면에서),
  /// 즐겨찾기 순서대로 다시 줄 세운 새 자리에 오른쪽에서 밀려 들어옴
  void _favoriteBySwipe(File file) {
    final path = file.path;
    final favs = Set<String>.of(_favoritePaths);
    if (!favs.remove(path)) favs.add(path);
    setState(() {
      _favoritePaths = favs;
      _allBooks = List<File>.of(_allBooks)
        ..sort((a, b) => _libCompare(a, b, favs));
      _favGrowAt[path] = DateTime.now();
    });
    unawaited(() async {
      await StorageService.toggleFavoriteBook(path);
      if (mounted) await _loadLibrary();
    }());
  }

  /// 즐겨찾기를 바꾼 뒤 지금 보이는 목록(그룹)에서 이 파일의 자리가 바뀌는가 (즐겨찾기 먼저, 그다음 이름 순)
  bool _favoriteMovesFile(String path) {
    if (_searchOpen) return false; // 검색 결과는 이름 순서라 자리가 바뀌지 않음
    final visible = _selectedGroup == '전체'
        ? List<File>.of(_allBooks)
        : _allBooks.where((f) => (_bookGroupMap[f.path] ?? '미분류') == _selectedGroup).toList();
    final before = visible.indexWhere((f) => f.path == path);
    if (before < 0) return false;
    final after = List<File>.of(visible)
      ..sort((a, b) => _libCompare(a, b, _favoritePaths));
    return after.indexWhere((f) => f.path == path) != before;
  }

  Widget _favPop(String path, Widget child, {bool slide = false}) =>
      _FavoritePop(shrinking: _favShrinking.contains(path), growAt: _favGrowAt[path], slide: slide, child: child);

  /// 파일 목록에 보여 줄 쪽 (예: (6/983)) — 읽던 쪽, 연 적 없으면 (1/전체), 아직 못 셌으면 빈 문자열
  String _pageLabelText(String path) {
    final lbl = _bookPageLabelMap[path];
    return lbl == null ? '' : '($lbl)';
  }

  /// 표지형(썸네일) 그리드 카드:
  /// - 고화질 첫 페이지 썸네일 (FilterQuality.high)
  /// - 휴대폰 한 화면에 9개(3×3) 들어가는 크기
  /// - 왼쪽 위 즐겨찾기 책갈피, 하단 점 3개(이름 변경 / 그룹 이동 / 휴지통 이동)
  /// - 진행바 및 진행률(%) 제거 (#11)
  /// - 그룹 이름은 [전체] 탭에서만 표시하고 개별 그룹 탭에서는 숨김 (#10), 그 오른쪽(또는 그 자리)에 마지막으로 읽은 쪽 (지금/전체)
  Widget _buildGridBookCard(File file) {
    final rowKey = _fileRowKeys.putIfAbsent(file.path, () => GlobalKey());
    final rawFileName = file.path.split(Platform.pathSeparator).last;
    final displayFileName = _formatDisplayFileName(rawFileName);
    final grp = _bookGroupMap[file.path] ?? '미분류';
    final grpDisplay = _localizeGroupName(grp);
    final bool showGroupLabel = _selectedGroup == '전체' && !_hideGroupName;
    final isSelected = _selectedFilePaths.contains(file.path);
    final isFavorite = _favoritePaths.contains(file.path);
    final lowerExt = rawFileName.split('.').last.toLowerCase();
    final thumbNotifier = _getThumbNotifier(file.path);


    return RepaintBoundary(
      child: Container(
        key: rowKey,
        child: GestureDetector(
          onLongPress: () {
            if (_activeBookshelfPointers.length >= 2) return;
            setState(() {
              final bool targetSelect = !_isSelectionMode ? true : !isSelected;
              _isSelectionMode = true;
              _isDragSelecting = true;
              _dragTargetSelectState = targetSelect;
              _lastDragTouchedPath = file.path;
              if (targetSelect) {
                _selectedFilePaths.add(file.path);
              } else {
                _selectedFilePaths.remove(file.path);
              }
            });
          },
          onTap: () {
            if (_activeBookshelfPointers.length >= 2) return;
            if (_isSelectionMode) {
              setState(() {
                if (isSelected) {
                  _selectedFilePaths.remove(file.path);
                  if (_selectedFilePaths.isEmpty) {
                    _isSelectionMode = false;
                  }
                } else {
                  _selectedFilePaths.add(file.path);
                }
              });
            } else {
              _openFile(file);
            }
          },
          child: Card(
            elevation: isSelected ? 4 : 2,
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              // 고른 파일 테두리: 대표 색 (다크 테마는 잘 보이게 테마의 밝은 강조색)
              side: isSelected
                  ? BorderSide(color: widget.isDarkMode ? Theme.of(context).colorScheme.primary : AppColors.of(context), width: 2.4)
                  : BorderSide(
                      color: widget.isDarkMode ? Colors.white12 : Colors.black12,
                      width: 1.0,
                    ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 상단: 고화질 파일 첫 페이지 썸네일 영역 + 왼쪽 위 즐겨찾기 책갈피
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Container(
                        color: widget.isDarkMode ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9),
                        child: ValueListenableBuilder<ImageProvider?>(
                          valueListenable: thumbNotifier,
                          builder: (context, thumbProvider, _) {
                            // 표지 그림 끄기: 사용자가 고른 표지가 아니면 아이콘만
                            if (thumbProvider != null && (!_hideThumbnails || _customCovers.containsKey(file.path))) {
                              final bool slides = (lowerExt == 'pptx' || lowerExt == 'ppt') && !_customCovers.containsKey(file.path);
                              return Image(
                                image: thumbProvider,
                                // 슬라이드(가로)는 잘리지 않게 전체를 보여 준다
                                fit: slides ? BoxFit.contain : BoxFit.cover,
                                alignment: slides ? Alignment.center : Alignment.topCenter,
                                gaplessPlayback: true,
                                filterQuality: FilterQuality.low,
                                errorBuilder: (_, __, ___) => Center(
                                  child: FileTypeIcon(ext: lowerExt, size: 34),
                                ),
                              );
                            }
                            return Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  FileTypeIcon(ext: lowerExt, size: 32),
                                  const SizedBox(height: 4),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    // 파일 형식 글자: 다크 테마는 어두운 바탕에 잘 보이는 밝은 회색
                                    decoration: BoxDecoration(
                                      color: widget.isDarkMode ? Colors.white.withValues(alpha: 0.10) : const Color(0xFF7CB342).withValues(alpha: 0.16),
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Text(
                                      lowerExt.toUpperCase(),
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                        color: widget.isDarkMode ? const Color(0xFFD7D7DC) : const Color(0xFF4E7A1E),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                      if (_isSelectionMode)
                        Positioned(
                          top: 4,
                          left: 4,
                          child: Container(
                            decoration: BoxDecoration(
                              color: Colors.black54,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: SizedBox(
                              width: 24,
                              height: 24,
                              child: Checkbox(
                                value: isSelected,
                                visualDensity: VisualDensity.compact,
                                side: const BorderSide(color: Colors.white, width: 1.5),
                                onChanged: (v) {
                                  setState(() {
                                    if (v == true) {
                                      _selectedFilePaths.add(file.path);
                                    } else {
                                      _selectedFilePaths.remove(file.path);
                                      if (_selectedFilePaths.isEmpty) {
                                        _isSelectionMode = false;
                                      }
                                    }
                                  });
                                },
                              ),
                            ),
                          ),
                        ),
                      // 왼쪽 위 끝에 걸친 즐겨찾기 책갈피
                      if (!_isSelectionMode)
                        Positioned(
                          top: 0,
                          left: 4, // 둥근 모서리를 피해 살짝 안쪽
                          child: FavoriteRibbon(
                            active: isFavorite,
                            onImage: true,
                            width: 18,
                            height: 27,
                            extraHitArea: 38, // 표지형 즐겨찾기 띠 터치·잡아당기기 작동 범위 확대,
                            onTap: () => _toggleFavorite(file),
                          ),
                        ),
                      // 표지형에도 목록형처럼 즐겨찾기 띠 위에 꽂힌 진한 가로줄 표시
                      if (!_isSelectionMode)
                        Positioned(
                          top: 0,
                          left: 7,
                          child: IgnorePointer(
                            child: Container(
                              width: 26,
                              height: 2.5,
                              decoration: BoxDecoration(
                                color: widget.isDarkMode ? Colors.white70 : Colors.black54,
                                borderRadius: BorderRadius.circular(1.25),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                // 하단: 파일 제목 + 점 3개(이름 변경/그룹 이동) 아이콘 + ([전체] 탭일 때만 그룹 이름 표시)
                Container(
                  padding: const EdgeInsets.fromLTRB(7, 4, 2, 5),
                  color: widget.isDarkMode ? const Color(0xFF0F172A) : Colors.white,
                  // 그룹 이름·쪽 표시가 없으면 이름 줄을 칸 가운데에 (높이는 그대로, 생기면 다시 위로)
                  child: Builder(builder: (_) {
                    final meta = _fileMetaText(file.path, grpDisplay, showGroupLabel);
                    final Widget nameRow =
                      Row(
                        children: [
                          // 파일 이름 앞 형식 아이콘
                          FileTypeIcon(ext: lowerExt, size: 15),
                          const SizedBox(width: 3),
                          Expanded(
                            child: Text(
                              displayFileName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (!_isSelectionMode)
                            SizedBox(
                              width: 24,
                              height: 24,
                              // 세로 점 3개: 그룹 목록처럼 아이콘에서 커져 나오는 메뉴
                              child: Builder(
                                builder: (btnCtx) => IconButton(
                                  padding: EdgeInsets.zero,
                                  iconSize: 17,
                                  icon: const Icon(Icons.more_vert, size: 15),
                                  tooltip: _tr('메뉴', 'More', '更多', 'メニュー'),
                                  onPressed: () => _showFileMenu(btnCtx, file, withTrash: true),
                                ),
                              ),
                            ),
                        ],
                      );
                    final Widget column = Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        nameRow,
                        const SizedBox(height: 1),
                        Text(
                          // 그룹 이름 오른쪽에 마지막으로 읽은 쪽 (특정 그룹 탭에서는 쪽만)
                          meta.isEmpty ? ' ' : meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            color: widget.isDarkMode ? Colors.white60 : Colors.black54,
                          ),
                        ),
                      ],
                    );
                    if (meta.isNotEmpty) return column;
                    return Stack(
                      children: [
                        IgnorePointer(child: ExcludeSemantics(child: Opacity(opacity: 0, child: column))),
                        Positioned.fill(child: Align(alignment: Alignment.centerLeft, child: nameRow)),
                      ],
                    );
                  }),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 서재는 상태표시줄이 보이므로 그 높이를 기억 (파일 화면 본문 자리용)
    final double stableTop = SystemBars.stableTop(context);
    final String query = _searchQuery.trim().toLowerCase();
    String nameOf(File f) => f.path.split(Platform.pathSeparator).last;
    final List<File> filteredBooks = _searchBody
        // 검색 중: 검색어가 없으면 파일을 보여 주지 않고, 있으면 이름에 들어간 파일을 이름 순서대로 (모든 그룹에서)
        ? (query.isEmpty
            ? <File>[]
            : (_allBooks.where((f) => nameOf(f).toLowerCase().contains(query)).toList()
              ..sort((a, b) => LibraryNav.naturalCompare(nameOf(a).toLowerCase(), nameOf(b).toLowerCase()))))
        : _favoritesOnly
            ? _allBooks.where((f) => _favoritePaths.contains(f.path)).toList()
            : _selectedGroup == '전체'
            ? _allBooks
            : _allBooks.where((f) => (_bookGroupMap[f.path] ?? '미분류') == _selectedGroup).toList();
    _visibleBooksNow = filteredBooks;

    return PopScope(
      canPop: !_isSelectionMode && !_searchOpen && !_favoritesOnly,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _searchOpen) {
          _closeSearch();
          return;
        }
        if (!didPop && _favoritesOnly && !_isSelectionMode) {
          setState(() => _favoritesOnly = false);
          return;
        }
        if (!didPop && _isSelectionMode) {
          setState(() {
            _isSelectionMode = false;
            _selectedFilePaths.clear();
            _isDragSelecting = false;
          });
        }
      },
      child: // 파일 화면에서 돌아오는 동안(상태표시줄이 아직 숨어 있을 때)도 위쪽 여백을 그대로: 다 돌아온 뒤 서재가 아래로 툭 밀리지 않게
      MediaQuery(
      data: () {
        final mq = MediaQuery.of(context);
        if (mq.padding.top >= stableTop) return mq;
        return mq.copyWith(padding: mq.padding.copyWith(top: stableTop), viewPadding: mq.viewPadding.copyWith(top: math.max(mq.viewPadding.top, stableTop)));
      }(),
      child: // 와이드처럼 위 막대가 없을 때도 상태표시줄은 투명(서재 바탕색이 보이게), 아이콘은 테마에 맞게
      AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: widget.isDarkMode ? Brightness.light : Brightness.dark,
        statusBarBrightness: widget.isDarkMode ? Brightness.dark : Brightness.light,
      ),
      child: Scaffold(
      appBar: _isSelectionMode
          ? AppBar(
              leading: IconButton(
                icon: const Icon(Icons.close),
                onPressed: () {
                  setState(() {
                    _isSelectionMode = false;
                    _selectedFilePaths.clear();
                  });
                },
              ),
              title: Text(
                _tr(
                  '${_selectedFilePaths.length}개 선택됨',
                  '${_selectedFilePaths.length} Selected',
                  '已选择 ${_selectedFilePaths.length} 项',
                  '${_selectedFilePaths.length}個選択中',
                ),
              ),
              // 파일 여러 개 선택 창 상단에서 전체 선택 옆의 '그룹이동', '쓰레기통' 아이콘 삭제! (하단 버튼만 유지)
              actions: [
                TextButton(
                  onPressed: () {
                    setState(() {
                      if (_selectedFilePaths.length == filteredBooks.length) {
                        _selectedFilePaths.clear();
                      } else {
                        _selectedFilePaths.addAll(filteredBooks.map((f) => f.path));
                      }
                    });
                  },
                  child: Text(_tr('전체 선택', 'Select All', '全选', 'すべて選択')),
                ),
              ],
            )
          // 심플 스타일: 위 막대 없이 왼쪽 아이콘 막대 / 기본 스타일: 위에는 제목과 검색
          : StorageService.simpleStyle
              ? null
              // 컴팩트: 검색을 열면 '내 서재' 글자는 사라지고 검색 줄이 위 막대 가운데에
              : AppBar(
                  titleSpacing: 16,
                  title: Stack(
                    alignment: Alignment.centerLeft,
                    children: [
                      FadeTransition(
                        opacity: ReverseAnimation(_searchCurve),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_tr('내 서재', 'My Library', '我的书架', 'マイライブラリ'), style: const TextStyle(fontWeight: FontWeight.w800)),
                            // 다른 그룹·즐겨찾기를 보고 있으면: 내 서재 | [아이콘] 그룹 이름
                            if (_favoritesOnly || _selectedGroup != '전체') ...[
                              Container(
                                width: 1.6,
                                height: 22,
                                margin: const EdgeInsets.symmetric(horizontal: 14),
                                color: Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
                              ),
                              Builder(builder: (context) {
                                final (icon, label) = _currentGroupLook();
                                return Row(mainAxisSize: MainAxisSize.min, children: [
                                  SizedBox(width: 24, height: 24, child: Center(child: icon)),
                                  const SizedBox(width: 8),
                                  ConstrainedBox(
                                    constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.45),
                                    child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                                  ),
                                ]);
                              }),
                            ],
                          ],
                        ),
                      ),
                      _buildSearchArea(),
                    ],
                  ),
                ),
      body: SafeArea(
        // 심플: 왼쪽에 아이콘 막대, 오른쪽에 파일 (검색을 열면 파일 위에 검색 줄)
        child: _simpleFrame(Column(
          children: [
            if (StorageService.simpleStyle) _buildSimpleSearchStrip(),
            Expanded(
              // 검색을 열면 오른쪽에서 빈 쪽이 밀고 들어오며 파일 목록 쪽을 왼쪽으로 밀어냄 (닫으면 반대로)
              child: _searchSlide(
              // 검색 중 빈 곳(파일이 아닌 곳)을 누르면 검색을 닫음 (파일을 누르면 파일이 먼저 받음)
              child: GestureDetector(
                behavior: _searchOpen ? HitTestBehavior.opaque : HitTestBehavior.deferToChild,
                onTap: _searchOpen ? _closeSearch : null,
                child: filteredBooks.isEmpty && _searchBody
                  // 검색 중: 검색어가 없으면 아무것도, 찾은 파일이 없으면 짧게 알림
                  ? (query.isEmpty
                      // 가로 폭 전체를 차지해야 빈 곳을 눌렀을 때 검색이 닫힘 (크기 0이면 눌림을 못 받음)
                      ? const SizedBox.expand()
                      // 자판이 올라오고 내려가도 문구가 움직이지 않게: 위에서부터 같은 자리에 둠
                      : Align(
                          alignment: Alignment.topCenter,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 96),
                            child: Text(
                              _tr('찾은 파일이 없어요', 'No matching files', '没有找到文件', '該当するファイルがありません'),
                              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                            ),
                          ),
                        ))
                  : filteredBooks.isEmpty
                  // 빈 그룹(전체·북마크 포함): 합치기 버튼 없이 안내 글만
                  ? Center(
                      child: Text(
                        _favoritesOnly
                            ? _tr('즐겨찾기한 파일이 없어요', 'No favorite files', '没有收藏的文件', 'お気に入りのファイルはありません')
                            : _tr('파일이 없어요', 'No files', '没有文件', 'ファイルがありません'),
                        style: TextStyle(fontSize: 15, color: Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                    )
                  : Row(
                      children: [
                        Expanded(
                          child: _withPullRefresh(Listener(
                              behavior: HitTestBehavior.translucent,
                      // 선택: 파일을 꾹 누른 채 드래그 / 그냥 드래그: 목록 스크롤
                      // (꾹 누름이 인식되면 목록 스크롤은 자동으로 멈추고 선택만 진행됨)
                      onPointerDown: (event) {
                        _activeBookshelfPointers[event.pointer] = event.position;
                        if (_activeBookshelfPointers.length >= 2 && _isDragSelecting) {
                          setState(() => _isDragSelecting = false);
                        }
                      },
                      onPointerMove: (event) {
                        _activeBookshelfPointers[event.pointer] = event.position;
                        if (_isSelectionMode && _isDragSelecting && _activeBookshelfPointers.length < 2) {
                          _applyDragSelectionAtGlobalPos(event.position);
                        }
                      },
                      onPointerUp: (event) {
                        _activeBookshelfPointers.remove(event.pointer);
                        if (_activeBookshelfPointers.isEmpty) {
                          if (_isDragSelecting) {
                            setState(() => _isDragSelecting = false);
                          }
                          _lastDragTouchedPath = null;
                        }
                      },
                      onPointerCancel: (event) {
                        _activeBookshelfPointers.remove(event.pointer);
                        if (_activeBookshelfPointers.isEmpty) {
                          if (_isDragSelecting) {
                            setState(() => _isDragSelecting = false);
                          }
                          _lastDragTouchedPath = null;
                        }
                      },
                      child: _bookshelfViewMode == 'grid'
                          ? LayoutBuilder(
                              builder: (context, constraints) {
                                // 기본: 휴대폰 기준 한 페이지에 9개(가로 3개 × 세로 3개)가 들어갈 정도로 크기 자동 조절
                                // 심플: 한 화면에 12개 (세로 화면 3개 × 4줄, 가로 화면 4개 × 3줄)
                                final bool simple = StorageService.simpleStyle;
                                final bool land = constraints.maxWidth > constraints.maxHeight;
                                final int crossCount = simple && land ? 4 : 3;
                                final int rowCount = simple ? (land ? 3 : 4) : 3;
                                const double hPad = 10.0;
                                const double vPad = 8.0;
                                const double crossSpacing = 8.0;
                                const double mainSpacing = 8.0;
                                final double cellW = ((constraints.maxWidth - (hPad * 2) - (crossSpacing * (crossCount - 1))) / crossCount).clamp(80.0, 420.0);
                                final double targetCellH = ((constraints.maxHeight - (vPad * 2) - (mainSpacing * (rowCount - 1))) / rowCount).clamp(simple ? 110.0 : 130.0, 290.0);
                                final double childAspect = simple ? cellW / targetCellH : (cellW / targetCellH).clamp(0.50, 0.98);

                                return GridView.builder(
                                  controller: _bookshelfScrollController,
                                  scrollCacheExtent: const ScrollCacheExtent.pixels(3000.0),
                                  physics: const AlwaysScrollableScrollPhysics(),
                                  padding: EdgeInsets.fromLTRB(hPad, vPad, hPad, simple ? vPad : 16),
                                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: crossCount,
                                    crossAxisSpacing: crossSpacing,
                                    mainAxisSpacing: mainSpacing,
                                    childAspectRatio: childAspect,
                                  ),
                                  itemCount: filteredBooks.length,
                                  itemBuilder: (context, index) {
                                    final bookFile = filteredBooks[index];
                                    return _KeepAliveBookItem(
                                      key: ValueKey(bookFile.path),
                                      child: _favPop(bookFile.path, _buildGridBookCard(bookFile)),
                                    );
                                  },
                                );
                              },
                            )
                          // 목록형: 파일 사이 구분선 없이
                          // 심플 스타일: 한 화면에 12개 (세로 1줄 × 12, 가로 2줄 × 6)
                          : LayoutBuilder(builder: (context, lc) {
                        Widget listItem(BuildContext context, int index) {
                          final file = filteredBooks[index];
                          final rowKey = _fileRowKeys.putIfAbsent(file.path, () => GlobalKey());
                        final rawFileName = file.path.split(Platform.pathSeparator).last;
                        final displayFileName = _formatDisplayFileName(rawFileName);
                        final grp = _bookGroupMap[file.path] ?? '미분류';
                        final isSelected = _selectedFilePaths.contains(file.path);
                        final isFavorite = _favoritePaths.contains(file.path);
                        final lowerExt = rawFileName.split('.').last.toLowerCase();

                        // 그림자(가장자리)는 제자리에 두고, 밀 때는 흰 카드만 움직임
                        return _favPop(file.path, Padding(
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            boxShadow: [
                              // 라이트: 카드와 바탕이 같은 흰색이라 그림자를 조금 더 진하게
                              BoxShadow(color: Colors.black.withValues(alpha: widget.isDarkMode ? 0.28 : 0.13), blurRadius: 8, offset: const Offset(0, 2)),
                            ],
                          ),
                          // 밀 때 뒤에 보이는 색은 카드 뒤에 통째로 깔아 둠 (카드의 둥근 귀퉁이 옆까지 빈틈없이)
                          child: Stack(
                          // 심플 스타일은 칸 높이가 정해져 있어 카드가 칸을 꽉 채움
                          fit: StorageService.simpleStyle ? StackFit.expand : StackFit.loose,
                          children: [
                          Positioned.fill(
                            child: ValueListenableBuilder<DismissDirection?>(
                              valueListenable: _swipeDirOf('${file.path}|$isFavorite'),
                              builder: (context, dir, _) => dir == null
                                  ? const SizedBox.shrink()
                                  : dir == DismissDirection.startToEnd
                                      ? _listCardBack(
                            color: Colors.amber.shade600,
                            alignment: Alignment.centerLeft,
                            child: Row(
                              children: [
                                Icon(isFavorite ? Icons.bookmark_remove_outlined : Icons.bookmark_add_outlined, color: Colors.white, shadows: AppColors.whiteTextShadows),
                                const SizedBox(width: 6),
                                Text(
                                  isFavorite
                                      ? _tr('즐겨찾기 해제', 'Remove Favorite', '取消收藏', 'お気に入り解除')
                                      : _tr('즐겨찾기', 'Favorite', '收藏', 'お気に入り'),
                                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, shadows: AppColors.whiteTextShadows),
                                ),
                              ],
                            ),
                          )
                                      : _listCardBack(
                            color: Colors.redAccent,
                            alignment: Alignment.centerRight,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                const TrashLidIcon(open: false, color: Colors.white),
                                const SizedBox(width: 6),
                                Text(_tr('휴지통 이동', 'Move to Trash', '移至回收站', 'ゴミ箱へ移動'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, shadows: AppColors.whiteTextShadows)),
                              ],
                            ),
                          ),
                            ),
                          ),
                          Dismissible(
                          // 즐겨찾기가 바뀌면 다른 열쇠가 되어, 밀려 나간 줄은 사라지고 새 자리에 새 줄이 들어옴
                          key: ValueKey('${file.path}|$isFavorite'),
                          // 오른쪽으로 밀기: 즐겨찾기 켜기/끄기 (그대로 오른쪽으로 사라졌다가 새 자리에서 오른쪽부터 들어옴)
                          // 왼쪽으로 밀기: 휴지통
                          // (앱 설정 → 파일 표시 방식 → 목록형 '밀어서 즐겨찾기·휴지통 끄기')
                          direction: _isSelectionMode || StorageService.listSwipeOff.value ? DismissDirection.none : DismissDirection.horizontal,
                          resizeDuration: Anim.ms(220),
                          onUpdate: (d) => _swipeDirOf('${file.path}|$isFavorite').value = d.progress > 0 ? d.direction : null,
                          onDismissed: (direction) {
                            if (direction == DismissDirection.startToEnd) {
                              _favoriteBySwipe(file);
                            } else {
                              _moveFileToTrash(file);
                            }
                          },
                          child: Container(
                            key: rowKey,
                            // 둥근 카드 (바탕보다 한 단계 밝게)
                            decoration: BoxDecoration(
                              color: widget.isDarkMode
                                  ? Theme.of(context).colorScheme.surfaceContainerHigh
                                  : Theme.of(context).colorScheme.surfaceContainerLowest,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Stack(
                            clipBehavior: Clip.none,
                            alignment: AlignmentDirectional.centerStart, // 카드가 줄보다 높으면 줄은 가운데에
                            children: [
                            // 카드 위에서도 누름 효과·고른 표시가 보이게 (투명 Material)
                            Material(
                            type: MaterialType.transparency,
                            child: ListTile(
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                            selected: isSelected,
                            leading: _isSelectionMode
                                ? Checkbox(
                                    value: isSelected,
                                    onChanged: (v) {
                                      setState(() {
                                        if (v == true) {
                                          _selectedFilePaths.add(file.path);
                                        } else {
                                          _selectedFilePaths.remove(file.path);
                                          if (_selectedFilePaths.isEmpty) {
                                            _isSelectionMode = false;
                                          }
                                        }
                                      });
                                    },
                                  )
                                : FileTypeIcon(ext: lowerExt),
                            title: Text(
                              displayFileName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            // 그룹 이름·쪽 표시가 없으면 이름만 줄 가운데에 (생기면 다시 위로)
                            subtitle: () {
                              // [전체]에서만 그룹 이름 표시, 특정 그룹 선택 시 그룹 이름 표시 제거
                              // 그룹 이름 오른쪽: 마지막으로 읽은 쪽 (예: (6/983))
                              final subText = _fileMetaText(file.path, _localizeGroupName(grp), _selectedGroup == '전체' && !_hideGroupName);
                              if (subText.isEmpty) return null;
                              return Text(
                                subText,
                                style: const TextStyle(fontSize: 12),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              );
                            }(),
                            // 아래 줄이 없어도 줄 높이는 그대로 (심플 스타일은 한 화면에 12개라 낮게)
                            minTileHeight: StorageService.simpleStyle ? 48 : 72,
                            visualDensity: StorageService.simpleStyle ? VisualDensity.compact : null,
                            trailing: _isSelectionMode
                                ? null
                                // 가로 점 3개: 이름 변경 / 그룹 이동 (표지형 세로 점 3개 메뉴와 같은 모양)
                                // 가로 점 3개: 그룹 목록처럼 아이콘에서 커져 나오는 메뉴
                                : Builder(
                                    builder: (btnCtx) => IconButton(
                                      icon: const Icon(Icons.more_horiz),
                                      tooltip: _tr('메뉴', 'More', '更多', 'メニュー'),
                                      onPressed: () => _showFileMenu(btnCtx, file),
                                    ),
                                  ),
                            onLongPress: () {
                              if (_activeBookshelfPointers.length >= 2) return;
                              setState(() {
                                final bool targetSelect = !_isSelectionMode ? true : !isSelected;
                                _isSelectionMode = true;
                                _isDragSelecting = true;
                                _dragTargetSelectState = targetSelect;
                                _lastDragTouchedPath = file.path;
                                if (targetSelect) {
                                  _selectedFilePaths.add(file.path);
                                } else {
                                  _selectedFilePaths.remove(file.path);
                                }
                              });
                            },
                            onTap: () {
                              if (_activeBookshelfPointers.length >= 2) return;
                              if (_isSelectionMode) {
                                setState(() {
                                  if (isSelected) {
                                    _selectedFilePaths.remove(file.path);
                                    if (_selectedFilePaths.isEmpty) {
                                      _isSelectionMode = false;
                                    }
                                  } else {
                                    _selectedFilePaths.add(file.path);
                                  }
                                });
                              } else {
                                _openFile(file);
                              }
                            },
                          ),
                          ),
                            // 카드 위 테두리에 걸친 즐겨찾기 책갈피 (파일 형식 아이콘에 닿지 않는 크기)
                            if (!_isSelectionMode)
                              Positioned(
                                top: 0,
                                left: 10, // 카드 둥근 귀퉁이를 비켜서
                                child: FavoriteRibbon(
                                  active: isFavorite,
                                  width: 12,
                                  height: 18,
                                  isDark: widget.isDarkMode,
                                  extraHitWidth: 32,
                                  extraHitHeight: 46,
                                  onTap: () => _toggleFavorite(file),
                                ),
                              ),
                            // 책갈피가 걸린 짧은 가로줄 (카드 위 테두리에 살짝 걸쳐 책갈피가 꽂혀 있는 것처럼)
                            if (!_isSelectionMode)
                              Positioned(
                                top: -1,
                                left: 13,
                                child: IgnorePointer(
                                  child: Container(
                                    width: 20,
                                    height: 2,
                                    decoration: BoxDecoration(
                                      color: widget.isDarkMode ? Colors.white60 : Colors.black45,
                                      borderRadius: BorderRadius.circular(1),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          ),
                          ),
                          ],
                          ),
                          ),
                        ), slide: true);
                      }
                        if (!StorageService.simpleStyle) {
                          return ListView.builder(
                            controller: _bookshelfScrollController,
                            scrollCacheExtent: const ScrollCacheExtent.pixels(3000.0),
                            physics: const AlwaysScrollableScrollPhysics(),
                            // 파일마다 둥근 카드 (카드 사이 간격은 카드 위아래 여백으로)
                            padding: const EdgeInsets.fromLTRB(12, 6, 12, 16),
                            itemCount: filteredBooks.length,
                            itemBuilder: listItem,
                          );
                        }
                        final bool land = lc.maxWidth > lc.maxHeight;
                        final int rows = land ? 6 : 12;
                        final double rowH = math.max(62.0, (lc.maxHeight - 12) / rows);
                        return GridView.builder(
                          controller: _bookshelfScrollController,
                          scrollCacheExtent: const ScrollCacheExtent.pixels(3000.0),
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: land ? 2 : 1, crossAxisSpacing: 12, mainAxisExtent: rowH),
                          itemCount: filteredBooks.length,
                          itemBuilder: listItem,
                        );
                      }),
                          )),
                        ),
                      ],
                    ),
              )),
            ),
          ],
        )),
      ),
      // 제스처 내비게이션의 아래 막대(인디케이터)가 보이든 말든 단추 자리는 그대로
      floatingActionButtonLocation: const _StableEndFloat(),
      // 선택 모드 단추·[+]: 그 자리에서 빠르게 커지며 나타나고 작아지며 사라짐 (기본·심플 모두)
      floatingActionButton: _FastFabSwitcher(
        child: _isSelectionMode
          // 좁은 휴대폰에서 단추 세 개가 넘치지 않게 필요하면 살짝 줄여 맞춤
          // (키가 서로 달라야 심플 스타일의 [+] ↔ 선택 단추가 바뀔 때도 나타나고 사라지는 움직임이 생김)
          ? ConstrainedBox(
              key: const ValueKey('fab_selection'),
              constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width - 32),
              child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 즐겨찾기 (고른 파일이 모두 즐겨찾기면 해제)
                Builder(builder: (context) {
                  final bool allFav = _selectedFilePaths.isNotEmpty && _selectedFilePaths.every(_favoritePaths.contains);
                  return SizedBox(
                    height: 42,
                    child: FloatingActionButton.extended(
                      heroTag: 'fab_batch_favorite',
                      // 즐겨찾기 책갈피와 같은 노란색
                      backgroundColor: const Color(0xFFFFCA28),
                      foregroundColor: Colors.white,
                      extendedPadding: const EdgeInsets.symmetric(horizontal: 13),
                      extendedIconLabelSpacing: 6,
                      onPressed: _selectedFilePaths.isNotEmpty ? _favoriteSelectedFilesBatch : null,
                      icon: Icon(allFav ? Icons.bookmark_remove_outlined : Icons.bookmark_add_outlined, size: 16, shadows: const [Shadow(color: Color(0x80000000), blurRadius: 3, offset: Offset(0, 0.6))]),
                      label: Text(
                        '${allFav ? _tr("즐겨찾기 해제", "Unfavorite", "取消收藏", "お気に入り解除") : _tr("즐겨찾기", "Favorite", "收藏", "お気に入り")} (${_selectedFilePaths.length})',
                        // 노란 바탕 위 흰 글씨: 모든 테마에서 그림자를 넣어 잘 보이게
                        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, shadows: [Shadow(color: Color(0x80000000), blurRadius: 3, offset: Offset(0, 0.6))]),
                      ),
                    ),
                  );
                }),
                const SizedBox(width: 8),
                SizedBox(
                  height: 42,
                  child: FloatingActionButton.extended(
                    heroTag: 'fab_batch_move_group',
                    backgroundColor: AppColors.of(context),
                    foregroundColor: AppColors.onSig(context),
                    extendedPadding: const EdgeInsets.symmetric(horizontal: 13),
                    extendedIconLabelSpacing: 6,
                    onPressed: _selectedFilePaths.isNotEmpty ? _moveSelectedFilesBatch : null,
                    icon: Icon(Icons.drive_file_move_outline, size: 16, shadows: AppColors.sigShadows(context)),
                    label: Text(
                      '${_tr("그룹", "Group", "分组", "グループ")} (${_selectedFilePaths.length})',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, shadows: AppColors.sigShadows(context)),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  height: 42,
                  child: FloatingActionButton.extended(
                    heroTag: 'fab_batch_delete',
                    backgroundColor: Colors.redAccent,
                    foregroundColor: Colors.white,
                    extendedPadding: const EdgeInsets.symmetric(horizontal: 13),
                    extendedIconLabelSpacing: 6,
                    onPressed: _selectedFilePaths.isNotEmpty ? _deleteSelectedFilesBatch : null,
                    icon: const TrashLidIcon(open: false, size: 16),
                    label: Text(
                      '${_tr("삭제", "Delete", "删除", "削除")} (${_selectedFilePaths.length})',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, shadows: AppColors.sigShadows(context)),
                    ),
                  ),
                ),
              ],
            ),
            ),
            )
          // 기본: [+]는 아래 막대 가운데에
          : null,
      ),
      bottomNavigationBar: _isSelectionMode || StorageService.simpleStyle ? null : _buildBottomBar(),
      ))),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 드래그 선택 중 손가락이 목록 위/아래 가장자리에 머무는 동안 계속 부드럽게 자동 스크롤할 속도(16ms당 px)
double _edgeAutoScrollStep(double localDy, double viewportHeight, double zone) {
  if (localDy < zone) {
    final double t = ((zone - localDy) / zone).clamp(0.0, 1.6).toDouble();
    return -(2.0 + 18.0 * t);
  }
  if (localDy > viewportHeight - zone) {
    final double t = ((localDy - (viewportHeight - zone)) / zone).clamp(0.0, 1.6).toDouble();
    return 2.0 + 18.0 * t;
  }
  return 0.0;
}

/// 합치기용 파일 선택 창 (PDF)
/// - 그냥 드래그: 목록 스크롤
/// - 파일을 꾹 누른 채 드래그: 지나가는 파일 연속 선택(가장자리에서 자동 스크롤)
/// 반환값: 선택한 경로 목록(List<String>) 또는 'browse'(기기에서 선택)
class _FileMergeSelectDialog extends StatefulWidget {
  const _FileMergeSelectDialog({
    required this.files,
    required this.tr,
    required this.displayName,
    required this.title,
    required this.mergeLabel,
  });

  final List<File> files;
  final String Function(String ko, String en, String zh, String ja) tr;
  final String Function(File f) displayName;
  final String title;
  final String mergeLabel;
  // 행 배치: [순서번호][파일이름][체크칸]

  @override
  State<_FileMergeSelectDialog> createState() => _FileMergeSelectDialogState();
}

class _FileMergeSelectDialogState extends State<_FileMergeSelectDialog> {
  static const double _rowH = 48.0;
  final ScrollController _sc = ScrollController();
  final GlobalKey _listKey = GlobalKey();
  final List<String> _selected = [];

  bool _dragSelecting = false;
  bool _dragTarget = true;
  int? _lastIndex;
  Offset? _tapDownPos;
  DateTime? _tapDownAt;
  Offset? _lastDragGlobal;
  Timer? _edgeTimer;

  @override
  void dispose() {
    _edgeTimer?.cancel();
    _sc.dispose();
    super.dispose();
  }

  RenderBox? get _listBox {
    final box = _listKey.currentContext?.findRenderObject();
    return (box is RenderBox && box.hasSize) ? box : null;
  }

  int? _indexAt(Offset global, {bool clampToList = false}) {
    final box = _listBox;
    if (box == null || widget.files.isEmpty) return null;
    double y = box.globalToLocal(global).dy;
    if (y < 0 || y >= box.size.height) {
      if (!clampToList) return null;
      y = y.clamp(0.0, box.size.height - 1).toDouble();
    }
    final double off = _sc.hasClients ? _sc.position.pixels : 0.0;
    final int idx = ((y + off) / _rowH).floor();
    if (idx < 0 || idx >= widget.files.length) return null;
    return idx;
  }

  void _setSelected(int idx, bool select) {
    final path = widget.files[idx].path;
    if (select) {
      if (!_selected.contains(path)) _selected.add(path);
    } else {
      _selected.remove(path);
    }
  }

  void _applyDragAt(Offset global) {
    final idx = _indexAt(global, clampToList: true);
    if (idx == null) return;
    final int from = _lastIndex ?? idx;
    if (from == idx && _lastIndex != null) return;
    setState(() {
      final int step = idx >= from ? 1 : -1;
      for (int i = from; ; i += step) {
        _setSelected(i, _dragTarget);
        if (i == idx) break;
      }
    });
    _lastIndex = idx;
  }

  void _ensureEdgeTimer() {
    _edgeTimer ??= Timer.periodic(const Duration(milliseconds: 16), (t) {
      final box = _listBox;
      final g = _lastDragGlobal;
      if (!mounted || !_dragSelecting || box == null || g == null || !_sc.hasClients) {
        t.cancel();
        _edgeTimer = null;
        return;
      }
      final double localDy = box.globalToLocal(g).dy;
      final double step = _edgeAutoScrollStep(localDy, box.size.height, 44.0);
      if (step == 0.0) return;
      final pos = _sc.position;
      final double target = (pos.pixels + step).clamp(pos.minScrollExtent, pos.maxScrollExtent).toDouble();
      if (target != pos.pixels) {
        _sc.jumpTo(target);
        _applyDragAt(g);
      }
    });
  }

  void _onLongPressStart(LongPressStartDetails d) {
    final idx = _indexAt(d.globalPosition);
    if (idx == null) return;
    HapticFeedback.selectionClick();
    setState(() {
      _dragSelecting = true;
      _dragTarget = !_selected.contains(widget.files[idx].path);
      _setSelected(idx, _dragTarget);
    });
    _lastIndex = idx;
    _lastDragGlobal = d.globalPosition;
  }

  void _onLongPressMove(LongPressMoveUpdateDetails d) {
    if (!_dragSelecting) return;
    _lastDragGlobal = d.globalPosition;
    _applyDragAt(d.globalPosition);
    _ensureEdgeTimer();
  }

  void _onLongPressEnd() {
    _dragSelecting = false;
    _lastIndex = null;
    _lastDragGlobal = null;
  }

  Widget _orderBadge(int selIndex) => CircleAvatar(
        radius: 11,
        backgroundColor: AppColors.of(context),
        child: Text(
          '${selIndex + 1}',
          style: TextStyle(fontSize: 11, color: AppColors.onSig(context), fontWeight: FontWeight.bold, shadows: AppColors.sigShadows(context)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final tr = widget.tr;
    final files = widget.files;
    return AlertDialog(
      title: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(widget.title, maxLines: 1, softWrap: false),
            ),
          ),
          TextButton(
            onPressed: () {
              setState(() {
                if (_selected.length == files.length) {
                  _selected.clear();
                } else {
                  _selected
                    ..clear()
                    ..addAll(files.map((e) => e.path));
                }
              });
            },
            child: Text(tr('전체선택', 'Select All', '全选', 'すべて選択')),
          ),
        ],
      ),
      content: SizedBox(
        width: 420,
        height: 360,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('${tr("선택됨", "Selected", "已选", "選択中")}: ${_selected.length}',
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                TextButton.icon(
                  icon: const Icon(Icons.folder_open, size: 14),
                  label: Text(tr('기기에서 선택', 'Browse Device', '从设备选择', '端末から選択')),
                  onPressed: () => Navigator.pop(context, 'browse'),
                ),
              ],
            ),
            const Divider(height: 1),
            Expanded(
              child: GestureDetector(
                onLongPressStart: _onLongPressStart,
                onLongPressMoveUpdate: _onLongPressMove,
                onLongPressEnd: (_) => _onLongPressEnd(),
                onLongPressCancel: _onLongPressEnd,
                child: ListView.builder(
                  key: _listKey,
                  controller: _sc,
                  itemExtent: _rowH,
                  itemCount: files.length,
                  itemBuilder: (_, idx) {
                    final f = files[idx];
                    final selIndex = _selected.indexOf(f.path);
                    final checked = selIndex != -1;
                    final checkbox = IgnorePointer(child: Checkbox(value: checked, onChanged: (_) {}));
                    final name = Expanded(
                      child: Text(widget.displayName(f), maxLines: 1, overflow: TextOverflow.ellipsis),
                    );
                    // 한 번 누르면 바로 선택/해제 (화면 끌기·길게 누르기와 겨루지 않게 손을 뗄 때 직접 판단)
                    return Listener(
                      onPointerDown: (e) {
                        _tapDownPos = e.position;
                        _tapDownAt = DateTime.now();
                      },
                      onPointerUp: (e) {
                        final p0 = _tapDownPos, t0 = _tapDownAt;
                        _tapDownPos = null;
                        if (p0 == null || t0 == null || _dragSelecting) return;
                        if ((e.position - p0).distance > 14 || DateTime.now().difference(t0).inMilliseconds > 450) return;
                        setState(() => _setSelected(idx, !_selected.contains(f.path)));
                      },
                      child: InkWell(
                      onTap: () {},
                      child: Row(
                        children: [
                          SizedBox(
                            width: 40,
                            child: checked ? Center(child: _orderBadge(selIndex)) : null,
                          ),
                          name,
                          checkbox,
                        ],
                      ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('취소', 'Cancel', '取消', 'キャンセル'))),
        ElevatedButton(
          onPressed: _selected.length >= 2 ? () => Navigator.pop(context, List<String>.of(_selected)) : null,
          child: Text(widget.mergeLabel),
        ),
      ],
    );
  }
}


/// 즐겨찾기로 자리가 바뀌는 파일: 사라졌다가([shrinking]) 새 자리에서 나타남([growAt] 직후).
/// 표지형은 가운데로 작아졌다 커지고, 목록형([slide])은 오른쪽으로 밀려 나갔다가 오른쪽에서 밀려 들어옴
class _FavoritePop extends StatefulWidget {
  const _FavoritePop({required this.shrinking, required this.growAt, required this.child, this.slide = false});

  final bool shrinking;
  final bool slide;
  final DateTime? growAt;
  final Widget child;

  @override
  State<_FavoritePop> createState() => _FavoritePopState();
}

class _FavoritePopState extends State<_FavoritePop> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, value: widget.shrinking ? 0 : 1);

  bool _recent(DateTime? t) => t != null && DateTime.now().difference(t) < const Duration(milliseconds: 400);

  @override
  void initState() {
    super.initState();
    // 목록이 다시 정렬되며 새로 만들어진 경우
    if (!widget.shrinking && _recent(widget.growAt)) _grow();
  }

  void _grow() {
    _c.value = 0;
    _c.animateTo(1, duration: Anim.ms(widget.slide ? 260 : 220), curve: widget.slide ? Curves.easeOutCubic : Curves.easeOutBack);
  }

  @override
  void didUpdateWidget(_FavoritePop old) {
    super.didUpdateWidget(old);
    if (widget.shrinking && !old.shrinking) {
      _c.animateTo(0, duration: Anim.ms(160), curve: Curves.easeInCubic);
    } else if (!widget.shrinking && widget.growAt != old.growAt && _recent(widget.growAt)) {
      _grow();
    } else if (!widget.shrinking && old.shrinking && _c.value < 1) {
      _c.value = 1;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.slide) return ScaleTransition(scale: _c, child: widget.child);
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) => FractionalTranslation(translation: Offset(1 - _c.value, 0), child: child),
    );
  }
}

/// 애니메이션 멈추기를 켰을 때의 화면 전환: 움직임 없이 바로
class _NoPageTransition extends PageTransitionsBuilder {
  const _NoPageTransition();

  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) => child;
}

