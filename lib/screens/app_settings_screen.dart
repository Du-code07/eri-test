import 'dart:async';
import '../services/pro.dart';
import 'pro_screen.dart';
import 'faq_screen.dart';
import 'contact_screen.dart';
import '../widgets/file_type_icon.dart';
import 'user_fonts_screen.dart';
import 'tap_zone_screen.dart';
import 'legal_screen.dart';
import 'licenses_screen.dart';
import 'scan_folders_screen.dart';
import '../services/scan_folders.dart';
import 'privacy_lock_screen.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import '../widgets/pop_dialog.dart';
import '../widgets/push_aside_route.dart';
import '../widgets/app_colors.dart';

import '../services/storage_service.dart';
import '../widgets/sheet_pull_to_close.dart';
import 'language_select_screen.dart';
import '../widgets/app_toast.dart';

/// 앱 설정 화면: 항목을 누르면 아래에서 고르기 창이 올라온다.
class AppSettingsScreen extends StatefulWidget {
  const AppSettingsScreen({
    super.key,
    required this.appLang,
    required this.themeMode,
    required this.onChangeThemeMode,
    required this.viewMode,
    required this.hideExtension,
    this.hideGroupName = false,
    this.onChangeHideGroupName,
    this.hideThumbnails = false,
    this.onChangeHideThumbnails,
    this.hidePageCount = false,
    this.onChangeHidePageCount,
    required this.onChangeLanguage,
    required this.onChangeViewMode,
    required this.onChangeHideExtension,
    required this.onOpenGuide,
    this.scrollController,
    this.scrollPhysics,
    this.asSheet = false,
  });

  /// 지금 화면 문구에 쓰는 언어 (ko/en/zh/ja)
  final String appLang;
  final String themeMode; // 'system' | 'light' | 'dark'
  final Future<void> Function(String mode) onChangeThemeMode;
  final String viewMode; // 'grid' | 'list'
  final bool hideExtension;
  final bool hideGroupName;
  final Future<void> Function(bool hide)? onChangeHideGroupName;
  final bool hideThumbnails;
  final Future<void> Function(bool hide)? onChangeHideThumbnails;
  final bool hidePageCount;
  final Future<void> Function(bool hide)? onChangeHidePageCount;
  final ValueChanged<String> onChangeLanguage; // 'system' | ko/en/zh/ja
  final Future<void> Function(String mode) onChangeViewMode;
  final Future<void> Function(bool hide) onChangeHideExtension;
  final void Function(String lang) onOpenGuide;

  /// 아래에서 올라오는 창으로 띄울 때(위에서 아래로 끌어 닫기) 쓰는 스크롤 연결
  final ScrollController? scrollController;
  final ScrollPhysics? scrollPhysics;

  /// 창으로 띄웠는지: 맨 위 손잡이 줄과 '내리기' 버튼 표시
  final bool asSheet;

  @override
  State<AppSettingsScreen> createState() => _AppSettingsScreenState();
}

class _AppSettingsScreenState extends State<AppSettingsScreen> {
  late String _lang = widget.appLang;
  late String _langSetting = StorageService.appLangSetting ?? 'system';
  late String _themeMode = widget.themeMode;
  late String _viewMode = widget.viewMode;
  late bool _hideExt = widget.hideExtension;
  late bool _hideGroup = widget.hideGroupName;
  late bool _hideThumbs = widget.hideThumbnails;
  late bool _hidePages = widget.hidePageCount;
  bool _rememberPage = StorageService.rememberPage;


  @override
  void initState() {
    super.initState();
    _measureCache();
    _countScanFolders();
  }

  int _scanFolderCount = 0;
  Future<void> _countScanFolders() async {
    final n = (await ScanFolders.load()).length;
    if (mounted) setState(() => _scanFolderCount = n);
  }


  Future<void> _setRememberPage(bool v) async {
    setState(() => _rememberPage = v);
    await StorageService.setRememberPage(v);
  }

  String _t(String ko, String en, String zh, String ja) => AppI18n.t(_lang, ko: ko, en: en, zh: zh, ja: ja);

  String _viewModeLabel(String mode) => mode == 'grid'
      ? _t('표지형 (그리드)', 'Cover View (Grid)', '封面视图 (网格)', '表紙表示 (グリッド)')
      : _t('목록형 (리스트)', 'List View', '列表视图', 'リスト表示');

  String _themeLabel(String mode) => switch (mode) {
        'dark' => _t('다크 모드', 'Dark mode', '深色模式', 'ダークモード'),
        'comfort' => _t('편안한 모드', 'Comfort mode', '护眼模式', '目に優しいモード'),
        'light' => _t('라이트 모드', 'Light mode', '浅色模式', 'ライトモード'),
        _ => _t('기본 시스템', 'System default', '跟随系统', 'システムのデフォルト'),
      };

  /// 테마마다 아이콘 (설정 목록과 고르기 창이 같은 아이콘)
  IconData _themeIcon(String mode) => switch (mode) {
        'dark' => Icons.dark_mode_outlined,
        'comfort' => Icons.wb_incandescent_outlined,
        'light' => Icons.light_mode_outlined,
        _ => Icons.brightness_auto_outlined,
      };

  // 인라인 펼침 상태 (스타일 · 테마 · 언어 · 관리 · 파일 표시 방식)
  String? _expandedSection;
  String? _instantCloseSection;
  bool _sectionBodyOpen = false;
  String? _expandedManageSub; // 'refresh' | 'quality' | 'cache'
  String? _instantCloseManageSub;
  bool _manageSubBodyOpen = false;
  String? _expandedCacheSub; // 'days' | 'mb'
  String? _instantCloseCacheSub;
  bool _cacheSubBodyOpen = false;
  Timer? _scrollTimer;
  Timer? _unfoldTimer;
  ScrollController? _ownScrollCtrl;
  final Map<String, GlobalKey> _sectionKeys = {
    'style': GlobalKey(),
    'theme': GlobalKey(),
    'lang': GlobalKey(),
    'manage': GlobalKey(),
    'viewMode': GlobalKey(),
  };
  final Map<String, GlobalKey> _subKeys = {
    'refresh': GlobalKey(),
    'quality': GlobalKey(),
    'cache': GlobalKey(),
    'days': GlobalKey(),
    'mb': GlobalKey(),
  };

  ScrollController get _scrollCtrl => widget.scrollController ?? (_ownScrollCtrl ??= ScrollController());

  @override
  void dispose() {
    _scrollTimer?.cancel();
    _unfoldTimer?.cancel();
    _ownScrollCtrl?.dispose();
    super.dispose();
  }

  /// 대상 버튼이 설정창 가장 상단('설정' 문구 바로 아래)으로 한 번에 멈추도록 단일 animateTo 수행 (관성·되돌아옴 방지)
  void _scrollKeyToTop(GlobalKey? key) {
    _scrollTimer?.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollCtrl.hasClients) return;
      final ctx = key?.currentContext;
      if (ctx == null) return;
      final box = ctx.findRenderObject();
      final listBox = _scrollCtrl.position.context.notificationContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize || listBox is! RenderBox || !listBox.hasSize) return;
      final double relTop = box.localToGlobal(Offset.zero, ancestor: listBox).dy;
      final double target = (_scrollCtrl.offset + relTop).clamp(0.0, _scrollCtrl.position.maxScrollExtent);
      if ((target - _scrollCtrl.offset).abs() < 1.0) return;
      _scrollCtrl.animateTo(
        target,
        duration: Anim.ms(280),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _toggleSection(String key) {
    _unfoldTimer?.cancel();
    final bool opening = _expandedSection != key;
    final String? prev = _expandedSection;
    if (opening) {
      setState(() {
        // 다른 버튼이 열려 있을 때 연속으로 누르면 이전 버튼은 즉시 접어 레이아웃 밀림·가려짐 방지
        _instantCloseSection = prev;
        _instantCloseManageSub = null;
        _instantCloseCacheSub = null;
        _expandedSection = key;
        _sectionBodyOpen = true;
        _expandedManageSub = null;
        _manageSubBodyOpen = false;
        _expandedCacheSub = null;
        _cacheSubBodyOpen = false;
      });
      if (key == 'manage') _measureCache();
      _scrollKeyToTop(_sectionKeys[key]);
    } else if (prev != null) {
      setState(() {
        _instantCloseSection = null;
        _instantCloseManageSub = null;
        _instantCloseCacheSub = null;
        _expandedSection = null;
        _sectionBodyOpen = false;
        _expandedManageSub = null;
        _manageSubBodyOpen = false;
        _expandedCacheSub = null;
        _cacheSubBodyOpen = false;
      });
      _scrollKeyToTop(_sectionKeys[prev]);
    }
  }

  void _toggleManageSub(String subKey) {
    _unfoldTimer?.cancel();
    final bool opening = _expandedManageSub != subKey;
    final String? prev = _expandedManageSub;
    if (opening) {
      setState(() {
        _instantCloseSection = null;
        _instantCloseManageSub = prev;
        _instantCloseCacheSub = null;
        _expandedManageSub = subKey;
        _manageSubBodyOpen = true;
        _expandedCacheSub = null;
        _cacheSubBodyOpen = false;
      });
      if (subKey == 'cache') _measureCache();
      _scrollKeyToTop(_subKeys[subKey]);
    } else {
      setState(() {
        _instantCloseManageSub = null;
        _instantCloseCacheSub = null;
        _expandedManageSub = null;
        _manageSubBodyOpen = false;
        _expandedCacheSub = null;
        _cacheSubBodyOpen = false;
      });
      _scrollKeyToTop(_sectionKeys['manage']);
    }
  }

  void _toggleCacheSub(String subKey) {
    _unfoldTimer?.cancel();
    final bool opening = _expandedCacheSub != subKey;
    final String? prev = _expandedCacheSub;
    if (opening) {
      setState(() {
        _instantCloseSection = null;
        _instantCloseManageSub = null;
        _instantCloseCacheSub = prev;
        _expandedCacheSub = subKey;
        _cacheSubBodyOpen = true;
      });
      _scrollKeyToTop(_subKeys[subKey]);
    } else {
      setState(() {
        _instantCloseCacheSub = null;
        _expandedCacheSub = null;
        _cacheSubBodyOpen = false;
      });
      _scrollKeyToTop(_subKeys['cache']);
    }
  }

  void _closeExpanded() {
    _unfoldTimer?.cancel();
    final String? prev = _expandedSection;
    if (prev == null) return;
    setState(() {
      _instantCloseSection = null;
      _instantCloseManageSub = null;
      _instantCloseCacheSub = null;
      _expandedSection = null;
      _sectionBodyOpen = false;
      _expandedManageSub = null;
      _manageSubBodyOpen = false;
      _expandedCacheSub = null;
      _cacheSubBodyOpen = false;
    });
    _scrollKeyToTop(_sectionKeys[prev]);
  }

  String _styleLabel(String style) =>
      style == 'simple' ? _t('와이드', 'Wide', '宽屏', 'ワイド') : _t('컴팩트', 'Compact', '紧凑', 'コンパクト');

  String _refreshRateLabel(String mode) => switch (mode) {
        'auto' => _t('기본 시스템 (권장)', 'System Default (Recommended)', '默认系统（推荐）', 'システムデフォルト（推奨）'),
        '60' => _t('60Hz (절전)', '60Hz (Power Saving)', '60Hz（省电）', '60Hz（省電力）'),
        '90' => _t('90Hz (균형)', '90Hz (Balanced)', '90Hz（均衡）', '90Hz（バランス）'),
        _ => _t('120Hz (부드럽게)', '120Hz (Smooth)', '120Hz（流畅）', '120Hz（滑らか）'),
      };

  IconData _refreshRateIcon(String mode) => switch (mode) {
        'auto' => Icons.brightness_auto_outlined,
        '60' => Icons.eco_outlined,
        '90' => Icons.tune_outlined,
        _ => Icons.speed_outlined,
      };

  String _renderQualityLabel(String q) => switch (q) {
        'low' => _t('절전', 'Power Saving', '省电', '省電力'),
        'medium' => _t('표준', 'Standard', '标准', '標準'),
        _ => _t('고화질', 'High Quality', '高清', '高画質'),
      };

  IconData _renderQualityIcon(String q) => switch (q) {
        'low' => Icons.eco_outlined,
        'medium' => Icons.tune_outlined,
        _ => Icons.high_quality_outlined,
      };

  String _cacheDaysLabel(int days) => days <= 0
      ? _t('제한 없음', 'No limit', '无限制', '制限なし')
      : _t('$days일', '$days days', '$days 天', '$days日');

  String _cacheMbLabel(int mb) => mb <= 0
      ? _t('제한 없음', 'No limit', '无限制', '制限なし')
      : (mb >= 1024 ? '${(mb / 1024).toStringAsFixed(0)}GB' : '${mb}MB');

  /// 컴팩트 메인화면 파일 카드와 동일한 둥근 카드 (radius 14 + 부드러운 그림자)
  Widget _fileCard({
    required Widget child,
    EdgeInsetsGeometry margin = const EdgeInsets.only(bottom: 8),
  }) {
    final cs = Theme.of(context).colorScheme;
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: margin,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: dark ? cs.surfaceContainerHigh : cs.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(14),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: dark ? 0.28 : 0.13),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Material(
          type: MaterialType.transparency,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
      ),
    );
  }

  /// 인라인 선택 한 줄 (컴팩트 메인화면 파일 카드 모양)
  Widget _subChoiceRow({
    IconData? icon,
    Widget? iconWidget,
    required String label,
    String? subtitle,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    return _fileCard(
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: Row(
            children: [
              if (iconWidget != null) ...[
                iconWidget,
                const SizedBox(width: 14),
              ] else if (icon != null) ...[
                Icon(icon, size: 20, color: selected ? cs.onSurface : cs.onSurfaceVariant),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                        color: cs.onSurface,
                      ),
                    ),
                    if (subtitle != null)
                      Text(subtitle, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                  ],
                ),
              ),
              if (selected) Icon(Icons.check_rounded, size: 21, color: AppColors.mark(context)),
            ],
          ),
        ),
      ),
    );
  }

  /// 인라인 스위치 한 줄 (컴팩트 메인화면 파일 카드 모양)
  Widget _subToggleRow({
    IconData? icon,
    Widget? iconWidget,
    required String label,
    String? subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final cs = Theme.of(context).colorScheme;
    return _fileCard(
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => onChanged(!value),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 10, 8),
          child: Row(
            children: [
              if (iconWidget != null) ...[
                iconWidget,
                const SizedBox(width: 14),
              ] else if (icon != null) ...[
                Icon(icon, size: 20, color: cs.onSurfaceVariant),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
                    if (subtitle != null) Text(subtitle, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                  ],
                ),
              ),
              Switch(value: value, onChanged: onChanged),
            ],
          ),
        ),
      ),
    );
  }

  /// 관리 하위 중첩 펼침 항목 (컴팩트 파일 카드 모양 + 하위 항목은 아이콘 오른쪽으로 들여쓰기)
  Widget _nestedExpandRow({
    GlobalKey? itemKey,
    bool instantClose = false,
    required IconData icon,
    required String title,
    required String subtitle,
    required bool expanded,
    required bool bodyOpen,
    required VoidCallback onToggle,
    required Widget child,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      key: itemKey,
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _fileCard(
          margin: const EdgeInsets.fromLTRB(0, 8, 0, 8),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 14, 12),
              child: Row(
                children: [
                  Icon(icon, size: 20, color: cs.onSurface),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                        Text(subtitle, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                      ],
                    ),
                  ),
                  AnimatedRotation(
                    turns: expanded ? 0.25 : 0.0,
                    duration: Anim.ms(200),
                    curve: Curves.easeOutCubic,
                    child: Icon(Icons.chevron_right, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: instantClose ? Duration.zero : Anim.ms(300),
          curve: Curves.easeOutQuart,
          alignment: Alignment.topCenter,
          child: (expanded && bodyOpen)
              ? TweenAnimationBuilder<double>(
                  tween: Tween<double>(begin: 0.0, end: 1.0),
                  duration: Anim.ms(260),
                  curve: Curves.easeOutCubic,
                  builder: (_, t, c) => Opacity(opacity: t, child: c),
                  child: Padding(
                    padding: const EdgeInsets.only(left: 28, bottom: 2),
                    child: child,
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _buildStyleContent() {
    final cs = Theme.of(context).colorScheme;
    final cur = StorageService.appStyle.value;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _subChoiceRow(
          icon: Icons.smartphone_rounded,
          label: _styleLabel('basic'),
          subtitle: _t('작은 화면에 적합해요', 'Suits small screens', '适合小屏幕', '小さい画面に向いています'),
          selected: cur == 'basic',
          onTap: () async {
            await StorageService.setAppStyle('basic');
            if (mounted) _closeExpanded();
          },
        ),
        _subChoiceRow(
          iconWidget: _WideTabletIcon(size: 20, color: cur == 'simple' ? cs.onSurface : cs.onSurfaceVariant),
          label: _styleLabel('simple'),
          subtitle: _t('큰 화면에 적합해요', 'Suits large screens', '适合大屏幕', '大きい画面に向いています'),
          selected: cur == 'simple',
          onTap: () async {
            await StorageService.setAppStyle('simple');
            if (mounted) _closeExpanded();
          },
        ),
      ],
    );
  }

  Widget _buildThemeContent() {
    const modes = ['system', 'light', 'dark', 'comfort'];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final m in modes)
          _subChoiceRow(
            icon: _themeIcon(m),
            label: _themeLabel(m),
            selected: _themeMode == m,
            onTap: () async {
              setState(() => _themeMode = m);
              await widget.onChangeThemeMode(m);
              if (mounted) _closeExpanded();
            },
          ),
      ],
    );
  }

  Widget _buildLanguageContent() {
    final opts = LanguageSelectScreen.options;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final opt in opts)
          _subChoiceRow(
            label: languageOptionLabel(opt),
            selected: _langSetting == opt,
            onTap: () {
              widget.onChangeLanguage(opt);
              setState(() {
                _langSetting = opt;
                _lang = StorageService.resolveAppLanguage(opt);
              });
              _closeExpanded();
            },
          ),
      ],
    );
  }

  Widget _buildManageContent() {
    final cs = Theme.of(context).colorScheme;
    final rr = StorageService.refreshRateMode.value;
    final rq = StorageService.renderQuality.value;
    final snapOff = StorageService.pageSnapshotOff.value;
    final oled = StorageService.pureBlackDark.value;
    final animOff = Anim.off.value;
    final days = StorageService.cacheMaxDays.value;
    final mb = StorageService.cacheMaxMb.value;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. 주사율 조절 (중첩 인라인 펼침)
        _nestedExpandRow(
          itemKey: _subKeys['refresh'],
          instantClose: _instantCloseManageSub == 'refresh',
          icon: _refreshRateIcon(rr),
          title: _t('주사율 조절', 'Refresh Rate', '刷新率调节', 'リフレッシュレート'),
          subtitle: _t('주사율이 낮을수록 배터리 소모량이 줄어요', 'Lower refresh rate reduces battery usage', '刷新率越低，耗电量越少', 'リフレッシュレートが低いほど電池消費が減ります'),
          expanded: _expandedManageSub == 'refresh',
          bodyOpen: _manageSubBodyOpen,
          onToggle: () => _toggleManageSub('refresh'),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final mode in const ['auto', '60', '90', '120'])
                _subChoiceRow(
                  icon: _refreshRateIcon(mode),
                  label: _refreshRateLabel(mode),
                  selected: rr == mode,
                  onTap: () async {
                    await StorageService.setRefreshRateMode(mode);
                    if (mounted) {
                      setState(() {
                        _expandedManageSub = null;
                        _manageSubBodyOpen = false;
                      });
                      _scrollKeyToTop(_sectionKeys['manage']);
                    }
                  },
                ),
            ],
          ),
        ),
        // 2. 문서 렌더링 화질 (중첩 인라인 펼침)
        _nestedExpandRow(
          itemKey: _subKeys['quality'],
          instantClose: _instantCloseManageSub == 'quality',
          icon: _renderQualityIcon(rq),
          title: _t('문서 렌더링 화질', 'Document Render Quality', '文档渲染画质', '文書レンダリング画質'),
          subtitle: _t('화질을 낮추면 배터리와 메모리 사용이 줄어요', 'Lower quality uses less battery and memory', '降低画质可减少耗电和内存占用', '画質を下げると電池とメモリ消費を抑えます'),
          expanded: _expandedManageSub == 'quality',
          bodyOpen: _manageSubBodyOpen,
          onToggle: () => _toggleManageSub('quality'),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final q in const ['low', 'medium', 'high'])
                _subChoiceRow(
                  icon: _renderQualityIcon(q),
                  label: _renderQualityLabel(q),
                  selected: rq == q,
                  onTap: () async {
                    await StorageService.setRenderQuality(q);
                    if (mounted) {
                      setState(() {
                        _expandedManageSub = null;
                        _manageSubBodyOpen = false;
                      });
                      _scrollKeyToTop(_sectionKeys['manage']);
                    }
                  },
                ),
            ],
          ),
        ),
        // 3. 페이지 전환 스냅샷 끄기
        _subToggleRow(
          icon: Icons.photo_camera_back_outlined,
          label: _t('페이지 전환 스냅샷 끄기', 'Turn Off Page Turn Snapshots', '关闭翻页快照', 'ページ切替スナップショットをオフ'),
          subtitle: _t('페이지 미리 찍기를 꺼서 배터리와 CPU 부하가 줄어요', 'Skips page pre-capture to reduce battery and CPU load', '关闭页面预截图以降低耗电和 CPU 负载', 'ページの事前キャプチャをオフにして電池とCPU負荷を抑えます'),
          value: snapOff,
          onChanged: (v) async {
            await StorageService.setPageSnapshotOff(v);
            if (mounted) setState(() {});
          },
        ),
        // 4. 순수 검정 다크 모드
        _subToggleRow(
          icon: Icons.contrast_outlined,
          label: _t('순수 검정 다크 모드', 'Pure Black Dark Mode', '纯黑深色模式', 'ピュアブラックダークモード'),
          subtitle: _t('다크 모드 배경을 완전한 검정색으로 바꿔 배터리 소모량이 줄어요', 'Uses pure black backgrounds in dark mode to reduce battery usage', '将深色模式背景改为纯黑以减少耗电量', 'ダークモードの背景を完全な黒にして電池消費を抑えます'),
          value: oled,
          onChanged: (v) async {
            await StorageService.setPureBlackDark(v);
            if (mounted) setState(() {});
          },
        ),
        // 5. 애니메이션 끄기
        _subToggleRow(
          icon: Icons.motion_photos_off_outlined,
          label: _t('애니메이션 끄기', 'Turn Off Animations', '关闭动画', 'アニメーションをオフ'),
          subtitle: _t('애니메이션을 끄면 화면 버벅임과 빠른 반응 속도에 도움이 돼요', 'Reduces stutter and improves responsiveness', '关闭动画可减少卡顿并提升响应速度', 'アニメーションをオフにするとカクつきが減り反応が速くなります'),
          value: animOff,
          onChanged: (v) async {
            await StorageService.setAnimOff(v);
            if (mounted) setState(() {});
          },
        ),
        // 6. 임시 캐시 설정 (중첩 인라인 펼침 + 보관 기한·최대 용량 한도 인라인)
        _nestedExpandRow(
          itemKey: _subKeys['cache'],
          instantClose: _instantCloseManageSub == 'cache',
          icon: Icons.cleaning_services_outlined,
          title: _t('임시 캐시 설정', 'Temporary Cache', '临时缓存设置', '一時キャッシュ設定'),
          subtitle: _t(
            '보관 ${_cacheDaysLabel(days)} · 한도 ${_cacheMbLabel(mb)}${_cacheBytes == null ? '' : ' (${_fmtBytes(_cacheBytes!)})'}',
            'Keep ${_cacheDaysLabel(days)} · Limit ${_cacheMbLabel(mb)}${_cacheBytes == null ? '' : ' (${_fmtBytes(_cacheBytes!)})'}',
            '保留 ${_cacheDaysLabel(days)} · 上限 ${_cacheMbLabel(mb)}${_cacheBytes == null ? '' : ' (${_fmtBytes(_cacheBytes!)})'}',
            '保存 ${_cacheDaysLabel(days)} · 上限 ${_cacheMbLabel(mb)}${_cacheBytes == null ? '' : ' (${_fmtBytes(_cacheBytes!)})'}',
          ),
          expanded: _expandedManageSub == 'cache',
          bodyOpen: _manageSubBodyOpen,
          onToggle: () => _toggleManageSub('cache'),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _nestedExpandRow(
                itemKey: _subKeys['days'],
                instantClose: _instantCloseCacheSub == 'days',
                icon: Icons.schedule_outlined,
                title: _t('보관 기한', 'Retention Period', '保留期限', '保存期間'),
                subtitle: _cacheDaysLabel(days),
                expanded: _expandedCacheSub == 'days',
                bodyOpen: _cacheSubBodyOpen,
                onToggle: () => _toggleCacheSub('days'),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final d in const [7, 14, 30, 90, 0])
                      _subChoiceRow(
                        label: _cacheDaysLabel(d),
                        selected: days == d,
                        onTap: () async {
                          await StorageService.setCacheMaxDays(d);
                          await _measureCache();
                          if (mounted) {
                            setState(() {
                              _expandedCacheSub = null;
                              _cacheSubBodyOpen = false;
                            });
                            _scrollKeyToTop(_subKeys['cache']);
                          }
                        },
                      ),
                  ],
                ),
              ),
              _nestedExpandRow(
                itemKey: _subKeys['mb'],
                instantClose: _instantCloseCacheSub == 'mb',
                icon: Icons.storage_outlined,
                title: _t('최대 용량 한도', 'Maximum Size Limit', '最大容量上限', '最大容量上限'),
                subtitle: _cacheMbLabel(mb),
                expanded: _expandedCacheSub == 'mb',
                bodyOpen: _cacheSubBodyOpen,
                onToggle: () => _toggleCacheSub('mb'),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final m in const [100, 300, 500, 1024, 0])
                      _subChoiceRow(
                        label: _cacheMbLabel(m),
                        selected: mb == m,
                        onTap: () async {
                          await StorageService.setCacheMaxMb(m);
                          await _measureCache();
                          if (mounted) {
                            setState(() {
                              _expandedCacheSub = null;
                              _cacheSubBodyOpen = false;
                            });
                            _scrollKeyToTop(_subKeys['cache']);
                          }
                        },
                      ),
                  ],
                ),
              ),
              _fileCard(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _cacheBytes == null
                              ? _t('임시 파일 계산 중…', 'Calculating…', '计算中…', '計算中…')
                              : _t('현재 임시 파일 ${_fmtBytes(_cacheBytes!)}', 'Current cache ${_fmtBytes(_cacheBytes!)}', '当前缓存 ${_fmtBytes(_cacheBytes!)}', '現在のキャッシュ ${_fmtBytes(_cacheBytes!)}'),
                          style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600),
                        ),
                      ),
                      TextButton(
                        onPressed: _clearCache,
                        child: Text(_t('지금 비우기', 'Clear Now', '立即清除', '今すぐ削除'), style: const TextStyle(fontWeight: FontWeight.w700)),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        // 7. 데이터 지우기
        _fileCard(
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: _clearData,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 14, 12),
              child: Row(
                children: [
                  const Icon(Icons.delete_forever_outlined, size: 20, color: Colors.redAccent),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_t('데이터 지우기', 'Clear Data', '清除数据', 'データを削除'),
                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Colors.redAccent)),
                        Text(_t('앱 안의 파일·메모·설정을 지우고 처음 상태로 되돌려요', 'Resets the app to how it was when first installed', '删除应用内文件·笔记·设置并恢复初始状态', 'アプリ内のデータを消して初期状態に戻します'),
                            style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right, color: cs.onSurfaceVariant),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  bool get _isViewModeDefault =>
      _viewMode == 'list' &&
      !StorageService.listSwipeOff.value &&
      !_hideThumbs &&
      !_hideExt &&
      !_hideGroup &&
      !_hidePages &&
      !_rememberPage;

  Future<void> _resetViewModeSettings() async {
    final ok = await confirmResetDialog(
      context,
      title: _t('설정 초기화', 'Reset Settings', '重置设置', '設定をリセット'),
      message: _t('현재 설정을 기본값으로 되돌릴까요?', 'Reset the current settings to default?', '要将当前设置恢复为默认值吗？', '現在の設定を初期値に戻しますか？'),
      cancelLabel: _t('취소', 'Cancel', '取消', 'キャンセル'),
      resetLabel: _t('초기화', 'Reset', '重置', 'リセット'),
    );
    if (!ok || !mounted) return;
    if (_viewMode != 'list') {
      setState(() => _viewMode = 'list');
      await widget.onChangeViewMode('list');
    }
    if (StorageService.listSwipeOff.value) await StorageService.setListSwipeOff(false);
    if (_hideThumbs) {
      setState(() => _hideThumbs = false);
      await widget.onChangeHideThumbnails?.call(false);
    }
    if (_hideExt) {
      setState(() => _hideExt = false);
      await widget.onChangeHideExtension(false);
    }
    if (_hideGroup) {
      setState(() => _hideGroup = false);
      await widget.onChangeHideGroupName?.call(false);
    }
    if (_hidePages) {
      setState(() => _hidePages = false);
      await widget.onChangeHidePageCount?.call(false);
    }
    if (_rememberPage) {
      await _setRememberPage(false);
    }
    if (mounted) setState(() {});
  }

  Widget _buildViewModeContent() {
    final cs = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _subChoiceRow(
          icon: Icons.view_list_rounded,
          label: _viewModeLabel('list'),
          selected: _viewMode == 'list',
          onTap: () async {
            if (_viewMode == 'list') return;
            setState(() => _viewMode = 'list');
            await widget.onChangeViewMode('list');
          },
        ),
        _subChoiceRow(
          icon: Icons.grid_view_rounded,
          label: _viewModeLabel('grid'),
          selected: _viewMode == 'grid',
          onTap: () async {
            if (_viewMode == 'grid') return;
            setState(() => _viewMode = 'grid');
            await widget.onChangeViewMode('grid');
          },
        ),
        if (_viewMode == 'list')
          _subToggleRow(
            icon: Icons.swipe_outlined,
            label: _t('밀어서 즐겨찾기·삭제 끄기', 'Turn off swipe actions', '关闭滑动收藏·删除', 'スワイプでお気に入り・削除をオフ'),
            subtitle: _t('파일을 옆으로 밀어도 즐겨찾기·휴지통 이동을 하지 않아요', 'Swiping a file no longer bookmarks or trashes it', '左右滑动文件不再收藏或移至回收站', 'ファイルを横にスワイプしてもお気に入り・ゴミ箱移動をしません'),
            value: StorageService.listSwipeOff.value,
            onChanged: (v) async {
              await StorageService.setListSwipeOff(v);
              if (mounted) setState(() {});
            },
          ),
        if (_viewMode == 'grid')
          _subToggleRow(
            icon: Icons.hide_image_outlined,
            label: _t('표지 그림 끄기', 'Hide covers', '隐藏封面', '表紙を隠す'),
            subtitle: _t('표지 대신 파일 아이콘만', 'Show file icons only', '只显示文件图标', 'ファイルアイコンのみ'),
            value: _hideThumbs,
            onChanged: (v) async {
              setState(() => _hideThumbs = v);
              await widget.onChangeHideThumbnails?.call(v);
            },
          ),
        _subToggleRow(
          icon: Icons.visibility_off_outlined,
          label: _t('파일 형식 숨기기', 'Hide file type', '隐藏文件类型', 'ファイル形式を隠す'),
          subtitle: _t('.docx, .pdf 등', '.docx, .pdf, etc', '.docx、.pdf 等', '.docx、.pdf など'),
          value: _hideExt,
          onChanged: (v) async {
            setState(() => _hideExt = v);
            await widget.onChangeHideExtension(v);
          },
        ),
        _subToggleRow(
          icon: Icons.label_off_outlined,
          label: _t('그룹 이름 숨기기', 'Hide group name', '隐藏分组名称', 'グループ名を隠す'),
          subtitle: _t('파일 아래 [그룹 이름]', '[Group] under each file', '文件下方的 [分组]', 'ファイルの下の [グループ]'),
          value: _hideGroup,
          onChanged: (v) async {
            setState(() => _hideGroup = v);
            await widget.onChangeHideGroupName?.call(v);
          },
        ),
        _subToggleRow(
          iconWidget: _SlashedPagesIcon(size: 19, color: cs.onSurfaceVariant),
          label: _t('페이지 수 숨기기', 'Hide page count', '隐藏页数', 'ページ数を隠す'),
          subtitle: _t('파일 아래 (페이지 수)', 'Under each file (page count)', '文件下方的页数', 'ファイルの下のページ数'),
          value: _hidePages,
          onChanged: (v) async {
            setState(() => _hidePages = v);
            await widget.onChangeHidePageCount?.call(v);
          },
        ),
        _subToggleRow(
          icon: Icons.bookmark_added_outlined,
          label: _t('페이지 기억하기', 'Remember Last Page', '记住页面', 'ページを記憶'),
          subtitle: _t('마지막으로 읽던 쪽으로 열어요', 'Opens at the page you last read', '打开到上次阅读的页面', '最後に読んだページで開きます'),
          value: _rememberPage,
          onChanged: _setRememberPage,
        ),
        _fileCard(
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: _isViewModeDefault ? null : _resetViewModeSettings,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.restart_alt_rounded, size: 19, color: _isViewModeDefault ? cs.onSurfaceVariant.withValues(alpha: 0.4) : cs.onSurface),
                  const SizedBox(width: 6),
                  Text(
                    _t('초기화', 'Reset', '重置', 'リセット'),
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: _isViewModeDefault ? cs.onSurfaceVariant.withValues(alpha: 0.4) : cs.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ── 데이터 ──
  int? _cacheBytes;

  /// 지울 수 있는 임시 파일 폴더 (지워도 필요할 때 다시 만들어짐)
  Future<List<Directory>> _cacheDirs() async => [
        await getTemporaryDirectory(),
        Directory('${(await getApplicationSupportDirectory()).path}/outline_cache'),
      ];

  Future<void> _measureCache() async {
    int total = 0;
    try {
      for (final d in await _cacheDirs()) {
        if (!await d.exists()) continue;
        await for (final e in d.list(recursive: true, followLinks: false)) {
          if (e is File) {
            try {
              total += await e.length();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    if (mounted) setState(() => _cacheBytes = total);
  }

  String _fmtBytes(int b) {
    if (b < 1024) return '${b}B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)}KB';
    if (b < 1024 * 1024 * 1024) return '${(b / 1024 / 1024).toStringAsFixed(1)}MB';
    return '${(b / 1024 / 1024 / 1024).toStringAsFixed(2)}GB';
  }

  Future<void> _clearCache() async {
    final ok = await showPopDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_t('캐시 지우기', 'Clear Cache', '清除缓存', 'キャッシュを削除')),
        content: Text(_t('다시 만들 수 있는 임시 파일만 지워요\n지우면 파일을 열 때 조금 느려져요',
            'Delete temporary files such as pre-rendered pages and contents?\nYour files, notes and settings stay',
            '要删除预先渲染的页面、目录等临时文件吗？\n文件、笔记和设置不受影响',
            '事前に描いたページ・目次などの一時ファイルを削除しますか？\nファイル・メモ・設定はそのままです')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(_t('취소', 'Cancel', '取消', 'キャンセル'))),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text(_t('지우기', 'Clear', '清除', '削除'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    for (final d in await _cacheDirs()) {
      try {
        if (!await d.exists()) continue;
        await for (final e in d.list(followLinks: false)) {
          try {
            await e.delete(recursive: true);
          } catch (_) {}
        }
      } catch (_) {}
    }
    PaintingBinding.instance.imageCache.clear();
    await _measureCache();
    if (!mounted) return;
    showAppToast(context, _t('완료', 'Done', '完成', '完了'), fromTop: true);
  }

  Future<void> _clearData() async {
    final ok = await showPopDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_t('데이터 지우기', 'Clear Data', '清除数据', 'データを削除')),
        content: Text(_t('앱 안의 파일·메모·설정이 모두 지워지고 되돌릴 수 없어요\n원래 폴더에 있는 원본 파일은 그대로 남아요\n지운 뒤 앱이 닫혀요',
            'All files, notes and settings in the app will be deleted and cannot be restored\nOriginal files in their folders stay as they are\nThe app will close afterwards',
            '应用内的文件·笔记·设置将全部删除且无法恢复\n原文件夹中的原文件会保留\n删除后应用将关闭',
            'アプリ内のファイル・メモ・設定がすべて削除され、元に戻せません\n元のフォルダにある元のファイルはそのまま残ります\n削除後アプリが閉じます')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(_t('취소', 'Cancel', '取消', 'キャンセル'))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_t('모두 지우기', 'Delete All', '全部删除', 'すべて削除')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    const ch = MethodChannel('ebook_reader/pdf_renderer');
    final done = await ch.invokeMethod<bool>('clearAppData').catchError((_) => false) ?? false;
    if (!done && mounted) {
      showAppToast(context, _t('실패', 'Failed', '失败', '失敗'), fromTop: true);
    }
  }

  /// 설정창은 어두워지지 않고 원래 밝기 그대로 유지
  Widget _dimWrap(Widget child) => child;

  Widget _section(String text) {
    return _dimWrap(
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 6),
        child: Text(
          text,
          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }

  Widget _item({
    required IconData icon,
    required String title,
    String? subtitle,
    VoidCallback? onTap,
    Widget? trailing,
    Widget? leading,
  }) {
    final cs = Theme.of(context).colorScheme;
    return _dimWrap(
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
        leading: leading ?? Icon(icon, size: 23, color: cs.onSurface),
        title: Text(title, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700)),
        subtitle: subtitle == null ? null : Text(subtitle, style: TextStyle(fontSize: 14, color: cs.onSurfaceVariant)),
        trailing: trailing ?? Icon(Icons.chevron_right, color: cs.onSurfaceVariant),
        onTap: onTap,
      ),
    );
  }

  /// 인라인 펼침 설정 항목:
  /// - 상위 버튼은 카드 형태로 돋보이고, 하위 버튼은 상위 아이콘 오른쪽(left 56)에 컴팩트 파일 카드 모양으로 배치
  /// - 이 항목과 하위 버튼 외의 화면은 하나의 균일한 어두운 배경색으로 통일됨
  Widget _expandableItem({
    required String sectionKey,
    required IconData icon,
    required String title,
    String? subtitle,
    Widget? leading,
    required Widget Function() bodyBuilder,
  }) {
    final cs = Theme.of(context).colorScheme;
    final bool expanded = _expandedSection == sectionKey;

    final Widget headerTile = ListTile(
      shape: expanded ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)) : null,
      contentPadding: EdgeInsets.symmetric(horizontal: expanded ? 16 : 24, vertical: 4),
      leading: leading ?? Icon(icon, size: 23, color: cs.onSurface),
      title: Text(title, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700)),
      subtitle: subtitle == null ? null : Text(subtitle, style: TextStyle(fontSize: 14, color: cs.onSurfaceVariant)),
      trailing: AnimatedRotation(
        turns: expanded ? 0.25 : 0.0,
        duration: Anim.ms(220),
        curve: Curves.easeOutCubic,
        child: Icon(Icons.chevron_right, color: expanded ? cs.onSurface : cs.onSurfaceVariant),
      ),
      onTap: () => _toggleSection(sectionKey),
    );

    return Column(
      key: _sectionKeys[sectionKey],
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        expanded
            ? _fileCard(margin: const EdgeInsets.fromLTRB(14, 8, 14, 0), child: headerTile)
            : headerTile,
        AnimatedSize(
          duration: (_instantCloseSection == sectionKey) ? Duration.zero : Anim.ms(320),
          curve: Curves.easeOutQuart,
          alignment: Alignment.topCenter,
          child: (expanded && _sectionBodyOpen)
              ? TweenAnimationBuilder<double>(
                  tween: Tween<double>(begin: 0.0, end: 1.0),
                  duration: Anim.ms(260),
                  curve: Curves.easeOutCubic,
                  builder: (_, t, c) => Opacity(opacity: t, child: c),
                  child: Padding(
                    // 상위 버튼 아이콘(14 + 16 + 23 = 53px)보다 오른쪽에 하위 카드 배치
                    padding: const EdgeInsets.fromLTRB(56, 8, 14, 4),
                    child: bodyBuilder(),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bool anyExpanded = _expandedSection != null;

    final PreferredSizeWidget appBar = widget.asSheet
        ? PreferredSize(
            preferredSize: const Size.fromHeight(10 + 4 + 22 + 48),
            child: Material(
              color: Theme.of(context).appBarTheme.backgroundColor ?? cs.surface,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SheetGrip(below: 22),
                  SizedBox(
                    height: 48,
                    child: Row(children: [
                      const SizedBox(width: 24),
                      Icon(Icons.settings_outlined, size: 23, color: cs.onSurface),
                      const SizedBox(width: 17),
                      Text(_t('설정', 'Settings', '设置', '設定'),
                          style: (Theme.of(context).textTheme.titleLarge ?? const TextStyle()).copyWith(fontWeight: FontWeight.w800)),
                    ]),
                  ),
                ],
              ),
            ),
          )
        : AppBar(title: Text(_t('설정', 'Settings', '设置', '設定'), style: const TextStyle(fontWeight: FontWeight.w800)));

    return PopScope(
      canPop: !anyExpanded,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && anyExpanded) _closeExpanded();
      },
      child: Scaffold(
        appBar: appBar,
        body: SafeArea(
          top: !widget.asSheet,
          child: ListView(
            controller: _scrollCtrl,
            physics: widget.scrollPhysics,
            padding: EdgeInsets.zero,
            children: [
                _section(_t('일반', 'General', '通用', '一般')),
                // 스타일: 컴팩트(휴대폰) / 와이드(태블릿)
                _expandableItem(
                  sectionKey: 'style',
                  icon: Icons.dashboard_customize_outlined,
                  leading: StyleCircleGridIcon(size: 23, color: cs.onSurface),
                  title: _t('스타일', 'Style', '样式', 'スタイル'),
                  subtitle: _styleLabel(StorageService.appStyle.value),
                  bodyBuilder: _buildStyleContent,
                ),
                _expandableItem(
                  sectionKey: 'theme',
                  icon: _themeIcon(_themeMode),
                  title: _t('테마', 'Theme', '主题', 'テーマ'),
                  subtitle: _themeLabel(_themeMode),
                  bodyBuilder: _buildThemeContent,
                ),
                _expandableItem(
                  sectionKey: 'lang',
                  icon: Icons.language,
                  leading: const LanguageGlyphIcon(size: 23),
                  title: _t('언어', 'Language', '语言', '言語'),
                  subtitle: languageOptionLabel(_langSetting),
                  bodyBuilder: _buildLanguageContent,
                ),
                // 관리: 모노크롬 케어 방패 아이콘 (+ 관리 하위창 인라인 펼침)
                _expandableItem(
                  sectionKey: 'manage',
                  icon: Icons.shield_outlined,
                  leading: CareShieldIcon(size: 23, color: cs.onSurface),
                  title: _t('관리', 'Manage', '管理', '管理'),
                  subtitle: _t('주사율·화질·절전·애니메이션·캐시 관리', 'Refresh rate, quality, power saving, animations & cache', '刷新率·画质·省电·动画·缓存管理', 'リフレッシュレート・画質・省電力・アニメ・キャッシュ'),
                  bodyBuilder: _buildManageContent,
                ),
                // 잠금: 기존 자물쇠에서 안쪽 동그라미만 뺀 아이콘
                _item(
                  icon: Icons.lock_outline,
                  leading: CleanLockIcon(size: 23, color: cs.onSurface),
                  title: _t('잠금', 'Lock', '锁定', 'ロック'),
                  subtitle: _t('앱·파일을 잠글 수 있어요', 'Lock your app and files', '可以锁定应用和文件', 'アプリ・ファイルをロックできます'),
                  onTap: () async {
                    await Navigator.of(context).push(PushAsideRoute(builder: (_) => PrivacyLockScreen(t: _t)));
                    if (mounted) setState(() {});
                  },
                ),
                // 파일: 파일 목록·여는 방식에 관한 설정
                _section(_t('파일', 'Files', '文件', 'ファイル')),
                _expandableItem(
                  sectionKey: 'viewMode',
                  icon: _viewMode == 'grid' ? Icons.grid_view_rounded : Icons.view_list_rounded,
                  title: _t('파일 표시 방식', 'Bookshelf View Mode', '文件显示样式', 'ファイル表示形式'),
                  subtitle: [
                    _viewModeLabel(_viewMode),
                    if (_hideExt) _t('형식 숨김', 'extensions hidden', '隐藏扩展名', '形式を隠す'),
                    if (_hideGroup) _t('그룹 숨김', 'groups hidden', '隐藏分组', 'グループを隠す'),
                  ].join(' · '),
                  bodyBuilder: _buildViewModeContent,
                ),
                _item(
                  icon: Icons.grid_view_outlined,
                  title: _t('탭 영역', 'Tap Zones', '点击区域', 'タップ領域'),
                  subtitle: _t('영역별로 눌렀을 때의 동작을 정해요', 'Set what tapping each area does', '设置点击各区域时的操作', 'エリアごとのタップ時の動作を決めます'),
                  onTap: () => Navigator.of(context).push(PushAsideRoute(builder: (_) => TapZoneScreen(t: _t))),
                ),
                _item(
                  icon: Icons.folder_open_outlined,
                  title: _t('탐색할 폴더', 'Folders to Search', '要查找的文件夹', '探すフォルダ'),
                  subtitle: _scanFolderCount == 0
                      ? _t('파일 탐색·글꼴 찾기가 찾을 폴더', 'Where Find Files and Find Fonts search', '查找文件·查找字体的位置', 'ファイル検索・フォント検索が探すフォルダ')
                      : _t('폴더 $_scanFolderCount개', '$_scanFolderCount folder(s)', '$_scanFolderCount 个文件夹', 'フォルダ $_scanFolderCount 個'),
                  onTap: () async {
                    await Navigator.of(context).push(PushAsideRoute(builder: (_) => ScanFoldersScreen(appLang: _lang)));
                    _countScanFolders();
                  },
                ),
                _section(_t('글꼴', 'Fonts', '字体', 'フォント')),
                _item(
                  icon: Icons.description_outlined,
                  leading: const DocPairIcon(size: 25),
                  title: _t('한글·워드 글꼴', 'HWP·Word Fonts', 'HWP·Word 字体', 'HWP・Wordフォント'),
                  subtitle: _t('문서 글꼴', 'Document fonts', '文档字体', '文書フォント'),
                  onTap: () => Navigator.of(context).push(PushAsideRoute(builder: (_) => UserFontsScreen(t: _t, category: 'doc'))),
                ),
                _item(
                  icon: Icons.font_download_outlined,
                  title: _t('앱 글꼴', 'App Font', '应用字体', 'アプリのフォント'),
                  subtitle: _t('메뉴·목록·설정 화면 글꼴', 'Font for menus, lists and settings', '菜单、列表、设置的字体', 'メニュー・一覧・設定のフォント'),
                  onTap: () => Navigator.of(context).push(PushAsideRoute(builder: (_) => UserFontsScreen(t: _t, category: 'app'))),
                ),
                _item(
                  icon: Icons.menu_book_outlined,
                  leading: FileTypeIcon(ext: 'epub', size: 24, color: Theme.of(context).colorScheme.onSurface),
                  title: _t('EPUB 글꼴', 'EPUB Font', 'EPUB字体', 'EPUBフォント'),
                  subtitle: _t('EPUB 책 본문 글꼴', 'Font for EPUB book text', 'EPUB正文字体', 'EPUB本文のフォント'),
                  onTap: () => Navigator.of(context).push(PushAsideRoute(builder: (_) => UserFontsScreen(t: _t, category: 'epub'))),
                ),
                _section(_t('프로', 'Pro', '专业版', 'プロ')),
                _item(
                  icon: Icons.workspace_premium_outlined,
                  leading: SimpleCrownIcon(size: 23, color: cs.onSurface),
                  title: _t('이리ERI 프로', '이리ERI Pro', '이리ERI 专业版', '이리ERI プロ'),
                  subtitle: Pro.freePeriod
                      ? _t('2027년 유료 출시 전까지 무료로 쓸 수 있어요', 'Free to use until the paid launch in 2027', '在2027年付费版推出前可免费使用', '2027年の有料リリース前まで無料で使えます')
                      : _t('업데이트하면 구매할 수 있어요', 'Update the app to buy it', '更新应用后即可购买', 'アップデートすると購入できます'),
                  onTap: () async {
                    await Navigator.of(context).push(PushAsideRoute(builder: (_) => ProScreen(lang: _lang)));
                    if (mounted) setState(() {});
                  },
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: Pro.hidePaid,
                  builder: (context, _, _) {
                    final bool locked = !Pro.canHidePaid;
                    final bool hide = Pro.hidesPaid;
                    return _item(
                      icon: Icons.visibility_off_outlined,
                      title: _t('유료 기능 숨기기', 'Hide Paid Features', '隐藏付费功能', '有料機能を隠す'),
                      subtitle: locked
                          ? _t('무료 제공 기간에는 유료 기능이 모두 보여요', 'All paid features are shown during the free period', '免费提供期间付费功能全部显示', '無料提供期間中は有料機能がすべて表示されます')
                          : _t('파일 추가 메뉴에서 스캔·PDF 합치기·이미지 합치기를 숨겨요', 'Hides Scan, Merge PDFs and Merge Images in the Add Files menu',
                              '在添加文件菜单中隐藏扫描、合并 PDF 和合并图片', 'ファイル追加メニューでスキャン・PDF結合・画像結合を隠します'),
                      onTap: locked ? null : () => Pro.setHidePaid(!hide),
                      trailing: Switch(value: hide, onChanged: locked ? null : Pro.setHidePaid),
                    );
                  },
                ),
                _section(_t('도움말', 'Help', '帮助', 'ヘルプ')),
                _item(
                  icon: Icons.lightbulb_outline,
                  title: _t('가이드', 'Guide', '指南', 'ガイド'),
                  subtitle: _t('예시 화면에서 단추를 하나씩 알려 줘요', 'Explains each button on a sample screen', '在示例画面上逐个介绍按钮', '見本の画面でボタンを一つずつ説明します'),
                  onTap: () => widget.onOpenGuide(_lang),
                ),
                _item(
                  icon: Icons.help_outline,
                  title: _t('자주 묻는 질문', 'FAQ', '常见问题', 'よくある質問'),
                  subtitle: _t('지원 형식, 요금, 파일 추가 방식 등', 'Supported formats, pricing, how files are added and more', '支持的格式、费用、文件添加方式等', '対応形式、料金、ファイルの追加方法など'),
                  onTap: () => Navigator.of(context).push(PushAsideRoute(builder: (_) => FaqScreen(lang: _lang))),
                ),
                _item(
                  icon: Icons.mail_outline,
                  title: _t('문의하기', 'Contact Us', '联系我们', 'お問い合わせ'),
                  subtitle: ContactScreen.supportEmail,
                  onTap: () => Navigator.of(context).push(PushAsideRoute(builder: (_) => ContactScreen(lang: _lang))),
                ),
                _item(
                  icon: Icons.rate_review_outlined,
                  title: _t('리뷰 남기기', 'Write a Review', '撰写评价', 'レビューを書く'),
                  subtitle: _t('Google Play 스토어에 리뷰를 남겨요', 'Leave a review on the Google Play Store', '在 Google Play 商店留下评价', 'Google Play ストアにレビューを書きます'),
                  onTap: () {},
                ),
                _item(
                  icon: Icons.gavel_outlined,
                  title: _t('이용 약관', 'Terms of Service', '使用条款', '利用規約'),
                  onTap: () => Navigator.of(context).push(PushAsideRoute(builder: (_) => LegalScreen(doc: LegalDoc.terms, lang: _lang))),
                ),
                _item(
                  icon: Icons.privacy_tip_outlined,
                  title: _t('개인정보 처리방침', 'Privacy Policy', '隐私政策', 'プライバシーポリシー'),
                  onTap: () => Navigator.of(context).push(PushAsideRoute(builder: (_) => LegalScreen(doc: LegalDoc.privacy, lang: _lang))),
                ),
                _item(
                  icon: Icons.article_outlined,
                  title: _t('오픈소스 라이선스', 'Open Source Licenses', '开源许可', 'オープンソースライセンス'),
                  onTap: () => Navigator.of(context).push(PushAsideRoute(builder: (_) => LicensesScreen(appLang: _lang))),
                ),
              ],
            ),
          ),
        ),
      );
  }
}

/// 스타일 아이콘: 첫 번째(좌상단) 칸을 동그라미로 그린 2x2 커스텀 레이아웃 아이콘
class StyleCircleGridIcon extends StatelessWidget {
  const StyleCircleGridIcon({required this.size, required this.color});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(painter: _StyleCircleGridPainter(color)),
      );
}

class _StyleCircleGridPainter extends CustomPainter {
  _StyleCircleGridPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24.0;
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8 * s
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawCircle(Offset(7.0 * s, 7.0 * s), 3.4 * s, p);
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(13.6 * s, 3.6 * s, 6.8 * s, 6.8 * s), Radius.circular(1.6 * s)), p);
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(3.6 * s, 13.6 * s, 6.8 * s, 6.8 * s), Radius.circular(1.6 * s)), p);
    canvas.drawLine(Offset(17.0 * s, 14.0 * s), Offset(17.0 * s, 20.0 * s), p);
    canvas.drawLine(Offset(14.0 * s, 17.0 * s), Offset(20.0 * s, 17.0 * s), p);
  }

  @override
  bool shouldRepaint(_StyleCircleGridPainter old) => old.color != color;
}

/// 와이드 아이콘: 컴팩트(스마트폰) 아이콘을 옆으로 눕히고 화면을 넓힌 태블릿 (버튼 없이 테두리 채움)
class _WideTabletIcon extends StatelessWidget {
  const _WideTabletIcon({required this.size, required this.color});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(painter: _WideTabletPainter(color)),
      );
}

class _WideTabletPainter extends CustomPainter {
  _WideTabletPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24.0;
    // smartphone_rounded와 동일한 채워진 베젤 스타일: 바깥 둥근 사각형에서 안쪽 넓은 화면을 비움
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRRect(RRect.fromRectAndRadius(Rect.fromLTWH(1.5 * s, 3.8 * s, 21.0 * s, 16.4 * s), Radius.circular(2.6 * s)))
      ..addRRect(RRect.fromRectAndRadius(Rect.fromLTWH(4.3 * s, 5.8 * s, 15.4 * s, 12.4 * s), Radius.circular(0.8 * s)));
    canvas.drawPath(path, Paint()..color = color..style = PaintingStyle.fill);
  }

  @override
  bool shouldRepaint(_WideTabletPainter old) => old.color != color;
}

/// 잠금 아이콘: 실제 Icons.lock_outline을 그대로 그린 뒤 안쪽 열쇠구멍 동그라미만 정확히 제거
class CleanLockIcon extends StatelessWidget {
  const CleanLockIcon({super.key, required this.size, required this.color});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: ShaderMask(
        blendMode: BlendMode.dstOut,
        shaderCallback: (bounds) => const LinearGradient(colors: [Colors.transparent, Colors.transparent]).createShader(bounds),
        child: _LockWithoutDot(size: size, color: color),
      ),
    );
  }
}

class _LockWithoutDot extends StatelessWidget {
  const _LockWithoutDot({required this.size, required this.color});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final s = size / 24.0;
    return Stack(
      alignment: Alignment.center,
      children: [
        Icon(Icons.lock_outline, size: size, color: color),
        // Icons.lock_outline의 안쪽 열쇠구멍 원(중심 x=12, y=15, r=2.1)만 배경색으로 깔끔히 가림
        Positioned(
          left: 9.6 * s,
          top: 12.6 * s,
          width: 4.8 * s,
          height: 4.8 * s,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              shape: BoxShape.circle,
            ),
          ),
        ),
      ],
    );
  }
}

/// 관리(성능 및 배터리) 아이콘: 배터리 윤곽 안에 주사율 60Hz 절전 아이콘(Icons.eco_outlined)을 그대로 배치
/// 관리(케어 방패) 모노크롬 아이콘: 24×24 그리드 · 1.85px 라운드 스트로크 방패 + 중앙 체크
class CareShieldIcon extends StatelessWidget {
  const CareShieldIcon({super.key, required this.size, required this.color});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) =>
      SizedBox(width: size, height: size, child: CustomPaint(painter: _CareShieldPainter(color)));
}

class _CareShieldPainter extends CustomPainter {
  const _CareShieldPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final double s = size.width / 24.0;
    final Paint stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.85 * s
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // 둥근 모서리 케어 방패 윤곽
    final Path shield = Path()
      ..moveTo(12.0 * s, 2.5 * s)
      ..lineTo(19.2 * s, 5.4 * s)
      ..lineTo(19.2 * s, 11.4 * s)
      ..cubicTo(19.2 * s, 16.0 * s, 16.1 * s, 19.6 * s, 12.0 * s, 21.3 * s)
      ..cubicTo(7.9 * s, 19.6 * s, 4.8 * s, 16.0 * s, 4.8 * s, 11.4 * s)
      ..lineTo(4.8 * s, 5.4 * s)
      ..close();
    canvas.drawPath(shield, stroke);

    // 방패 안쪽 체크 마크
    final Path check = Path()
      ..moveTo(8.6 * s, 12.1 * s)
      ..lineTo(11.0 * s, 14.5 * s)
      ..lineTo(15.6 * s, 9.7 * s);
    canvas.drawPath(check, stroke);
  }

  @override
  bool shouldRepaint(covariant _CareShieldPainter old) => old.color != color;
}

class BatteryLeafIcon extends StatelessWidget {
  const BatteryLeafIcon({super.key, required this.size, required this.color});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final s = size / 24.0;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          CustomPaint(size: Size(size, size), painter: _BatteryOutlinePainter(color)),
          Padding(
            padding: EdgeInsets.only(top: 2.2 * s),
            child: Icon(Icons.eco_outlined, size: 10.5 * s, color: color),
          ),
        ],
      ),
    );
  }
}

class _BatteryOutlinePainter extends CustomPainter {
  _BatteryOutlinePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24.0;
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.75 * s
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(9.5 * s, 1.8 * s, 5.0 * s, 2.2 * s), Radius.circular(0.8 * s)), p);
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(5.2 * s, 4.0 * s, 13.6 * s, 18.0 * s), Radius.circular(2.0 * s)), p);
  }

  @override
  bool shouldRepaint(_BatteryOutlinePainter old) => old.color != color;
}

/// 페이지 수 숨기기 아이콘: 그룹 이름 숨기기(Icons.label_off_outlined)와 동일하게
/// 대각선 아래쪽은 선이 닿고, 대각선 위쪽에만 간격을 비워 선이 닿지 않게 표현
class _SlashedPagesIcon extends StatelessWidget {
  const _SlashedPagesIcon({required this.size, required this.color});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(painter: _SlashedPagesPainter(color)),
      );
}

class _SlashedPagesPainter extends CustomPainter {
  _SlashedPagesPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24.0;
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.85 * s
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.saveLayer(Offset.zero & size, Paint());
    // 앞쪽 페이지
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(6.8 * s, 3.6 * s, 13.4 * s, 13.4 * s), Radius.circular(1.8 * s)), p);
    // 뒤쪽 페이지
    final back = Path()
      ..moveTo(4.0 * s, 7.6 * s)
      ..lineTo(4.0 * s, 18.6 * s)
      ..quadraticBezierTo(4.0 * s, 20.2 * s, 5.6 * s, 20.2 * s)
      ..lineTo(16.6 * s, 20.2 * s);
    canvas.drawPath(back, p);
    // 대각선 위쪽(+1.55, -1.55 방향)만 비워서 아래쪽 선은 대각선에 닿고 위쪽 선만 정확히 떨어지게 처리
    final eraseAbove = Paint()
      ..blendMode = BlendMode.clear
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0 * s
      ..strokeCap = StrokeCap.butt;
    canvas.drawLine(Offset(3.6 * s, 0.5 * s), Offset(22.6 * s, 19.5 * s), eraseAbove);
    // 대각선 취소선 (Material *_off_outlined와 동일한 각도·굵기)
    canvas.drawLine(Offset(2.8 * s, 2.8 * s), Offset(21.2 * s, 21.2 * s), p..strokeWidth = 1.9 * s);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SlashedPagesPainter old) => old.color != color;
}

/// 이리ERI 프로 아이콘: 심플한 3봉우리 왕관
class SimpleCrownIcon extends StatelessWidget {
  const SimpleCrownIcon({super.key, required this.size, required this.color});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(painter: _SimpleCrownPainter(color)),
      );
}

class _SimpleCrownPainter extends CustomPainter {
  _SimpleCrownPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24.0;
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.85 * s
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final crown = Path()
      ..moveTo(3.5 * s, 17.5 * s)
      ..lineTo(4.5 * s, 8.0 * s)
      ..lineTo(8.8 * s, 12.2 * s)
      ..lineTo(12.0 * s, 6.2 * s)
      ..lineTo(15.2 * s, 12.2 * s)
      ..lineTo(19.5 * s, 8.0 * s)
      ..lineTo(20.5 * s, 17.5 * s)
      ..close();
    canvas.drawPath(crown, p);
  }

  @override
  bool shouldRepaint(_SimpleCrownPainter old) => old.color != color;
}
