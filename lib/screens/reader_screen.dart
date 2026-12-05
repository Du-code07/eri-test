import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_epub_viewer/flutter_epub_viewer.dart';
import 'package:path_provider/path_provider.dart';
import '../services/library_nav.dart';
import '../services/storage_service.dart';
import '../services/system_bars.dart';
import '../services/txt_page_document.dart';
import '../services/toc_page_parser.dart';
import '../services/heading_rules.dart';
import '../services/outline_cache.dart';
import '../widgets/outline_progress.dart';
import '../widgets/text_select.dart';
import '../services/docx_save_service.dart';
import '../services/xlsx_edit_service.dart';
import '../services/xlsx_formula_engine.dart';
import '../services/page_snapshot_service.dart';
import '../services/user_fonts.dart';
import '../services/epub_validation.dart';
import '../widgets/hwp_viewer.dart';
import '../widgets/spreadsheet_tab_bar.dart';
import '../widgets/txt_paged_viewer.dart';
import '../services/volume_key_service.dart';
import '../widgets/quick_tool_bar.dart';
import '../widgets/toolbar_settings.dart';
import '../widgets/bar_drag.dart';
import '../widgets/push_aside_route.dart';
import '../widgets/viewer_dialogs.dart';
import '../widgets/app_colors.dart';
import '../widgets/app_toast.dart';
import '../widgets/morph_icons.dart';
import '../widgets/word_selection_layer.dart';
import '../widgets/ui_scale.dart';
import '../widgets/memo_tools.dart';
import '../widgets/after_route_transition.dart';
import '../widgets/direction_arrow_icon.dart';
import '../widgets/find_in_file_bar.dart';
import 'pdf_and_image_viewer.dart';
import '../widgets/pop_dialog.dart';
import '../widgets/page_curl.dart';
import '../widgets/bookmark_ribbon.dart';

/// 메모 좌표(0~1) ↔ 화면 자리.
/// 문서는 보이는 쪽들을 여백까지 포함한 쪽 전체 크기로 왼쪽부터 이어 붙인 판이 0~1 —
/// 쪽마다 따로 맞추므로 화면을 돌리거나 여백 줄이기로 잘린 폭이 달라져도 메모가 글자 위에 그대로 있음
class _MemoMap {
  _MemoMap(this.pages, this.hits, {this.transform, this.shift = Offset.zero})
      : _sumW = pages.fold(0.0, (a, r) => a + r.width),
        _maxH = pages.isEmpty ? 0 : pages.map((r) => r.height).reduce(math.max);
  _MemoMap.rect(Rect r, {Matrix4? transform}) : this([r], [r], transform: transform);

  /// 쪽 전체 자리 (화면 왼쪽부터, 확대 전 좌표)
  final List<Rect> pages;

  /// 보이는 쪽 자리 (그린 곳이 어느 쪽인지 고를 때)
  final List<Rect> hits;
  final Matrix4? transform;
  final Offset shift;
  final double _sumW, _maxH;

  bool get valid => pages.isNotEmpty && _sumW > 0 && _maxH > 0;
  double get _scale => transform?.getMaxScaleOnAxis() ?? 1;

  /// 굵기 기준 너비 (화면 px, 확대 포함)
  double get unit => _sumW * _scale;

  _MemoMap shifted(Offset d) => _MemoMap(pages, hits, transform: transform, shift: shift + d);

  Offset toLocal(double fx, double fy) {
    final double vx = fx * _sumW;
    double o = 0;
    int i = 0;
    for (; i < pages.length - 1; i++) {
      if (vx < o + pages[i].width) break;
      o += pages[i].width;
    }
    final Rect r = pages[i];
    Offset p = Offset(r.left + vx - o, r.top + fy * _maxH);
    if (transform != null) p = MatrixUtils.transformPoint(transform!, p);
    return p + shift;
  }

  Offset toFrac(Offset local) {
    Offset p = local - shift;
    if (transform != null) {
      final inv = Matrix4.tryInvert(transform!);
      if (inv != null) p = MatrixUtils.transformPoint(inv, p);
    }
    int i = 0;
    double best = double.infinity;
    for (int j = 0; j < hits.length && j < pages.length; j++) {
      final h = hits[j];
      final double d = p.dx < h.left ? h.left - p.dx : (p.dx > h.right ? p.dx - h.right : 0.0);
      if (d < best) {
        best = d;
        i = j;
      }
    }
    double o = 0;
    for (int j = 0; j < i; j++) {
      o += pages[j].width;
    }
    return Offset((o + p.dx - pages[i].left) / _sumW, (p.dy - pages[i].top) / _maxH);
  }
}

class _MemoPainter extends CustomPainter {
  final List<MemoStroke> strokes;
  final List<Offset> currentPoints;

  /// 지금 긋는 획의 굵기 배율 (확대한 만큼)
  final double activeScale;

  /// 저장된 획의 0~1 좌표가 가리키는 자리 (문서는 쪽들, 그 밖은 화면). 없으면 그리는 곳 전체
  final _MemoMap? map;

  _MemoPainter({
    required this.strokes,
    required this.currentPoints,
    this.activeScale = 1,
    this.map,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final _MemoMap m = (map != null && map!.valid) ? map! : _MemoMap.rect(Offset.zero & size);
    paintMemoStrokes(canvas, strokes, toLocal: m.toLocal, unit: m.unit);
    if (currentPoints.isNotEmpty) paintMemoActive(canvas, currentPoints, scale: activeScale);
  }

  @override
  bool shouldRepaint(covariant _MemoPainter oldDelegate) => true;
}

class ReaderScreen extends StatefulWidget {
  final String filePath;
  final String bookTitle;

  const ReaderScreen({
    super.key,
    required this.filePath,
    required this.bookTitle,
  });

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> with WidgetsBindingObserver, TickerProviderStateMixin {
  static const MethodChannel _pdfChannel = MethodChannel('ebook_reader/pdf_renderer');
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final EpubController _epubController = EpubController();

  // ── TXT / 워드(DOC·DOCX) / 한글(HWP·HWPX): EPUB과 같은 화면·메모·북마크를 쓰고 본문만 각자의 뷰어로 표시 ──
  final HwpReaderController _hwpController = HwpReaderController(); // DOC·DOCX·HWP·HWPX (WebView)
  final TxtPageController _txtController = TxtPageController(); // TXT (종이 쪽 단위)
  final GlobalKey _txtCaptureKey = GlobalKey(); // TXT 화면 그림 (책처럼 넘기기)용
  bool get _isTxt => widget.filePath.toLowerCase().endsWith('.txt');
  bool get _isEpub => !_isOfflineDocument;
  bool get _isPaperTheme => _isEpub && _epubBgTheme == 'sepia';
  bool get _isOfflineDocument => RegExp(r'\.(hwp|hwpx|docx|doc|txt|pptx|ppt|xlsx|xlsm|xls)$', caseSensitive: false).hasMatch(widget.filePath);
  bool get _isPresentation => RegExp(r'\.pptx?$', caseSensitive: false).hasMatch(widget.filePath);
  bool get _isSpreadsheet => RegExp(r'\.xls[xm]?$', caseSensitive: false).hasMatch(widget.filePath);
  bool get _canXlsxEdit => RegExp(r'\.xls[xm]$', caseSensitive: false).hasMatch(widget.filePath) && !_docProtected;
  bool _isXlsxEditMode = false;
  bool _xlsxSaving = false;
  bool _xlsxReloading = false;
  XlsxWorkbookEditor? _xlsxEditor;
  int _xlsxEditRow = 1;
  int _xlsxEditCol = 1;
  String _xlsxEditAddress = 'A1';
  String _xlsxSelectionRange = 'A1';
  bool _xlsxBold = false;
  bool _xlsxItalic = false;
  bool _xlsxUnderline = false;
  int _xlsxFontSizePt = 11;
  Color _xlsxTextColor = const Color(0xFF000000);
  Color? _xlsxBgColor;
  String _xlsxAlign = '';
  String? _xlsxSubPanel; // 'size' | 'color' | 'bg' | null
  final TextEditingController _xlsxFormulaCtrl = TextEditingController();
  final FocusNode _xlsxFormulaFocus = FocusNode();
  bool get _isHwpFile => RegExp(r'\.hwpx?$', caseSensitive: false).hasMatch(widget.filePath);
  bool get _isDocxFile => widget.filePath.toLowerCase().endsWith('.docx');
  String get _documentPositionPrefix {
    final lower = widget.filePath.toLowerCase();
    if (_isTxt) return 'txt';
    if (_isSpreadsheet) return lower.split('.').last;
    if (lower.endsWith('.pptx')) return 'pptx';
    if (lower.endsWith('.ppt')) return 'ppt';
    if (lower.endsWith('.docx')) return 'docx';
    if (lower.endsWith('.doc')) return 'doc';
    return 'hwp';
  }

  int _docPage = 0; // 문서의 현재 쪽 (0부터)
  int _docPageCount = 0; // 문서 전체 쪽 수
  int _docLoadedPages = 0; // 다 읽어 들인 뒤의 전체 쪽 수 (1쪽뿐이면 두 페이지 보기를 쓰지 않음)
  int _docRelocation = 0;
  double _initialProgress = 0.0;
  final VolumeKeyService _volumeKeyService = VolumeKeyService();

  late String _activeFilePath;

  String? _initialCfi;
  String? _currentCfi;
  String? _selectedCfiRange;
  String _selectedText = '';
  bool _isLoading = true;
  String _epubBgTheme = 'white'; // 'white', 'sepia', 'dark'
  // 파일 안 테마 '편안한 모드' (EPUB·PPT·엑셀 제외): 라이트로 그리고 화면 위에 따뜻한 색을 덮음
  bool _docComfort = false;
  final ViewerTintHold _tintHold = ViewerTintHold();
  bool get _docComfortAllowed => !_isPresentation && !_isSpreadsheet;
  // 페이지 표시: 'one' / 'two' / 'auto'(화면이 넓으면 두 페이지)
  String _pageDisplay = 'one';
  // 한글·워드 여백 줄이기 (도구 모음에서 켜고 끔, 기본 끔)
  bool _trimMargins = false;
  // 여백 줄이기를 켜고 끈 직후: 새 쪽 자리를 받을 때까지 메모를 잠깐 숨김 (옛 자리에 보였다가 옮겨 가는 것 방지)
  bool _memoLayoutPending = false;
  // 사용자가 고른 EPUB 본문 글꼴 (없으면 책의 글꼴)
  UserFontEntry? _epubFont;
  // 페이지 모드: 탭(누른 자리로 넘김) / 스크롤(세로로 이어 보기) / 슬라이드(= _useSwipeTurn)
  bool _pageModeTap = true;
  bool _storedPageModeScroll = false; // 저장된 스크롤 설정 (PPT는 스크롤 대신 슬라이드로 보여 줌)
  bool _pageModeScroll = false;
  final ContinuousPageController _scrollCtrl = ContinuousPageController();

  /// 두 쪽을 나란히 보여 줄 때인가 (스크롤 모드는 쪽이 바뀌지 않음, EPUB은 늘 한 페이지, 쪽이 하나뿐인 문서도 한 페이지)
  bool _spreadFor(bool isLandscape) =>
      !_isEpub && !_isSpreadsheet && _docLoadedPages != 1 && !_pageModeScroll && !_slideShow && (_pageDisplay == 'two' || (_pageDisplay == 'auto' && isLandscape));
  bool _isMangaRtlMode = false;
  int _fontSize = 18;
  bool _epubFontSizeOpen = false;
  List<EpubChapter> _chapters = [];
  List<int> _chapterLevels = const []; // 워드·한글·PPT 목차 항목의 단계 (들여쓰기용, 비어 있으면 단계 없음)

  // ── 본문 로딩 감시: 책이 끝내 그려지지 않아 흰 화면만 남는 상황을 복구 ──
  Timer? _epubLoadWatchdog;
  String? _epubWatchKey;
  bool _epubDisplayed = false;
  bool _epubReadySignalResent = false;
  int _epubViewerGeneration = 0;
  bool _epubRetriedWithoutCfi = false;
  bool _epubLoadFailureShown = false;

  // WebView가 epubView.js 준비 신호(readyToLoad)를 Flutter 쪽 핸들러 등록 전에 보내 버리면
  // 책 로딩이 영원히 시작되지 않는다. 아직 한 번도 로딩되지 않았을 때만 신호를 다시 보낸다.
  static const String _epubReadyRecoveryJs =
      "(function(){try{if(typeof loadBook==='function'&&typeof currentLoadToken!=='undefined'&&"
      "currentLoadToken===0&&window.flutter_inappwebview&&"
      "typeof window.flutter_inappwebview.callHandler==='function'){"
      "window.flutter_inappwebview.callHandler('readyToLoad');}}catch(e){}})()";

  void _startEpubLoadWatchdog(String key) {
    if (_epubWatchKey == key) return;
    _epubWatchKey = key;
    if (mounted) {
      setState(() => _epubDisplayed = false);
    } else {
      _epubDisplayed = false;
    }
    _epubReadySignalResent = false;
    _epubLoadWatchdog?.cancel();
    final started = DateTime.now();
    _epubLoadWatchdog = Timer.periodic(const Duration(seconds: 2), (timer) {
      if (!mounted || _epubDisplayed || _epubWatchKey != key) {
        timer.cancel();
        return;
      }
      final int secs = DateTime.now().difference(started).inSeconds;
      if (secs >= 5 && !_epubReadySignalResent) {
        _epubReadySignalResent = true;
        _epubController.webViewController
            ?.callMethod('eval', [_epubReadyRecoveryJs])
            .catchError((_) => null);
      }
      if (secs >= 16 && secs < 18 && _epubViewerGeneration == 0) {
        // 책 로딩이 아예 시작되지 않은 채 WebView가 멈춘 경우에만 뷰어를 한 번 새로 만들어 다시 시도
        // (큰 책을 정상적으로 읽어 들이는 중이면 그대로 기다림)
        _epubController.webViewController
            ?.callMethod('eval', [
              "(function(){return (typeof currentLoadToken==='undefined')?-1:currentLoadToken;})()"
            ])
            .then((value) {
              final int token = (value is num) ? value.toInt() : -1;
              if (!mounted || _epubDisplayed || _epubWatchKey != key) return;
              if (token <= 0) {
                timer.cancel();
                setState(() => _epubViewerGeneration++);
              }
            })
            .catchError((_) => null);
        return;
      }
      if (secs >= 90) {
        timer.cancel();
        _handleEpubLoadError(_tr(
          '본문 표시 시간이 초과됐어요',
          'Timed out while displaying the document',
          '显示正文超时',
          '本文の表示がタイムアウトしました',
        ));
      }
    });
  }

  void _handleEpubLoadError(String message) {
    if (!mounted) return;
    _epubLoadWatchdog?.cancel();
    // 예전에 저장된 읽던 위치(CFI)가 지금 파일과 맞지 않으면 열기에 실패할 수 있으므로
    // 메모·책갈피는 그대로 두고 처음부터 한 번 다시 연다.
    if (!_isOfflineDocument && !_epubRetriedWithoutCfi && (_initialCfi?.isNotEmpty ?? false)) {
      setState(() {
        _epubRetriedWithoutCfi = true;
        _initialCfi = null;
        _hasRestoredInitialPosition = true;
        _epubViewerGeneration++;
      });
      return;
    }
    if (_epubLoadFailureShown) return;
    _epubLoadFailureShown = true;
    showAppToast(context, _tr('실패', 'Failed', '失败', '失敗'));
  }

  bool _showControls = false;
  bool _useSwipeTurn = true;
  bool _useVolumeTurn = false;
  Offset? _lastEraserPos;
  final TransformationController _epubZoomController = TransformationController();

  // ── 한글·워드 확대를 선명하게 ──
  // 화면 그림을 키우기만 하면 글씨가 뭉개져서, 확대가 멈추면 문서 화면이 그 배율로 쪽을 다시 그리게 하고(JS)
  // 문서 화면에는 그만큼 되돌리는 변환을 걸어 보이는 자리는 그대로 둠. 바꾸는 순간은 가만히 읽던 때의 화면 그림으로 가림
  // 한글·워드·PPT 확대: 화면 그림을 늘리지 않고 문서가 직접 그 배율로 그림 (움직이는 동안에도 늘 선명)
  // 문서가 지금 그려 보여 주는 확대 (메모·책갈피가 글과 같은 순간에 따라가게)
  final ValueNotifier<Matrix4> _docShownView = ValueNotifier<Matrix4>(Matrix4.identity());
  bool _viewSending = false;
  Matrix4? _viewPending;
  double _epubZoomScale = 1.0;
  double _uiScale = 1.0; // 앱 화면 배율 (태블릿 16/14, 휴대폰 1): 확대 이동 값을 문서 단위로 바꿀 때

  // S펜 전용 페이지별 필기 및 지우개 상태 (필기 모드에서 S펜이 닿으면 화면 이동 100% 차단 + 해당 페이지에서만 필기 표시)
  bool _isMemoMode = false;
  bool _isHwpEditMode = false;
  DateTime? _hwpEditExitedAt;
  bool get _inHwpEditCooldown => _hwpEditExitedAt != null && DateTime.now().difference(_hwpEditExitedAt!).inMilliseconds < 800;
  bool _hwpHasEdits = false;
  bool _hwpHasSelection = false;
  bool get _editBlockSwipe => _isHwpEditMode && (MediaQuery.viewInsetsOf(context).bottom > 0 || _hwpHasSelection);
  bool _hwpSaving = false;
  bool _hwpBold = false;
  bool _hwpItalic = false;
  bool _hwpUnderline = false;
  int _hwpFontSizePt = 10;
  Color _hwpTextColor = const Color(0xFF000000);
  bool _hwpCanUndo = false;
  bool _hwpCanRedo = false;
  String? _hwpSubPanel; // 'size' | 'color' | null
  double _lastSlideEditKb = 0.0;
  double _lastHwpKbInset = 0;
  Timer? _hwpKbTimer;
  bool get _canHwpEdit => _isHwpFile || _isDocxFile;
  bool _isEraserMode = false;
  bool _allowFingerDrawing = false;
  bool _isStylusDown = false;
  String _currentPageLocationKey = 'page_0';
  // 메모 자리 이름(쪽 위치). 실제 저장 이름은 보기 방식(한 쪽/두 쪽)·화면 방향을 붙인 [_currentPageLocationKey]
  String _memoBase = 'page_0';
  int _memoLoadSeq = 0;
  bool _memoSyncQueued = false;
  // 문서(워드·한글·PPT) 지금 화면에 놓인 쪽 네모들 (보는 곳 대비 0~1). 메모·책갈피를 쪽에 붙임
  List<DocPageSlot>? _pageSlots; // 문서가 잰 쪽 자리들 (보이는 자리·쪽 전체·여백 줄이기 네모)
  Size? _fracsStage; // [_pageSlots]를 잴 때의 책 화면 크기
  List<Size>? _docPageSizes; // 모든 쪽 크기 (메모를 쪽마다 나눠 저장할 때 씀)
  int _framesSeq = 0;
  Size? _framesForSize;
  Timer? _framesTimer;
  final GlobalKey _memoLayerKey = GlobalKey();
  // 지금 쪽 메모를 불러오는 중 (넘기는 종이 그림에 메모를 넣기 전에 기다림)
  Future<List<MemoStroke>>? _memoLoading;
  List<MemoStroke> _memoStrokes = [];
  final List<Offset> _activeStrokePoints = [];

  // 메모: 되돌리기/다시 실행 기록(페이지 위치별), 지우개 드래그 시작 시점의 필기 (펜·형광펜·테이프·지우개 설정은 [MemoTools])
  final MemoHistory _memoHistory = MemoHistory();
  List<MemoStroke>? _eraseStartStrokes;

  String _progressBarPosSetting = 'bottom';
  /// 실제 진행바 위치: 1쪽짜리 문서는 설정과 상관없이 숨김 (다른 버튼 배치도 숨김 기준으로)
  // 쪽 수를 알기 전(문서는 다 읽기 전, EPUB은 첫 위치 알림 전)에도 숨겨 두어 1쪽짜리에서 잠깐 보였다 사라지지 않게
  String get _progressBarPos => ((_isOfflineDocument && _docPageCount <= 1) || (!_isOfflineDocument && (!_epubLocated || _epubSinglePage)))
      ? 'hidden'
      : (_progressBarHidden ? 'hidden' : _progressBarPosSetting);
  bool _progressBarHidden = false; // 도구 모음 설정의 진행바 숨기기
  bool _epubLocated = false; // EPUB 첫 위치 알림을 받았는지
  bool _epubAtStart = false; // EPUB 책의 첫 화면인지
  bool _epubAtEnd = false; // EPUB 책의 마지막 화면인지
  int _pptStepsLeft = 0; // PPT 지금 슬라이드에 남은 애니메이션 단계 수
  bool _epubSinglePage = false; // EPUB 전체가 한 화면(장 1개, 화면 1쪽)
  String _memoToolbarPos = 'bottom'; // 메모 도구모음 위치
  int _rotateTapCount = 0; // 화면 회전 아이콘 흔들림 애니메이션용
  List<BookmarkItem> _bookmarks = [];

  /// 북마크는 한글·워드·PPT 문서에서만 (EPUB·TXT는 쓰지 않음)
  bool get _bookmarksOn => _isOfflineDocument && !_isTxt;

  /// 지금 쪽이 북마크돼 있는지 (한 쪽·두 쪽·스크롤 보기마다 따로: 그 보기에서 한 북마크만)
  bool get _isCurrentPageBookmarked {
    if (_bookmarks.isEmpty || !mounted) return false;
    final String? pos = _currentCfi;
    if (pos == null || pos.isEmpty) return false;
    return _isBookmarkedAt(pos);
  }

  bool _isBookmarkedAt(String pos) {
    final bool spread = !_pageModeScroll && _bookmarkSpreadNow;
    return _bookmarks.any((bm) => bm.position == pos && bm.spread == spread && bm.scroll == _pageModeScroll);
  }

  /// 북마크할 자리: 스크롤 보기는 화면에 절반 이상(가장 많이) 보이는 쪽, 그 밖은 지금 쪽
  Future<String?> _bookmarkTarget() async {
    if (_pageModeScroll && _docVertical) {
      final int? p = await _hwpController.mostVisiblePage();
      if (p != null && p >= 0) return '$_documentPositionPrefix:$p';
    }
    return _currentCfi;
  }

  /// 스크롤 보기 북마크의 쪽 번호들 (쪽에 책갈피를 붙임)
  Set<int> get _scrollMarkPages => {
        for (final bm in _bookmarks)
          if (bm.scroll)
            if (RegExp(r'^[a-z]+:(\d+)$').firstMatch(bm.position) case final m?) int.parse(m.group(1)!),
      };
  String _marksSent = '';

  /// 한글·워드 스크롤 보기: 북마크한 쪽 책갈피를 문서 화면에 알림 (바뀐 때만)
  void _syncScrollMarks() {
    if (!_docVertical) return;
    final pages = _scrollMarkPages.toList()..sort();
    final String sig = '$_docPageCount|${pages.join(',')}';
    if (sig == _marksSent) return;
    _marksSent = sig;
    _hwpController.setScrollMarks(pages);
  }

  /// 페이지 모드를 스크롤(true) / 탭·슬라이드(false)로 바꿈 (뷰어 설정의 '스크롤'과 같음)
  void _mutateScrollMode(bool val) {
    _pageModeScroll = val;
    if (val) {
      // 켜기 직전의 탭·슬라이드를 기억해 두었다가 스크롤을 다시 끄면 되돌림
      if (_pageModeTap || _useSwipeTurn) {
        PageModeMemory.tap = _pageModeTap;
        PageModeMemory.slide = _useSwipeTurn;
      }
      _useSwipeTurn = false;
      _pageModeTap = false;
    } else {
      _pageModeTap = PageModeMemory.tap;
      _useSwipeTurn = PageModeMemory.slide;
    }
  }

  Future<void> _setScrollModeTo(bool val) async {
    if (val == _pageModeScroll || (val && (_isPresentation || _isSpreadsheet))) return;
    setState(() => _mutateScrollMode(val));
    await StorageService.setPageModeTap(_pageModeTap);
    await StorageService.setPageModeScroll(_pageModeScroll);
    await StorageService.setUseSwipeTurn(_useSwipeTurn);
    _onPageModeChanged();
  }

  double _progress = 0.0;
  bool _hasRestoredInitialPosition = false;

  Offset? _pointerDownPosition;
  DateTime? _pointerDownTime;

  String _tr(String ko, String en, String zh, String ja) =>
      AppI18n.t(StorageService.appLangNotifier.value, ko: ko, en: en, zh: zh, ja: ja);

  @override
  void initState() {
    super.initState();
    // 파일 안 편안한 모드: 저장값을 바로 알아 처음부터 덮음 (서재에서 넘어올 때 덮개가 끊기지 않게)
    _docComfort = ComfortTint.filePref && _docComfortAllowed;
    ComfortTint.setFile(this, _docComfort);
    _tintHold.open(); // 파일을 보는 동안 편안한 모드 덮개를 걷음
    _epubZoomController.addListener(_onZoomMatrixChanged);
    ToolbarLayout.current.addListener(_onToolbarLayout); // 도구 모음 설정에서 아이콘 배치를 바꾸면 바로 다시 그림
    MemoTools.changed.addListener(_onToolbarLayout); // 메모 도구 설정(테이프 숨기기 등)이 바뀌면 다시 그림
    SystemBars.enterViewer(); // 파일 열람 중에는 상태표시줄·내비게이션 바를 모두 숨김
    _activeFilePath = widget.filePath;
    _loadNeighborFiles();
    WidgetsBinding.instance.addObserver(this);
    _startOutlineCacheRead(); // 저장해 둔 목차를 문서가 열리는 동안 미리 읽어 둠
    _docSel.addListener(_syncDocScrollLock);
    _docSel.addListener(_scheduleDocCopyMarks);
    _initReader();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tintHold.watch(context);
  }

  /// 페이지 이동 고르기 (도구 모음): 음량 버튼 / 탭 / 슬라이드(책처럼 넘기기) / 스크롤(스크롤바 끄기). 창을 닫을 때 적용
  Future<void> _pickPageMode() async {
    final r = await showPageModeDialog(
      context,
      tr: _tr,
      current: (volume: _useVolumeTurn, tap: _pageModeTap, slide: _useSwipeTurn, scroll: _pageModeScroll, curl: StorageService.pageCurl, barOff: ScrollThumbBar.off.value, guideOff: StorageService.tapGuideOff),
      allowScroll: !_isPresentation, // PPT는 스크롤 보기 없음 (슬라이드 단위로 넘김)
      allowCurl: !_isPresentation && !_isSpreadsheet,
    );
    if (r == null || !mounted) return;
    if (r.volume != _useVolumeTurn) {
      setState(() => _useVolumeTurn = r.volume);
      await StorageService.setUseVolumeTurn(r.volume);
      if (!mounted) return;
    }
    final bool tapBefore = _pageModeTap;
    final bool modeChanged = r.tap != _pageModeTap || r.slide != _useSwipeTurn || r.scroll != _pageModeScroll;
    setState(() {
      if (r.scroll != _pageModeScroll) _mutateScrollMode(r.scroll);
      if (!r.scroll) {
        _pageModeTap = r.tap;
        _useSwipeTurn = r.slide;
      }
    });
    if (r.curl != StorageService.pageCurl) {
      await StorageService.setPageCurl(r.curl);
      _syncCurlSwipe();
    }
    if (r.barOff != ScrollThumbBar.off.value) {
      ScrollThumbBar.off.value = r.barOff;
      await StorageService.setScrollBarOff(r.barOff);
    }
    if (r.guideOff != StorageService.tapGuideOff) await StorageService.setTapGuideOff(r.guideOff);
    if (modeChanged) {
      // 스크롤로 설정된 채 PPT를 보는 중: 여기서 바꾼 것은 이 파일에서만 (다른 파일은 다시 스크롤)
      if (!(_isPresentation && _storedPageModeScroll)) {
        await StorageService.setPageModeTap(_pageModeTap);
        await StorageService.setPageModeScroll(_pageModeScroll);
        await StorageService.setUseSwipeTurn(_useSwipeTurn);
      }
      _onPageModeChanged();
    }
    // 탭을 켜면 탭 영역 안내를 보여 줌
    if (mounted && !tapBefore && _pageModeTap && !StorageService.tapGuideOff) _showTapGuide();
  }

  void _setPageDisplay(String mode) {
    if (!mounted || mode == _pageDisplay) return;
    setState(() {
      _initialCfi = _currentCfi;
      _pageDisplay = mode;
    });
  }

  /// 도구 모음 설정 초기화: 아이콘 배치·숨김, 진행바 보이기, 음량 버튼 끄기 (길게 눌러 옮긴 도구 모음·메모 도구 모음·진행바·스크롤 막대도 처음 자리로)
  Future<void> _resetViewerSettings() async {
    setState(() {
      _useVolumeTurn = false;
      _progressBarPosSetting = 'bottom';
      _progressBarHidden = false;
      _memoToolbarPos = 'bottom';
      _toolbarPos = 'bottom';
    });
    ScrollThumbBar.leftHanded.value = false;
    await ToolbarLayout.save(ToolbarLayout.defaults());
    await StorageService.setUseVolumeTurn(false);
    await StorageService.setProgressBarPosition('bottom');
    await StorageService.setProgressBarHidden(false);
    await StorageService.setMemoToolbarPosition('bottom');
    await StorageService.setToolbarPosition('bottom');
    await StorageService.setQuickMenuSide('right');
  }

  /// 페이지 모드가 바뀌었을 때: 보던 자리에서 다시 보여 줌 (EPUB은 넘김/스크롤 방식이 바뀌어 다시 염)
  void _onPageModeChanged() {
    if (!mounted) return;
    setState(() {
      _initialCfi = _currentCfi;
      // 스크롤 보기에서는 메모를 쓰지 않음 (한글·워드는 스크롤에서도 쪽 메모를 씀)
      if (_pageModeScroll && !_docVertical) {
        _isMemoMode = false;
        _isEraserMode = false;
        _allowFingerDrawing = false;
        _isStylusDown = false;
      }
    });
    if (_docVertical) unawaited(_pushScrollMemos());
    // 스크롤을 끄면 스크롤에서 보던 쪽을 그대로 이어서
    if (!_pageModeScroll && _isOfflineDocument && !_isTxt && !_isSpreadsheet && _docPageCount > 0) {
      unawaited(_hwpController.display('$_documentPositionPrefix:$_docPage'));
    }
    if (!_isOfflineDocument) {
      try {
        _epubController.setSwipeEnabled(_useSwipeTurn && !_pageModeScroll && !_curlOn);
      } catch (_) {}
    }
  }

  /// 화면 회전 고르기 (자동 / 세로 고정 / 가로 고정)
  Future<void> _pickRotation() async {
    final bool? want = StorageService.desiredLandscapeNotifier.value;
    final current = want == null ? 'auto' : (want ? 'landscape' : 'portrait');
    final picked = await showRotationDialog(context, current: current, tr: _tr);
    if (picked == null || !mounted) return;
    await _applyRotation(picked);
  }

  Future<void> _applyRotation(String mode) async {
    if (_anyZoomed) _resetAnyZoom(); // 확대한 채로 돌리면 원래 크기로 보여 주며 돌림
    StorageService.desiredLandscapeNotifier.value = mode == 'auto' ? null : mode == 'landscape';
    setState(() => _rotateTapCount++);
    try {
      await _pdfChannel.invokeMethod('setScreenOrientation', {'mode': mode == 'auto' ? 'unspecified' : mode});
    } catch (_) {}
    if (mounted) setState(() {});
  }

  /// 지금 화면 회전 설정 아이콘
  String get _rotationModeNow {
    final bool? want = StorageService.desiredLandscapeNotifier.value;
    return want == null ? 'auto' : (want ? 'landscape' : 'portrait');
  }

  /// 페이지 표시 고르기 (한 페이지 / 두 페이지 / 자동)
  /// 여백 줄이기 켜고 끄기 (한글·워드, 쪽 넘김·스크롤 보기 모두). 메모는 쪽 기준이라 비율에 맞춰 따라감
  Future<void> _toggleTrimMargins() async {
    HapticFeedback.selectionClick();
    final bool on = !_trimMargins;
    _snapCaptureSerial++;
    _snapHide();
    _dropIdleShot();
    _dropBackShots();
    final before = _pageSlots;
    setState(() {
      _trimMargins = on;
      _memoLayoutPending = !_docVertical;
    });
    unawaited(StorageService.setTrimMargins(on));
    if (_docVertical) {
      // 스크롤 보기 메모는 문서가 쪽 위에 직접 그려 비율이 함께 바뀜
      await Future<void>.delayed(const Duration(milliseconds: 120));
      if (mounted) unawaited(_pushScrollMemos());
      return;
    }
    // 쪽 넘김 보기: 문서가 새 자리로 다시 그리는 대로 쪽 자리를 바로 받아 메모를 맞춤 (짧은 간격으로 확인)
    for (int i = 0; i < 20 && mounted; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
      if (!mounted) return;
      await _refreshPageFrames();
      final now = _pageSlots;
      if (now != null && now.isNotEmpty && (before == null || before.isEmpty || now.first.frame != before.first.frame || now.first.page != before.first.page)) break;
    }
    if (mounted) setState(() => _memoLayoutPending = false);
  }

  Future<void> _pickPageDisplay() async {
    await showPageDisplayDialog(
      context,
      current: _pageDisplay,
      tr: _tr,
      scrollMode: _pageModeScroll,
      onChanged: (mode) {
        StorageService.setPageDisplay(mode);
        _setPageDisplay(mode);
      },
    );
  }


  /// 같은 그룹 내의 이전(step: -1) 또는 다음(step: 1) 파일로 즉시 이동
  // 이전·다음 파일: 서재 목록을 한 줄로 세워(정렬 설정 그대로) 앞뒤 파일이 있을 때만 이동. 없으면 단추가 잠김
  String? _prevFilePath, _nextFilePath;

  Future<void> _loadNeighborFiles() async {
    final currentPath = widget.filePath.replaceAll(RegExp(r'(_v25_converted|\.v2\.converted|\.converted)\.epub$'), '');
    final prev = await LibraryNav.neighbor(currentPath, -1);
    final next = await LibraryNav.neighbor(currentPath, 1);
    if (!mounted) return;
    setState(() {
      _prevFilePath = prev;
      _nextFilePath = next;
    });
  }

  Future<void> _openAdjacentFileInSameGroup(int step) async {
    final String? target = step < 0 ? _prevFilePath : _nextFilePath;
    if (target == null || !File(target).existsSync()) return;
    final nextFile = File(target);
    if (!mounted) return;

    final nextName = nextFile.path.split(Platform.pathSeparator).last;
    final nextExt = nextName.split('.').last.toLowerCase();

    showAppToast(context, nextName);

    final bool fromLeft = step < 0;
    if (const ['epub', 'txt', 'docx', 'doc', 'hwpx', 'hwp', 'pptx', 'ppt', 'xlsx', 'xlsm', 'xls'].contains(nextExt)) {
      Navigator.pushReplacement(
        context,
        PushAsideRoute(
          swipeBack: false,
          fromLeft: fromLeft,
          builder: (_) => ReaderScreen(filePath: nextFile.path, bookTitle: nextName),
        ),
      );
    } else if (nextExt == 'pdf') {
      Navigator.pushReplacement(
        context,
        PushAsideRoute(
          swipeBack: false,
          fromLeft: fromLeft,
          builder: (_) => UniversalMediaReaderScreen(
            files: [nextFile],
            title: nextName,
            isPdf: true,
          ),
        ),
      );
    } else {
      Navigator.pushReplacement(
        context,
        PushAsideRoute(
          swipeBack: false,
          fromLeft: fromLeft,
          builder: (_) => UniversalMediaReaderScreen(
            files: [nextFile],
            title: nextName,
            isPdf: false,
          ),
        ),
      );
    }
  }

  Future<void> _initReader() async {
    if (!_isOfflineDocument) {
      // 깨진 EPUB은 화면을 띄우기 전에 알기 쉬운 오류로 알려 준다
      try {
        await EpubValidation.validate(File(_activeFilePath));
      } catch (e) {
        if (mounted) {
          setState(() => _isLoading = false);
          _handleEpubLoadError(e.toString());
        }
        return;
      }
    }
    final savedCfi = await StorageService.getLastPosition(widget.filePath);
    // 페이지 기억하기를 끄면 처음부터
    final savedProg = StorageService.rememberPage ? await StorageService.getProgress(widget.filePath) : 0.0;
    final pageDisplay = await StorageService.getPageDisplay();
    final trimMargins = await StorageService.getTrimMargins();
    UserFontEntry? epubFont;
    try {
      epubFont = await UserFonts.epubFont();
    } catch (_) {}
    final pageModeTap = await StorageService.getPageModeTap();
    final pageModeScroll = await StorageService.getPageModeScroll();
    // 읽기 방향: 직접 정한 적이 없으면 모든 파일 좌→우로 시작
    final bool isRtl = await StorageService.getBookReadingDirectionRtlOrNull(widget.filePath) ?? false;
    final savedBg = await StorageService.getEpubBgTheme();
    final barPos = await StorageService.getProgressBarPosition();
    final barHidden = await StorageService.getProgressBarHidden();
    final memoBarPos = await StorageService.getMemoToolbarPosition();
    final toolbarPos = await StorageService.getToolbarPosition();
    final quickSide = await StorageService.getQuickMenuSide();
    final volTurn = (await StorageService.getUseVolumeTurn()) && !pageModeScroll;
    final swipeTurn = await StorageService.getUseSwipeTurn();

    // 문서(TXT·워드·한글)는 저장된 위치(예: txt:12) 자체가 그 쪽의 메모 열쇠, EPUB은 CFI(없으면 진행률)
    final String initLocKey = (_isOfflineDocument && savedCfi != null && savedCfi.isNotEmpty)
        ? savedCfi
        : _computeLocationKey(savedCfi, savedProg);
    final List<MemoStroke> strokes = await _getMemo(initLocKey);
    // 북마크: 열자마자 책갈피를 보여 주려고 미리 읽어 둠
    final List<BookmarkItem> initBookmarks = _bookmarksOn ? await StorageService.getBookmarks(widget.filePath) : const [];

    _bindHardwareButtons();
    ScrollThumbBar.off.value = await StorageService.getScrollBarOff();

    if (!mounted) return;
    setState(() {
      _initialCfi = savedCfi;
      _currentCfi = savedCfi;
      _progress = savedProg.clamp(0.0, 1.0).toDouble();
      _initialProgress = _progress;
      _currentPageLocationKey = initLocKey;
      _memoBase = initLocKey;
      _bookmarks = initBookmarks;
      _pageDisplay = pageDisplay;
      _trimMargins = trimMargins;
      _epubFont = epubFont;
      _pageModeScroll = pageModeScroll && !_isSpreadsheet && !_isPresentation; // 엑셀은 뷰어 설정 없이 끌어서 이동, PPT는 스크롤 없음
      _storedPageModeScroll = pageModeScroll;
      // 스크롤은 탭과 함께 쓰지 않음
      _pageModeTap = pageModeTap && !_pageModeScroll;
      _isMangaRtlMode = isRtl && !_isTxt; // TXT는 읽기 방향 전환 없음
      // 기본값은 라이트. 종이색은 EPUB에서만 쓰므로 다른 문서에서는 라이트로 보여 준다.
      _epubBgTheme = savedBg.isEmpty || (savedBg == 'sepia' && !_isEpub) || _isPresentation || _isSpreadsheet ? 'white' : savedBg; // PPT는 배경 색상을 적용하지 않음
      if (_docComfort) _epubBgTheme = 'white';
      _progressBarPosSetting = barPos;
      _progressBarHidden = barHidden;
      _memoToolbarPos = memoBarPos;
      _toolbarPos = toolbarPos;
      ScrollThumbBar.leftHanded.value = quickSide == 'left';
      _useVolumeTurn = volTurn;
      // PPT는 스크롤이 없으므로, 스크롤로 설정돼 있으면 이 파일만 슬라이드로 (다른 파일은 그대로 스크롤)
      _useSwipeTurn = (swipeTurn || (_isPresentation && pageModeScroll)) && !_pageModeScroll;
      _memoStrokes = strokes;
      _isLoading = false;
    });
    unawaited(_snapInit());
    // 파일을 열 때마다 탭 존 가이드라인 (앱 설정에서 끌 수 있음). 내용이 먼저 그려진 뒤에 부드럽게
    if (!StorageService.tapGuideOff) {
      Future<void>.delayed(const Duration(milliseconds: 250), () {
        if (mounted) _showTapGuide();
      });
    }
  }

  OverlayEntry? _tapGuide;

  // ── 페이지 이동: EPUB이면 EPUB 뷰어, TXT·워드·한글이면 각 문서 뷰어로 보낸다 ──
  /// 스크롤 모드의 TXT: 쪽 목록을 한 화면씩 움직임 (한글·워드는 문서 화면 안에서 굴림)
  bool get _docScrollActive => _pageModeScroll && _isTxt;

  void _readerNext() {
    _navDir = 1;
    if (_docScrollActive) {
      _scrollCtrl.scrollByScreen(1);
      return;
    }
    if (_isTxt) {
      _txtController.next();
    } else if (_isOfflineDocument) {
      _snapShow(_docPage + _snapStep);
      _hwpController.next();
    } else if (_pageModeScroll) {
      // EPUB 스크롤 보기: 넘김 버튼(음량·S펜)은 다음 챕터로
      _goEpubChapter(1);
    } else {
      _epubController.next();
    }
  }

  void _goEpubChapter(int dir) {
    if (dir > 0 ? _chLast : _chFirst) return;
    setState(() {
      _chAtStart = false;
      _chAtEnd = false;
    });
    _epubController.goChapter(dir);
  }

  void _readerPrevious() {
    _navDir = -1;
    if (_docScrollActive) {
      _scrollCtrl.scrollByScreen(-1);
      return;
    }
    if (_isTxt) {
      _txtController.previous();
    } else if (_isOfflineDocument) {
      _snapShow(_docPage - _snapStep);
      _hwpController.previous();
    } else if (_pageModeScroll) {
      _goEpubChapter(-1);
    } else {
      _epubController.prev();
    }
  }

  void _readerProgress(double value) {
    if (_isTxt) {
      _txtController.toProgress(value);
    } else if (_isOfflineDocument) {
      _hwpController.toProgress(value);
    } else {
      _epubController.toProgressPercentage(value);
    }
  }

  void _readerDisplay(String position) {
    if (_docScrollActive) {
      final m = RegExp(r':(\d+)$').firstMatch(position);
      if (m != null) {
        _scrollCtrl.jumpToPage(int.parse(m.group(1)!));
        return;
      }
    }
    if (_isTxt) {
      _txtController.display(position);
    } else if (_isOfflineDocument) {
      final m = RegExp(r':(\d+)$').firstMatch(position);
      if (m != null) _snapShow(int.parse(m.group(1)!));
      _hwpController.display(position);
    } else {
      _epubController.display(cfi: position);
    }
  }

  // ── 목차 (워드·한글·PPT) ──
  // 1) 파일 안에 '목차'(Contents) 쪽이 있으면 그 항목만
  // 2) 없으면 번호(Ⅰ. / 1. / 1) / (1))로 시작하는 굵은 글씨 줄만 (같은 제목은 한 번)
  // 3) 그래도 없으면 목차 칸에 '표시할 목차가 없어요.' (쪽 번호 목록은 보여 주지 않음)
  // 글자가 그림으로만 된 PPT는 그림 속 글자를 읽어(OCR, 기기 안에서) 같은 규칙을 쓴다.
  // 만든 목차는 파일마다 저장해 두어 다음에 열 때는 다시 분석하지 않고 바로 보여 준다.
  Future<Map<int, List<Map<String, Object?>>>>? _outlineCacheFuture;
  Map<int, List<Map<String, Object?>>>? _cachedOutlines;

  void _startOutlineCacheRead() {
    if (_isTxt || _isSpreadsheet || !_isOfflineDocument || _outlineCacheFuture != null) return;
    _outlineCacheFuture = OutlineCache.read(widget.filePath).then((all) => _cachedOutlines = all);
  }

  /// 목차를 만드는 중이면 진행률(0~1), 아니면 null — 목차 칸에 '목차 만드는 중… n%'로 보임
  /// (목차 칸만 다시 그림: 파일 화면 전체를 다시 그리지 않아 쪽이 많은 문서를 여는 동안에도 버벅이지 않게)
  final ValueNotifier<double?> _outlineProgress = ValueNotifier<double?>(null);

  void _setOutlineProgress(double? p) {
    if (!mounted) return;
    final double? cur = _outlineProgress.value;
    if (p != null && cur != null && (p - cur).abs() < 0.01 && p < 1) return;
    _outlineProgress.value = p;
  }

  Future<void> _loadDocumentOutline(int pageCount) async {
    if (!mounted || _isTxt || _isSpreadsheet) return;
    final cached = (await (_outlineCacheFuture ?? Future.value(const <int, List<Map<String, Object?>>>{})))[pageCount];
    if (!mounted || _docPageCount != pageCount) return;
    if (cached != null) {
      _applyDocumentOutline(cached, pageCount);
      return;
    }
    _setOutlineProgress(0);
    try {
      final items = await _buildDocumentOutline(pageCount);
      if (items == null || !mounted || _docPageCount != pageCount) return; // 중간에 닫힘: 다음에 이어서
      final cleaned = [for (final e in items) {...e, 'title': (e['title'] ?? '').toString().replaceAll(RegExp(r'\s+'), ' ').trim()}];
      await OutlineCache.write(widget.filePath, pageCount, cleaned);
      (_cachedOutlines ??= {})[pageCount] = cleaned;
      _setOutlineProgress(null);
      _applyDocumentOutline(cleaned, pageCount);
    } finally {
      if (mounted && _outlineProgress.value != null) _setOutlineProgress(null);
    }
  }

  /// 목차 만들기. 1) 파일 안 목차 쪽 → 2) 한글·워드: 번호 줄 → 굵은 글씨 줄 / PPT: 슬라이드 제목·부제목
  Future<List<Map<String, Object?>>?> _buildDocumentOutline(int pageCount) async {
    bool alive() => mounted && _docPageCount == pageCount;
    // 첫 화면을 그리는 데 방해되지 않도록 잠시 뒤에 분석
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (!alive()) return null;
    final int scan = math.min(pageCount, 400); // 아주 긴 문서는 앞 400쪽까지만
    await waitViewerDialogsClosed();
    if (!alive()) return null;
    final head = await _hwpController.pageText(0, math.min(pageCount, TocPageParser.searchPages));
    if (!alive()) return null;
    _setOutlineProgress(0.05);
    // 글을 [from, to) 조각으로 나눠 읽으며 진행률 표시
    Future<List<T>> chunked<T>(Future<List<T>> Function(int from, int to) read, int total, double p0, double p1, {int step = 20}) async {
      final out = <T>[];
      for (int from = 0; from < total; from += step) {
        // 설정 창이 열려 있으면 닫힐 때까지 잠깐 멈춤 (창이 버벅이지 않게)
        await waitViewerDialogsClosed();
        if (!alive()) return out;
        out.addAll(await read(from, math.min(total, from + step)));
        if (!alive()) return out;
        _setOutlineProgress(p0 + (p1 - p0) * math.min(1, (from + step) / total));
      }
      return out;
    }

    // 1) 목차 쪽
    if (TocPageParser.parse(head, pageCount) != null) {
      final all = await chunked<String>((f, t) => _hwpController.pageText(f, t), scan, 0.05, 0.95);
      if (!alive()) return null;
      return TocPageParser.parse(all.length < head.length ? head : all, pageCount) ?? const [];
    }
    if (_isPresentation) {
      final letters = head.fold<int>(0, (n, t) => n + RegExp(r'[가-힣A-Za-z]').allMatches(t).length);
      // 글자가 거의 없는 PPT(슬라이드가 그림으로만 된 경우): 그림 속 글자를 읽음
      if (head.isNotEmpty && letters < head.length * 15) return _ocrOutline(pageCount);
      final lines = await chunked<List<Map<String, Object?>>>((f, t) => _hwpController.slideLineData(f, t), pageCount, 0.05, 0.95, step: 10);
      if (!alive()) return null;
      return HeadingRules.slides(lines);
    }
    // 번호·굵은 글씨 줄은 문서 끝까지 찾음 (약전처럼 아주 긴 문서도 뒤쪽 항목까지)
    final int all = math.min(pageCount, 5000);
    await waitViewerDialogsClosed();
    if (!alive()) return null;
    final cands = _isHwpFile
        ? await chunked<Map<String, Object?>>((f, t) => _hwpController.headingCandidates(f, t), all, 0.05, 0.95)
        : await _hwpController.headingCandidates(0, all);
    if (!alive()) return null;
    return HeadingRules.build(cands);
  }

  /// 슬라이드 그림 속 글자를 읽어 목차를 만든다. 슬라이드마다 읽은 결과는 바로바로 저장 (중간에 닫으면 null)
  Future<List<Map<String, Object?>>?> _ocrOutline(int pageCount) async {
    final path = widget.filePath;
    final slides = await OutlineCache.readOcr(path);
    final tmp = Directory('${(await getTemporaryDirectory()).path}/ppt_ocr');
    await tmp.create(recursive: true);
    int fresh = 0;
    // 슬라이드 하나를 [width] 너비로 그려 글자를 읽음
    Future<List<Map<String, Object?>>> readSlide(int page, int width) async {
      final lines = <Map<String, Object?>>[];
      final b64 = await _hwpController.slideImage(page, width: width);
      if (b64 == null) return lines;
      final img = File('${tmp.path}/slide_$page.jpg');
      try {
        await img.writeAsBytes(base64Decode(b64), flush: true);
        final raw = await _pdfChannel.invokeMethod<List<Object?>>('ocrLines', {'path': img.path}) ?? const [];
        for (final e in raw) {
          if (e is! Map) continue;
          final t = (e['t'] ?? '').toString().trim();
          if (t.isEmpty) continue;
          lines.add({'t': t, 'y': e['y'], 'h': e['h']});
        }
      } catch (_) {
      } finally {
        try {
          await img.delete();
        } catch (_) {}
      }
      return lines;
    }

    for (int page = 0; page < pageCount; page++) {
      if (slides.containsKey(page)) continue;
      await waitViewerDialogsClosed();
      if (!mounted || _docPageCount != pageCount) {
        if (fresh > 0) await OutlineCache.writeOcr(path, slides);
        return null;
      }
      slides[page] = await readSlide(page, 1800);
      _setOutlineProgress(0.05 + 0.9 * (page + 1) / pageCount);
      if (++fresh % 5 == 0) await OutlineCache.writeOcr(path, slides);
      // 읽는 화면이 버벅이지 않게 슬라이드 사이에 잠깐 쉼
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    if (!mounted || _docPageCount != pageCount) return null;
    List<String> textsOf() => [for (int p = 0; p < pageCount; p++) [for (final l in slides[p] ?? const <Map<String, Object?>>[]) l['t']].join('\n')];
    // 목차 슬라이드가 있으면 그것만, 없으면 슬라이드마다 제목(가장 큰 글자)과 그 바로 아래 부제목
    var toc = TocPageParser.parse(textsOf(), pageCount);
    if (toc != null) {
      // 목차 슬라이드는 글자가 작아 잘못 읽기 쉬움: 크기를 바꿔 여러 번 읽고, 같은 항목끼리 비교해 고름
      final tocPage = TocPageParser.tocPageOf(textsOf(), toc);
      final variants = <List<Map<String, Object>>>[];
      if (tocPage != null && mounted) {
        final original = slides[tocPage] ?? const <Map<String, Object?>>[];
        for (final w in const [2400, 3200, 1400]) {
          if (!mounted) break;
          final again = await readSlide(tocPage, w);
          if (again.isEmpty) continue;
          slides[tocPage] = again;
          final v = TocPageParser.parse(textsOf(), pageCount);
          if (v != null) variants.add(v);
        }
        slides[tocPage] = original;
      }
      final base = toc;
      toc = [
        for (final e in base)
          {
            ...e,
            'title': TocPageParser.chooseTitle(
              '${e['title']}',
              [
                for (final v in variants)
                  for (final x in v)
                    if (x['page'] == e['page'] && (x['level'] == e['level']) && _sameTocEntry('${x['title']}', '${e['title']}')) '${x['title']}',
              ],
              // 연결된 슬라이드(와 바로 다음 슬라이드)의 제목·부제목: 큰 글씨라 더 정확히 읽힘
              [
                for (final p in [e['page'] as int, (e['page'] as int) + 1])
                  if (p < pageCount)
                    for (final l in slides[p] ?? const <Map<String, Object?>>[]) '${l['t']}',
              ],
            ),
          },
      ];
    }
    final List<Map<String, Object?>> items = toc ??
        HeadingRules.slides([for (int p = 0; p < pageCount; p++) slides[p] ?? const <Map<String, Object?>>[]], ocr: true);
    await OutlineCache.clearOcr(path);
    return items;
  }

  /// 다른 크기로 다시 읽은 목차 항목이 같은 항목인가 (번호가 같거나 글이 꽤 비슷)
  static bool _sameTocEntry(String a, String b) {
    final na = RegExp(r'^\(?(\d{1,3}(?:[.\-]\d{1,3})?)').firstMatch(a.trim())?.group(1);
    final nb = RegExp(r'^\(?(\d{1,3}(?:[.\-]\d{1,3})?)').firstMatch(b.trim())?.group(1);
    if (na != null && nb != null) return na == nb;
    final x = a.replaceAll(RegExp(r'\s+'), ''), y = b.replaceAll(RegExp(r'\s+'), '');
    if (x.isEmpty || y.isEmpty) return false;
    int same = 0;
    for (final ch in x.split('')) {
      if (y.contains(ch)) same++;
    }
    return same >= x.length * 0.6;
  }

  void _applyDocumentOutline(List<Map<String, Object?>> items, int pageCount) {
    if (!mounted || items.isEmpty || _docPageCount != pageCount) return;
    final chapters = <EpubChapter>[];
    final levels = <int>[];
    for (final item in items) {
      final int page = (item['page'] as int).clamp(0, math.max(0, pageCount - 1)).toInt();
      final String title = (item['title'] as String).trim();
      if (title.isEmpty) continue;
      chapters.add(EpubChapter(
        title: title,
        href: '$_documentPositionPrefix:$page',
        id: '$_documentPositionPrefix:$page#${chapters.length}',
        subitems: const [],
      ));
      levels.add((item['level'] as int).clamp(1, 6).toInt());
    }
    if (chapters.isEmpty) return;
    setState(() {
      _chapters = chapters;
      _chapterLevels = levels;
    });
  }

  /// 문서를 다 읽어 들였을 때: 저장해 둔 목차가 있으면 바로 그것을, 없으면 분석한다 (목차가 없으면 '표시할 목차가 없어요.')
  void _onDocumentLoaded(int pageCount) {
    if (!mounted) return;
    _marksSent = ''; // 문서를 다시 열면 스크롤 보기 책갈피도 다시 알림
    setState(() {
      _chapterLevels = const [];
      _docPageCount = pageCount;
      _docLoadedPages = pageCount;
      _chapters = const [];
    });
    if (_isTxt || _isSpreadsheet) return;
    if (_isWordOrHwp) unawaited(_pushScrollMemos());
    // 쪽 크기: 두 쪽 보기 메모를 쪽마다 나눌 때 씀 (받은 뒤 두 쪽 보기면 메모를 다시 읽음)
    _hwpController.pageSizes().then((sizes) {
      if (!mounted || sizes == null) return;
      _docPageSizes = sizes;
      if (_memoPageAnchored && _bookmarkSpreadNow) setState(() => _currentPageLocationKey = '');
    });
    final cached = _cachedOutlines?[pageCount];
    if (cached != null && cached.isNotEmpty) {
      _applyDocumentOutline(cached, pageCount); // 같은 프레임에 바로 바뀜 (쪽 목록이 보였다 바뀌지 않음)
      return;
    }
    if (cached != null) return; // 목차 없음으로 저장된 문서
    _loadDocumentOutline(pageCount);
  }


  void _onSheetNames(List<String> names) {
    if (!mounted || !_isSpreadsheet) return;
    setState(() {
      _chapterLevels = const [];
      _chapters = [
        for (int i = 0; i < names.length; i++)
          EpubChapter(title: names[i], href: '$_documentPositionPrefix:$i',
              id: '$_documentPositionPrefix:$i', subitems: const []),
      ];
    });
  }

  /// 문서의 쪽이 바뀌었을 때: 위치 저장 + 그 쪽의 필기 불러오기
  Future<void> _onDocumentLocation(int page, int pageCount, String position, double progress) async {
    if (!mounted) return;
    final waiter = _relocateWaiter;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
    final relocation = ++_docRelocation;
    if (page != _docPage) {
      _lastReadyPage = -1;
      _onPositionChanging();
    } else {
      _dropIdleShot();
    }
    if (_snapShownPage != null && _snapShownPage != page) _snapShow(page);
    if (page != _docPage && !_docVertical) _docSel.clear();
    final String memoKey = _memoKeyFor(position);
    setState(() {
      _docPage = page;
      _docPageCount = pageCount;
      _currentCfi = position;
      _memoBase = position;
      _currentPageLocationKey = memoKey;
      _progress = progress.clamp(0.0, 1.0).toDouble();
      _hasRestoredInitialPosition = true;
      _activeStrokePoints.clear();
      _memoStrokes = [];
    });
    await StorageService.saveLastPosition(widget.filePath, position);
    await StorageService.saveProgress(widget.filePath, progress);
    await StorageService.savePageLabel(widget.filePath, _progressPageLabel());
    if (_isSpreadsheet) return; // No page-anchored drawing layer over the live grid.
    final int seq = ++_memoLoadSeq;
    final Future<List<MemoStroke>> load = _getMemo(memoKey);
    _memoLoading = load;
    final strokes = await load;
    if (mounted && relocation == _docRelocation && seq == _memoLoadSeq && memoKey == _currentPageLocationKey) setState(() => _memoStrokes = strokes);
  }

  Widget _buildDocumentViewer(bool isLandscape) {
    if (_isTxt) {
      return RepaintBoundary(
        key: _txtCaptureKey,
        child: TxtPagedViewer(
          key: ValueKey('text:${widget.filePath}'),
          filePath: widget.filePath,
          controller: _txtController,
          initialPosition: _currentCfi ?? _initialCfi,
          initialProgress: _initialProgress,
          theme: _epubBgTheme,
          spread: _spreadFor(isLandscape),
          rtl: _isMangaRtlMode,
          scroll: _pageModeScroll,
          scrollController: _scrollCtrl,
          onLoaded: _onDocumentLoaded,
          onLocation: _onDocumentLocation,
          onError: _handleEpubLoadError,
        ),
      );
    }
    final shown = _snapShown;
    return Stack(
      fit: StackFit.expand,
      children: [
        // 스크롤 보기 그림이 다 덮고 있거나 목차를 여닫는 동안: 문서 화면(WebView)을 잠시 숨겨 움직임이 끊기지 않게
        Offstage(
          offstage: _tocFreeze != null,
          // 확대·이동은 문서가 직접 그 배율로 그리므로, 화면 확대(InteractiveViewer)는 문서 화면에 걸리지 않게 그대로 되돌림
          // (그림을 늘려 보이지 않아 움직이는 동안에도 글씨가 흐려지지 않음)
          child: AnimatedBuilder(
          animation: _epubZoomController,
          builder: (context, child) {
            // 태블릿은 앱 화면을 크게(UiScale) 보이고 문서는 UiUnscale로 원래 크기라, 확대 화면의 이동 값(앱 단위)을
            // 문서 단위로 바꿔(× _uiScale) 되돌려야 함 — 그대로 뒤집으면 문서 화면 자체가 비껴 놓여 오른쪽·아래가 잘려 보였음
            final Matrix4 m = _epubZoomController.value;
            Matrix4 inv = Matrix4.identity();
            if (_docLiveZoom && (m.getMaxScaleOnAxis() - 1.0).abs() > 0.005) {
              final double s = m.getMaxScaleOnAxis();
              final t = m.getTranslation();
              inv = Matrix4.identity()
                ..scaleByDouble(1 / s, 1 / s, 1, 1)
                ..translateByDouble(-t.x * _uiScale, -t.y * _uiScale, 0, 1);
            }
            return Transform(transform: inv, child: child);
          },
          child: ListenableBuilder(
          listenable: _docSel,
          builder: (context, child) => IgnorePointer(
            ignoring: _docHandleDragging,
            child: child!,
          ),
          child: HwpViewer(
          key: ValueKey('document:${widget.filePath}'),
          filePath: widget.filePath,
          controller: _hwpController,
          editMode: _isHwpEditMode || _isXlsxEditMode,
          onSpreadsheetCellTap: _onXlsxCellTap,
          hasSelection: _hwpHasSelection,
          zoomed: (_epubZoomScale - 1.0).abs() > 0.03,
          onEditState: (st) {
            if (!mounted) return;
            Color parsed = _hwpTextColor;
            final rawCol = st['textColor'];
            if (rawCol is String && rawCol.startsWith('#') && rawCol.length == 7) {
              final v = int.tryParse(rawCol.substring(1), radix: 16);
              if (v != null) parsed = Color(0xFF000000 | v);
            }
            setState(() {
              _hwpHasEdits = st['dirty'] == true;
              _hwpHasSelection = st['hasSelection'] == true;
              _hwpCanUndo = st['canUndo'] == true;
              _hwpCanRedo = st['canRedo'] == true;
              _hwpBold = st['bold'] == true;
              _hwpItalic = st['italic'] == true;
              _hwpUnderline = st['underline'] == true;
              final fs = st['fontSizePt'];
              if (fs is num && fs > 0) _hwpFontSizePt = fs.round();
              _hwpTextColor = parsed;
              if (st['typed'] == true && _hwpSubPanel != null) {
                _hwpSubPanel = null;
              }
            });
            _syncDocScrollLock();
          },
          initialPosition: _currentCfi ?? _initialCfi,
          initialProgress: _initialProgress,
          theme: _epubBgTheme,
          spread: _spreadFor(isLandscape),
          rtl: _isMangaRtlMode,
          // 여백 줄이기: 끄면 쪽 넘김 보기도 스크롤 보기처럼 원본 비율 그대로
          trimMargins: _trimMargins,
          // 한글·워드 스크롤 보기: 쪽을 세로로 늘어놓음 (내보내는 동안은 쪽 넘김 화면으로)
          vertical: _docVertical,
          onScrollMetrics: (top, height, client) {
            final prev = _docScrollMetrics.value;
            if (_docSel.active) {
              final box = _docSelKey.currentContext?.findRenderObject() as RenderBox?;
              final slots = _hwpController.scrollSlots;
              if (_docVertical && box != null && box.hasSize && slots.isNotEmpty && _docSel.anchored) {
                // 쪽마다의 지금 화면 자리로 고른 글 바탕을 다시 놓음 (스크롤·확대·축소·두 손가락으로 줄이는 중에도 글과 딱 맞게)
                final Size bs = box.size;
                _docSel.reproject({
                  for (final e in slots.entries)
                    e.key: Rect.fromLTWH(e.value.left * bs.width, e.value.top * bs.height, e.value.width * bs.width, e.value.height * bs.height),
                });
                _markDocCopyScrolling();
              } else if ((top - prev[0]).abs() > 0.5) {
                final double cssToFlutter = (client > 0 && box != null && box.hasSize) ? (box.size.height / client) : 1.0;
                _docSel.shiftBy(Offset(0, -(top - prev[0]) * cssToFlutter));
                _markDocCopyScrolling();
              }
            }
            _docScrollMetrics.value = [top, height, client];
          },
          onLoaded: _onDocumentLoaded,
          onLocation: _onDocumentLocation,
          onPageReady: _onDocumentPageReady,
          onPasswordNeeded: _onDocPasswordNeeded,
          onStepsLeft: (n) => _pptStepsLeft = n,
          onSheetNames: _onSheetNames,
          onError: _handleEpubLoadError,
          onCancelled: () {
            if (mounted) Navigator.of(context).pop();
          },
        ),
        ),
        ),
        ),
        if (_tocFreeze != null && !_pageModeScroll)
          Positioned.fill(child: IgnorePointer(child: Image.memory(_tocFreeze!, fit: BoxFit.fill, gaplessPlayback: true))),
        // 한 번 본 쪽: 실제 쪽(특히 사진)이 다 준비될 때까지 저장해 둔 화면을 먼저 보여 줌
        if (shown != null && !_pageModeScroll)
          Positioned.fill(
            child: IgnorePointer(
              child: Image.file(shown, fit: BoxFit.fill, gaplessPlayback: true, filterQuality: FilterQuality.medium),
            ),
          ),
        // 한글·워드 스크롤 보기: 오른쪽 회색 막대 (끌면 바로 그 자리로)
        if (_docVertical && _tocFreeze == null)
          Positioned.fill(
            child: ValueListenableBuilder<List<double>>(
              valueListenable: _docScrollMetrics,
              builder: (context, m, _) {
                final double top = m[0], height = m[1], client = m[2];
                if (height <= client + 1 || client <= 0) return const SizedBox.shrink();
                return ScrollThumbBar(
                  ratio: top / (height - client),
                  viewFraction: client / height,
                  onDragRatio: (r) {
                    _docScrollMetrics.value = [r * (height - client), height, client];
                    _hwpController.scrollToRatio(r);
                  },
                );
              },
            ),
          ),
      ],
    );
  }

  Completer<int>? _pageReadyWaiter;

  // 한글·워드 스크롤 보기는 문서 화면(WebView) 안에서 쪽을 세로로 늘어놓아 바로 보여 줌
  bool get _isWordOrHwp => _isOfflineDocument && !_isTxt && !_isSpreadsheet && !_isPresentation;
  bool get _docVertical => _pageModeScroll && _isWordOrHwp;
  // 문서 화면 안 스크롤 위치 [지금 위치, 전체 길이, 보이는 높이] (오른쪽 회색 막대)
  final ValueNotifier<List<double>> _docScrollMetrics = ValueNotifier(const [0, 0, 0]);

  // ── 쪽 화면 저장·미리 띄우기 (워드·한글) ──
  // 비밀번호가 걸린 문서는 쪽 화면을 저장해 두지도, 먼저 띄우지도 않음 (다음에 열 때 비밀번호 전에 내용이 보이던 문제)
  bool _docProtected = false;
  bool get _snapEligible => _isOfflineDocument && !_isTxt && !_isPresentation && !_isSpreadsheet && !_docProtected;

  void _onDocPasswordNeeded() {
    if (!_docProtected) {
      _snapHide();
      setState(() => _docProtected = true);
      unawaited(StorageService.markProtectedDoc(widget.filePath));
      unawaited(() async {
        try {
          final dir = await PageSnapshotService.documentDir(widget.filePath);
          if (dir != null && dir.existsSync()) dir.deleteSync(recursive: true);
        } catch (_) {}
      }());
    }
  }
  Directory? _snapDir;
  File? _snapShown;
  int? _snapShownPage;
  Timer? _snapHideTimer;
  bool get _snapSpread {
    final size = MediaQuery.sizeOf(context);
    return _spreadFor(size.width > size.height);
  }
  int _snapCaptureSerial = 0;
  int get _snapStep => _snapSpread ? 2 : 1;

  /// 쪽 화면 그림을 모두 버림 (편집 저장 뒤): 쓰던 폴더·메모리에 풀어 둔 그림까지 지우고, 바뀐 파일 기준 새 폴더로
  Future<void> _purgePageSnaps() async {
    _snapCaptureSerial++;
    _snapHide();
    _dropIdleShot();
    _dropBackShots(); // 되돌아올 때 쓰려고 찍어 둔 지나온 쪽 그림도 옛 내용
    final Directory? old = _snapDir;
    _snapDir = null;
    try {
      if (old != null && old.existsSync()) old.deleteSync(recursive: true);
    } catch (_) {}
    // 같은 이름으로 다시 찍어도 옛 그림이 보이지 않게 풀어 둔 그림도 비움
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    if (!mounted || !_snapEligible) return;
    final Directory? dir = await PageSnapshotService.documentDir(widget.filePath);
    if (mounted && dir != null) _snapDir = dir;
  }

  Future<void> _snapInit() async {
    if (await StorageService.isProtectedDoc(widget.filePath)) {
      if (mounted) setState(() => _docProtected = true);
      return;
    }
    if (!_snapEligible) return;
    final dir = await PageSnapshotService.documentDir(widget.filePath);
    if (!mounted || dir == null) return;
    _snapDir = dir;
    // 처음 열 때: 마지막으로 보던 쪽(없으면 첫 쪽)을 먼저 보여 준다
    if (_docPageCount == 0) {
      final m = RegExp(r':(\d+)$').firstMatch(_currentCfi ?? _initialCfi ?? '');
      WidgetsBinding.instance.addPostFrameCallback((_) => _snapShow(m != null ? int.parse(m.group(1)!) : 0));
    }
  }

  File? _snapFile(int page) {
    final dir = _snapDir;
    final box = _epubViewRectKey.currentContext?.size;
    if (dir == null || box == null || box.isEmpty) return null;
    final name = PageSnapshotService.fileName(
      page: page,
      width: box.width.round(),
      height: box.height.round(),
      spread: _snapSpread,
      rtl: _isMangaRtlMode,
      theme: _trimMargins ? '${_epubBgTheme}_trim' : _epubBgTheme,
    );
    return File('${dir.path}/$name');
  }

  void _snapShow(int page) {
    // 스크롤 보기는 저장해 둔 쪽 화면을 쓰지 않음 (편집 모드 중에도 스냅샷 덮어쓰지 않음)
    if (!_snapEligible || !mounted || _docVertical) return;
    if (_isHwpEditMode) {
      _snapHide();
      return;
    }
    if (page < 0 || (_docPageCount > 0 && page >= _docPageCount) || _epubZoomScale > 1.03) {
      _snapHide();
      return;
    }
    final file = _snapFile(page);
    if (file == null || !file.existsSync()) {
      _snapHide();
      return;
    }
    _snapHideTimer?.cancel();
    _snapHideTimer = Timer(const Duration(seconds: 8), _snapHide); // 혹시 준비 알림이 안 와도 가린 채 두지 않음
    setState(() {
      _snapShown = file;
      _snapShownPage = page;
    });
  }

  void _snapHide() {
    _snapHideTimer?.cancel();
    if (_snapShown == null || !mounted) return;
    setState(() {
      _snapShown = null;
      _snapShownPage = null;
    });
  }

  /// 쪽 안 그림까지 다 그려졌을 때: 미리 띄운 화면을 걷어 내고, 저장된 화면이 없으면 지금 화면을 저장
  int _lastReadyPage = -1; // 사진까지 다 그려진 마지막 쪽 (넘긴 쪽 그림을 찍을 때 기다림)

  void _onDocumentPageReady(int page) {
    _lastReadyPage = page;
    _refreshPageFrames();
    if (!_book.busy) _scheduleIdleShot();
    final readyWaiter = _pageReadyWaiter;
    if (readyWaiter != null && !readyWaiter.isCompleted) {
      _pageReadyWaiter = null;
      readyWaiter.complete(page);
    }
    // 스크롤 보기에서는 화면을 그림으로 저장하지 않음 (굴리는 동안 화면 저장이 끼어들면 버벅임)
    if (!mounted || !_snapEligible || _docVertical) return;
    if (page != _docPage) return;
    if (_snapShownPage == page) {
      // 실제 쪽이 화면에 그려질 시간을 한 프레임 준 뒤 걷어 냄
      WidgetsBinding.instance.addPostFrameCallback((_) => _snapHide());
    }
    // 다음 쪽 저장 화면을 미리 풀어 두면 넘기는 순간 바로 보인다
    final ahead = _snapFile(page + _snapStep);
    if (ahead != null && ahead.existsSync()) unawaited(precacheImage(FileImage(ahead), context).catchError((_) {}));
    final file = _snapFile(page);
    if (file == null || file.existsSync()) return;
    final serial = ++_snapCaptureSerial;
    Future<void>.delayed(const Duration(milliseconds: 400), () async {
      // 책처럼 넘기는 중에는 화면 저장이 끼어들면 버벅이므로 다 넘어간 뒤에 저장
      for (int i = 0; i < 12 && mounted && _book.busy; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      if (!mounted || serial != _snapCaptureSerial || page != _docPage || _book.busy) return;
      // 넘기는 중·확대 중·필기 중·다른 화면이 덮고 있을 때는 저장하지 않음
      if (_snapShown != null) return;
      if (_isHwpEditMode || _inHwpEditCooldown || _epubZoomScale > 1.03 || _isStylusDown || _activeStrokePoints.isNotEmpty || _slideShow || _findOpen) return;
      try {
        final bytes = await _pdfChannel.invokeMethod<Uint8List>(
          'snapshotWebView',
          // 화면이 깨끗하면 보이는 그대로 GPU 복사 (화면이 멈추지 않음)
          {'background': _getBgColor().toARGB32(), 'scale': 1.0, 'gpu': _screenCleanForShot, 'untint': ComfortTint.untint},
        );
        if (bytes == null || bytes.length < 1024 || !mounted || page != _docPage) return;
        final again = _snapFile(page); // 저장하는 사이 화면 크기가 바뀌었을 수 있음
        if (again == null || again.path != file.path) return;
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(file.path);
      } catch (_) {}
    });
  }

  // 탭 칸·음량 버튼·S펜: 읽기 방향(우→좌)과 상관없이 늘 읽는 순서로 다음/이전
  void _turnNext() {
    setState(() => _activeStrokePoints.clear());
    _readerNext();
  }

  void _turnPrev() {
    setState(() => _activeStrokePoints.clear());
    _readerPrevious();
  }

  void _jumpToFirstPage() {
    if (_currentCfi != null) {
      setState(() {
        _progress = 0.0;
        _activeStrokePoints.clear();
      });
    }
    _readerProgress(0.0);
  }

  void _jumpToLastPage() {
    if (_currentCfi != null) {
      setState(() {
        _progress = 1.0;
        _activeStrokePoints.clear();
      });
    }
    _readerProgress(1.0);
  }

  void _bindHardwareButtons() {
    _volumeKeyService.startListening(
      onVolumeUp: () {
        if (_useVolumeTurn) _turnPrev();
      },
      onVolumeDown: () {
        if (_useVolumeTurn) _turnNext();
      },
    );
  }

  // 읽기 방향 아이콘: ↔ (지금 방향 쪽 화살촉만 노란색)
  Widget _buildDualDirectionIcon() => DirectionArrowIcon(rightToLeft: _isMangaRtlMode, size: 17);

  // ── 메모 되돌리기 / 다시 실행 (현재 보고 있는 페이지 위치 기준) ──
  Future<void> _applyMemoStrokes(String locKey, List<MemoStroke> strokes) async {
    final pg = RegExp(r'^pg:(\d+)$').firstMatch(locKey);
    if (_docVertical && pg != null) {
      await _setScrollPageMemo(int.parse(pg.group(1)!), strokes);
      if (mounted) setState(() {});
      return;
    }
    if (locKey == _currentPageLocationKey) {
      setState(() => _memoStrokes = List<MemoStroke>.of(strokes));
    }
    await _saveMemo(locKey, strokes);
  }

  /// 되돌리기 대상: 스크롤 보기는 문서의 모든 쪽 (가장 최근에 고친 쪽부터), 그 밖은 지금 보기
  List<Object> get _memoHistoryKeys =>
      _docVertical ? [for (int i = 0; i < _docPageCount; i++) 'pg:$i'] : [_currentPageLocationKey];

  List<MemoStroke> _memoNow(Object key) {
    final pg = key is String ? RegExp(r'^pg:(\d+)$').firstMatch(key) : null;
    if (_docVertical && pg != null) return _scrollMemos[int.parse(pg.group(1)!)] ?? const [];
    return _memoStrokes;
  }

  // ── 한글·워드 스크롤 보기 메모: 넘겨 보기와 같은 쪽 메모('pg:쪽')를 문서가 쪽 위에 그려 쪽과 함께 스크롤·확대됨 ──
  Map<int, List<MemoStroke>> _scrollMemos = {};
  Map<int, Rect> _scrollSlots = {}; // 화면에 보이는 쪽 자리 (메모 그리는 층 좌표, 쪽 전체)
  Future<void>? _scrollSlotsLoad;
  final Map<int, List<MemoStroke>> _scrollEraseBefore = {};

  static List<Map<String, Object>> _jsStrokes(List<MemoStroke> list) => MemoTools.s.allHidden ? const [] : [
        for (final s in list)
          if (s.dxList.isNotEmpty)
            {'x': s.dxList, 'y': s.dyList, 'c': s.colorValue, 'w': s.strokeWidth < 0.5 ? s.strokeWidth : s.strokeWidth / 400, 'k': s.kind, 'th': MemoTools.s.tapeHidden},
      ];

  /// 저장된 모든 쪽 메모를 문서에 알림 (문서를 열었을 때·스크롤 보기로 바꿨을 때)
  Future<void> _pushScrollMemos() async {
    if (!_isWordOrHwp) return;
    final all = await StorageService.getAllPageStrokes(widget.filePath);
    if (!mounted) return;
    _scrollMemos = all;
    await _hwpController.setScrollMemos({for (final e in all.entries) e.key: _jsStrokes(e.value)});
  }

  /// 한 쪽 메모를 바꿈 (문서에 다시 그리고, [save]면 저장)
  Future<void> _setScrollPageMemo(int page, List<MemoStroke> strokes, {bool save = true}) async {
    if (strokes.isEmpty) {
      _scrollMemos.remove(page);
    } else {
      _scrollMemos[page] = strokes;
    }
    await _hwpController.setScrollMemo(page, _jsStrokes(strokes));
    if (save && !_isMemoMode) await StorageService.saveLocationStrokes(widget.filePath, 'pg:$page', strokes);
  }

  /// 화면에 보이는 쪽 자리를 다시 받음 (펜을 댈 때마다: 그 사이 스크롤·확대했을 수 있어서)
  Future<void> _refreshScrollSlots() async {
    final f = await _hwpController.visibleSlots();
    if (!mounted) return;
    final stageBox = _book.layerKey.currentContext?.findRenderObject() as RenderBox?;
    final layerBox = _memoLayerKey.currentContext?.findRenderObject() as RenderBox?;
    if (stageBox == null || layerBox == null || !stageBox.attached || !layerBox.attached || !stageBox.hasSize) return;
    final Offset shift = layerBox.globalToLocal(stageBox.localToGlobal(Offset.zero));
    final Size z = stageBox.size;
    _scrollSlots = {
      for (final e in f.entries)
        e.key: Rect.fromLTWH(e.value.left * z.width, e.value.top * z.height, e.value.width * z.width, e.value.height * z.height).shift(shift),
    };
    _scrollSlotViews = {
      for (final e in _hwpController.visibleSlotViews.entries)
        e.key: Rect.fromLTWH(e.value.left * z.width, e.value.top * z.height, e.value.width * z.width, e.value.height * z.height).shift(shift),
    };
  }

  // 쪽마다 화면에 보이는 자리 (여백 줄이기로 가린 여백은 빠짐) — 획이 어느 쪽에서 시작했는지 고를 때 씀
  Map<int, Rect> _scrollSlotViews = {};

  /// 획이 시작한 쪽 (그 쪽 안이 아니면 가장 가까운 쪽)
  MapEntry<int, Rect>? _scrollSlotAt(Offset p) {
    MapEntry<int, Rect>? best;
    double bestD = double.infinity;
    for (final e in _scrollSlots.entries) {
      final r = _scrollSlotViews[e.key] ?? e.value;
      final double dx = p.dx < r.left ? r.left - p.dx : (p.dx > r.right ? p.dx - r.right : 0.0);
      final double dy = p.dy < r.top ? r.top - p.dy : (p.dy > r.bottom ? p.dy - r.bottom : 0.0);
      final double d = dx * dx + dy * dy;
      if (d < bestD) {
        bestD = d;
        best = e;
      }
    }
    return best;
  }

  /// 자동 선 굵기: 형광펜·스티커를 그은 위치의 문서 글자 높이를 인식해 굵기(화면 px) 계산
  /// (상단바 내려옴·확대·스크롤로 인한 _docSelKey ↔ _memoLayerKey 좌표 차이를 정확히 보정)
  Future<double?> _resolveAutoMemoWidth(List<Offset> pts, Size layerSize, {int? scrollPage, Rect? scrollRect}) async {
    final st = MemoTools.s;
    if (!st.autoWidth || pts.isEmpty || layerSize.isEmpty) return null;
    if (!_isOfflineDocument || _isTxt || _isSpreadsheet) return null;
    try {
      final docBox = _docSelKey.currentContext?.findRenderObject() as RenderBox?;
      final memoBox = _memoLayerKey.currentContext?.findRenderObject() as RenderBox?;
      final Size docSize = (docBox != null && docBox.hasSize && !docBox.size.isEmpty) ? docBox.size : layerSize;
      // _docSelKey(WebView 기준) → _memoLayerKey(필기 층 기준) 변환 (상단바·확대 오프셋 자동 반영)
      Rect docRectToMemo(double lx, double ly, double lw, double lh) {
        if (docBox != null && memoBox != null && docBox.hasSize && memoBox.hasSize) {
          final Offset tl = memoBox.globalToLocal(docBox.localToGlobal(Offset(lx, ly)));
          final Offset br = memoBox.globalToLocal(docBox.localToGlobal(Offset(lx + lw, ly + lh)));
          return Rect.fromLTRB(tl.dx, tl.dy, br.dx, br.dy);
        }
        return Rect.fromLTWH(lx, ly, lw, lh);
      }

      final raw = await _hwpController.visibleTextBoxes();
      final List<Rect> rects = <Rect>[];
      if (raw.isNotEmpty) {
        double v(Object? x) => (x as num?)?.toDouble() ?? 0;
        for (final b in raw) {
          if (scrollPage != null && scrollRect != null && b['p'] is num && (b['p'] as num).toInt() == scrollPage) {
            final double pw = v(b['pw']) * scrollRect.width;
            final double ph = v(b['ph']) * scrollRect.height;
            if (pw > 0 && ph > 0) {
              rects.add(Rect.fromLTWH(scrollRect.left + v(b['px']) * scrollRect.width, scrollRect.top + v(b['py']) * scrollRect.height, pw, ph));
              continue;
            }
          }
          final double w = v(b['w']) * docSize.width;
          final double h = v(b['h']) * docSize.height;
          if (w > 0 && h > 0) {
            rects.add(docRectToMemo(v(b['x']) * docSize.width, v(b['y']) * docSize.height, w, h));
          }
        }
      } else if (_isPresentation) {
        final ocr = await _slideOcrLines(docSize);
        for (final l in ocr) {
          rects.add(docRectToMemo(l.rect.left, l.rect.top, l.rect.width, l.rect.height));
        }
      }
      return autoStrokeWidthFromRects(pts, rects, kind: st.tool);
    } catch (_) {
      return null;
    }
  }

  /// 스크롤 보기: 다 쓴 획을 시작한 쪽에 그 쪽 좌표로 저장
  Future<void> _finishScrollStroke() async {
    await _scrollSlotsLoad;
    if (!mounted) return;
    final pts = List<Offset>.of(_activeStrokePoints);
    final slot = pts.isEmpty ? null : _scrollSlotAt(pts.first);
    if (slot == null || slot.value.width <= 0 || slot.value.height <= 0) {
      setState(() => _activeStrokePoints.clear());
      return;
    }
    final Rect r = slot.value;
    final st = MemoTools.s;
    final stroke = MemoStroke(
      dxList: [for (final p in finishMemoPoints(pts)) (p.dx - r.left) / r.width],
      dyList: [for (final p in finishMemoPoints(pts)) (p.dy - r.top) / r.height],
      colorValue: st.color.toARGB32(),
      // 굵기는 쪽 너비에 대한 비율 (확대해 쓰면 그만큼 가늘게 저장 → 넘겨 보기와 같은 굵기)
      strokeWidth: (st.autoWidth
              ? (await _resolveAutoMemoWidth(pts, (_memoLayerKey.currentContext?.findRenderObject() as RenderBox?)?.size ?? MediaQuery.sizeOf(context), scrollPage: slot.key, scrollRect: r) ?? (st.width * _hwpController.scrollZoom))
              : (st.width * _hwpController.scrollZoom)) / r.width,
      kind: st.tool,
    );
    final before = _scrollMemos[slot.key] ?? const <MemoStroke>[];
    _memoHistory.record('pg:${slot.key}', before);
    await _setScrollPageMemo(slot.key, [...before, stroke]);
    if (mounted) setState(() => _activeStrokePoints.clear());
  }

  /// 스크롤 보기 지우개: 보이는 쪽마다 닿은 획을 지움 (저장은 펜을 뗄 때)
  void _eraseScrollAt(Offset pos) {
    final Offset prev = _lastEraserPos ?? pos;
    _lastEraserPos = pos;
    for (final e in _scrollSlots.entries) {
      final list = _scrollMemos[e.key];
      if (list == null || list.isEmpty) continue;
      final next = _erasedStrokes(list, prev, pos, _MemoMap.rect(e.value));
      if (next == null) continue;
      _scrollEraseBefore.putIfAbsent(e.key, () => list);
      unawaited(_setScrollPageMemo(e.key, next, save: false));
    }
  }

  /// 스크롤 보기 지우개를 뗐을 때: 지운 쪽들을 저장하고 되돌리기 기록에 남김
  Future<void> _finishScrollErase() async {
    final changed = Map<int, List<MemoStroke>>.of(_scrollEraseBefore);
    _scrollEraseBefore.clear();
    for (final e in changed.entries) {
      _memoHistory.record('pg:${e.key}', e.value);
      if (!_isMemoMode) await StorageService.saveLocationStrokes(widget.filePath, 'pg:${e.key}', _scrollMemos[e.key] ?? const []);
    }
    if (changed.isNotEmpty && mounted) setState(() {});
  }

  Future<void> _undoMemo() async {
    final r = _memoHistory.undo(_memoHistoryKeys, _memoNow);
    if (r != null) await _applyMemoStrokes(r.$1 as String, r.$2);
  }

  Future<void> _redoMemo() async {
    final r = _memoHistory.redo(_memoHistoryKeys, _memoNow);
    if (r != null) await _applyMemoStrokes(r.$1 as String, r.$2);
  }

  /// 지우개로 문지르기를 끝냈을 때, 실제로 지워진 게 있으면 되돌리기 기록에 남김
  void _finishEraseHistory() {
    final start = _eraseStartStrokes;
    _eraseStartStrokes = null;
    if (start == null) return;
    if (!identical(_memoStrokes, start)) {
      setState(() => _memoHistory.record(_currentPageLocationKey, start));
    }
  }

  List<MemoStroke>? _memoBackupSingle;
  Map<int, List<MemoStroke>>? _memoBackupScroll;

  void _beginMemoSession() {
    _memoBackupSingle = List<MemoStroke>.of(_memoStrokes);
    _memoBackupScroll = {for (final e in _scrollMemos.entries) e.key: List<MemoStroke>.of(e.value)};
    setState(() {
      _isMemoMode = true;
      _isEraserMode = false;
      _isStylusDown = false;
    });
  }

  Future<void> _cancelMemoSession() async {
    final single = _memoBackupSingle;
    final scroll = _memoBackupScroll;
    _memoBackupSingle = null;
    _memoBackupScroll = null;
    setState(() {
      _isMemoMode = false;
      _isEraserMode = false;
      _allowFingerDrawing = false;
      _isStylusDown = false;
      if (single != null) _memoStrokes = List<MemoStroke>.of(single);
      if (scroll != null) _scrollMemos = {for (final e in scroll.entries) e.key: List<MemoStroke>.of(e.value)};
    });
    if (_docVertical && scroll != null) {
      final allPages = <int>{...scroll.keys, ..._scrollMemos.keys};
      for (final p in allPages) {
        final list = scroll[p] ?? const <MemoStroke>[];
        await StorageService.saveLocationStrokes(widget.filePath, 'pg:$p', list);
      }
      await _hwpController.setScrollMemos({for (final e in scroll.entries) e.key: _jsStrokes(e.value)});
    } else if (single != null) {
      await StorageService.saveLocationStrokes(widget.filePath, _currentPageLocationKey, single);
    }
  }

  Future<void> _saveMemoSession() async {
    final prevScroll = _memoBackupScroll;
    _memoBackupSingle = null;
    _memoBackupScroll = null;
    setState(() {
      _isMemoMode = false;
      _isEraserMode = false;
      _allowFingerDrawing = false;
      _isStylusDown = false;
    });
    // 저장 단추를 눌렀을 때만 디스크에 기록 (미저장 이탈·강제 종료 시 자동 저장 원천 차단)
    if (_docVertical) {
      final pages = <int>{..._scrollMemos.keys, if (prevScroll != null) ...prevScroll.keys};
      for (final p in pages) {
        await StorageService.saveLocationStrokes(widget.filePath, 'pg:$p', _scrollMemos[p] ?? const <MemoStroke>[]);
      }
    } else {
      await _saveMemo(_currentPageLocationKey, _memoStrokes);
    }
    if (mounted) showAppToast(context, _tr('저장', 'Saved', '已保存', '保存'));
  }

  List<Widget> _memoPinnedItems() => [
        Semantics(
          button: true,
          label: _tr('취소', 'Cancel', '取消', 'キャンセル'),
          child: InkResponse(
            radius: 18,
            onTap: () => unawaited(_cancelMemoSession()),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: kMemoToolExtent, minHeight: kMemoToolExtent),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Center(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: Text(_tr('취소', 'Cancel', '取消', 'キャンセル'), style: const TextStyle(color: Colors.white70, fontSize: 14, fontWeight: FontWeight.w600)),
                ),
              ),
            ),
          ),
        ),
        MemoDoneButton(
          label: _tr('저장', 'Save', '保存', '保存'),
          onTap: () => unawaited(_saveMemoSession()),
        ),
      ];

  /// 메모 도구모음 항목: 모두 같은 크기 칸(MemoToolButton)이라 간격이 똑같다 (취소·저장은 고정)
  List<Widget> _memoToolItems() {
    final Map<String, Widget> all = {
      'finger': MemoToolButton(
        iconBuilder: (c) => FingerDrawIcon(color: c, size: 22),
        label: _tr('손으로 그리기', 'Finger Writing', '手指书写', '指で手書き'),
        active: _allowFingerDrawing,
        onTap: () => setState(() => _allowFingerDrawing = !_allowFingerDrawing),
      ),
      ..._memoDrawToolsMap(),
      'undo': MemoToolButton(
        icon: Icons.undo,
        label: _tr('되돌리기', 'Undo', '撤销', '元に戻す'),
        enabled: _memoHistory.canUndo(_memoHistoryKeys),
        onTap: _undoMemo,
      ),
      'redo': MemoToolButton(
        icon: Icons.redo,
        label: _tr('다시 실행', 'Redo', '重做', 'やり直し'),
        enabled: _memoHistory.canRedo(_memoHistoryKeys),
        onTap: _redoMemo,
      ),
    };
    return ToolbarLayout.current.value.memoFor(all);
  }

  /// 메모 도구모음 배치: 하단(기본) / 상단 / 왼쪽 / 오른쪽
  Widget _buildMemoToolbar(double bottomInset) {
    final List<Widget> items = _memoToolItems();
    final List<Widget> pinned = _memoPinnedItems();
    Widget mover(Widget bar) => MemoToolbarMover(
          current: _memoToolbarPos,
          onDrop: _moveMemoToolbar,
          feedback: (side) {
            final bool v = side == 'left' || side == 'right';
            return ConstrainedBox(
              constraints: BoxConstraints(maxWidth: v ? 60 : barDragMaxLength(context, vertical: false), maxHeight: v ? barDragMaxLength(context, vertical: true) : 60),
              child: MemoToolbar(vertical: v, children: items, pinned: pinned),
            );
          },
          child: bar,
        );
    final double topInset = MediaQuery.paddingOf(context).top;
    final double baseBottom = math.max<double>(bottomInset + 24.0, 28.0);
    final double bottomBarSpace = (_showControls && _progressBarPos == 'bottom') ? 46.0 : 0.0;
    final double topOffset = topInset + (_showControls ? 64.0 + _topBarsSpace : 16.0);
    switch (_memoToolbarPos) {
      case 'top':
        return Positioned(
          key: const ValueKey('memo_toolbar'),
          top: topOffset,
          left: 12 + _safeSides.left,
          right: 12 + _safeSides.right,
          child: Center(child: mover(MemoToolbar(children: items, pinned: pinned))),
        );
      case 'left':
      case 'right':
        final bool isLeft = _memoToolbarPos == 'left';
        // 같은 쪽에 세로 진행바가 있으면 그 안쪽으로 비켜서 배치
        final double edge = ((_showControls && _progressBarPos == _memoToolbarPos) ? 56.0 : 12.0) + (isLeft ? _safeSides.left : _safeSides.right);
        // 아래쪽 진행바·도구 모음과 겹치지 않도록
        final double bottomLimit = _memoBarToFloorLandscape
            // 가로 모드: 바닥까지
            ? baseBottom
            : baseBottom + bottomBarSpace + (_showControls ? 52.0 : 8.0);
        return Positioned(
          key: const ValueKey('memo_toolbar'),
          top: topOffset,
          bottom: bottomLimit,
          left: isLeft ? edge : null,
          right: isLeft ? null : edge,
          child: Center(widthFactor: 1, child: mover(MemoToolbar(vertical: true, children: items, pinned: pinned))),
        );
      default:
        return Positioned(
          key: const ValueKey('memo_toolbar'),
          // 파일 도구 모음이 보이면 그 위에 (도구 모음 높이 52 + 사이 8)
          bottom: baseBottom + bottomBarSpace + ((_showControls && _toolbarPos != 'top') ? 60.0 : 0.0),
          left: 12 + _safeSides.left,
          right: 12 + _safeSides.right,
          child: Center(child: mover(MemoToolbar(children: items, pinned: pinned))),
        );
    }
  }

  /// EPUB·TXT 본문이 시작하는 높이: 상단바(위 여백 + 버튼 줄 48) 아래로 살짝 띄움
  double get _readerTextTop {
    // 메뉴를 열 때 상태표시줄이 나타나도 본문 자리가 그대로이도록 (바뀌면 책 화면이 다시 그려지며 깜빡임)
    final double barBottom = SystemBars.stableTop(context) + 48.0;
    // TXT는 화면 안쪽에 자체 여백(32)이 있어 그만큼 덜 내린다
    if (_isTxt) return math.max(12.0, barBottom + 10.0 - TxtPageDocument.margin);
    // EPUB: 빈 곳을 줄이려고 상단바와 겹치더라도 상태표시줄 바로 아래에서 시작
    // (책 화면 안쪽 위 여백도 8로 줄여 첫 줄이 상단바 아랫부분쯤에 옴)
    return SystemBars.stableTop(context);
  }

  /// 메모 도구 모음을 길게 눌러 끌어 놓은 곳(가까운 가장자리)으로 옮기고 기억
  Future<void> _moveMemoToolbar(String pos) async {
    if (pos == _memoToolbarPos) return;
    setState(() => _memoToolbarPos = pos);
    await StorageService.setMemoToolbarPosition(pos);
  }

  /// 카메라(디스플레이 컷아웃)·시스템 영역 여백. 떠 있는 UI가 카메라를 가리지 않도록 좌우에 더한다.
  EdgeInsets get _safeSides => MediaQuery.viewPaddingOf(context);

  bool get _isLandscapeNow {
    final Size sz = MediaQuery.sizeOf(context);
    return sz.width > sz.height;
  }

  /// 가로 모드에서 메모 도구모음이 왼쪽/오른쪽(세로)에 있을 때:
  /// 세로 공간이 좁으므로 메모 도구모음은 바닥까지 길게 내려온다.
  bool get _memoBarToFloorLandscape =>
      _isMemoMode &&
      _showControls &&
      _isLandscapeNow &&
      (_memoToolbarPos == 'left' || _memoToolbarPos == 'right');

  /// 가로 모드 + 하단 진행바: 진행바를 메모 도구모음 쪽에서 줄인다
  bool get _memoBarBesideProgress =>
      _memoBarToFloorLandscape && _progressBarPos == 'bottom';

  /// 위 상황에서 진행바가 메모 도구모음 쪽에서 비켜 주는 폭 (메모 도구모음 폭 48 + 간격 8)
  static const double _memoBarSideInset = 54.0;

  /// 펜·형광펜·테이프·지우개·숨기기 단추 (고른 것을 한 번 더 누르면 설정 창)
  Map<String, Widget> _memoDrawToolsMap() {
    final st = MemoTools.s;
    Widget tool(String kind, String label) => MemoToolButton(
          iconBuilder: (c) => MemoToolIcon(kind: kind, color: c, accent: st.colorOf(kind).withValues(alpha: 1), size: 22),
          label: label,
          active: !_isEraserMode && st.tool == kind,
          onTap: () {
            setState(() {
              _isEraserMode = false;
              st.tool = kind;
            });
            MemoTools.save();
            if (_docVertical) {
              unawaited(_hwpController.setScrollMemos({for (final e in _scrollMemos.entries) e.key: _jsStrokes(e.value)}));
            }
          },
          onReselect: (_) => _openMemoToolPanel(kind),
        );
    return {
      'pen': tool('pen', _tr('펜 (한 번 더 누르면 설정)', 'Pen (tap again: settings)', '笔 (再点一次: 设置)', 'ペン (もう一度タップ: 設定)')),
      'hl': tool('hl', _tr('형광펜 (한 번 더 누르면 설정)', 'Highlighter (tap again: settings)', '荧光笔 (再点一次: 设置)', '蛍光ペン (もう一度タップ: 設定)')),
      'tape': tool('tape', _tr('스티커 (한 번 더 누르면 설정)', 'Sticker (tap again: settings)', '贴纸 (再点一次: 设置)', 'ステッカー (もう一度タップ: 設定)')),
      'eraser': MemoToolButton(
        iconBuilder: (c) => EraserIcon(color: c),
        label: _tr('지우개 (한 번 더 누르면 설정)', 'Eraser (tap again: settings)', '橡皮擦 (再点一次: 设置)', '消しゴム (もう一度タップ: 設定)'),
        active: _isEraserMode,
        onTap: () => setState(() => _isEraserMode = true),
        onReselect: (_) => _openEraserPanel(),
      ),
      'hideAll': MemoToolButton(
        iconBuilder: (c) => Icon(st.allHidden ? Icons.visibility_off_outlined : Icons.visibility_outlined, color: c, size: 21),
        label: st.allHidden
            ? _tr('모든 메모 보이기', 'Show All Memos', '显示所有笔记', 'すべてのメモを表示')
            : _tr('모든 메모 숨기기', 'Hide All Memos', '隐藏所有笔记', 'すべてのメモを隠す'),
        active: st.allHidden,
        onTap: () {
          setState(() => st.allHidden = !st.allHidden);
          MemoTools.save();
          if (_docVertical) {
            unawaited(_hwpController.setScrollMemos({for (final e in _scrollMemos.entries) e.key: _jsStrokes(e.value)}));
          }
        },
      ),
    };
  }

  Future<void> _openMemoToolPanel(String kind) async {
    await showMemoToolPanel(context: context, kind: kind, tr: _tr);
    if (mounted) setState(() => _isEraserMode = false);
  }

  Future<void> _openEraserPanel() => showEraserPanel(
        context: context,
        tr: _tr,
        onClearLines: () => _clearMemos((s) => s.kind != 'tape'),
        onClearTapes: () => _clearMemos((s) => s.kind == 'tape'),
      );

  /// 보고 있는 쪽의 메모 가운데 [which]에 드는 것을 모두 지움 (되돌리기 가능)
  Future<void> _clearMemos(bool Function(MemoStroke s) which) async {
    // 스크롤 보기: 화면에 가장 많이 보이는 쪽
    if (_docVertical) {
      final int? p = await _hwpController.mostVisiblePage();
      if (p == null || !mounted) return;
      final before = _scrollMemos[p] ?? const <MemoStroke>[];
      if (!before.any(which)) return;
      _memoHistory.record('pg:$p', before);
      await _setScrollPageMemo(p, [for (final s in before) if (!which(s)) s]);
      if (mounted) setState(() {});
      return;
    }
    if (!_memoStrokes.any(which)) return;
    final locKey = _currentPageLocationKey;
    _memoHistory.record(locKey, _memoStrokes);
    final after = [for (final s in _memoStrokes) if (!which(s)) s];
    setState(() => _memoStrokes = after);
    await _saveMemo(locKey, after);
  }

  /// 지우개: 이전 좌표~지금 좌표를 이은 캡슐에 닿은 부분을 지움 (드래그 중에는 저장하지 않음)
  void _eraseStrokeAt(Offset localPos, _MemoMap map) {
    if (_memoStrokes.isEmpty || !map.valid) {
      _lastEraserPos = localPos;
      return;
    }
    final Offset prevPos = _lastEraserPos ?? localPos;
    _lastEraserPos = localPos;
    final next = _erasedStrokes(_memoStrokes, prevPos, localPos, map);
    if (next != null) setState(() => _memoStrokes = next);
  }

  /// [prevPos]→[localPos]로 문지른 지우개에 닿은 부분을 뺀 획들 (지운 게 없으면 null)
  List<MemoStroke>? _erasedStrokes(List<MemoStroke> strokes, Offset prevPos, Offset localPos, _MemoMap map) => eraseMemoStrokes(
        strokes,
        prevPos,
        localPos,
        toLocal: map.toLocal,
        toFrac: map.toFrac,
        unit: map.unit,
        hitRadius: math.max<double>(15.0, MemoTools.s.penWidth * 3.2),
      );

  /// 탭 존 가이드라인 띄우기 (앞에 떠 있던 것은 지움)
  void _showTapGuide() {
    if (_tapGuide?.mounted ?? false) _tapGuide!.remove();
    _tapGuide = null;
    unawaited(showTapZoneGuide(context, tapTurn: () => _pageModeTap && !_slideShow && !_isSpreadsheet, tr: _tr).then((e) {
      if (!mounted) {
        if (e?.mounted ?? false) e!.remove();
      } else {
        _tapGuide = e;
      }
    }));
  }

  void _onToolbarLayout() {
    if (!mounted) return;
    setState(() {});
    // 스티커 떼기·모든 메모 숨기기 등 메모 도구 설정이 바뀌면 한글·워드 스크롤 모드 WebView에도 즉시 반영
    if (_docVertical && _scrollMemos.isNotEmpty) {
      unawaited(_hwpController.setScrollMemos({for (final e in _scrollMemos.entries) e.key: _jsStrokes(e.value)}));
    }
  }

  /// 도구 모음 설정 (화면 가운데 창): 상단바·도구 모음 아이콘 배치, 진행바 숨기기, EPUB 글자 크기
  Future<void> _showViewerSettingsSheet() async {
    final Map<String, String> modeReasons = <String, String>{};
    final String scrollName = _tr('스크롤 모드', 'Scroll mode', '滚动模式', 'スクロールモード');
    if (_pageModeScroll && !_docVertical) modeReasons['memo'] = scrollName;
    if (_pageModeScroll && !_isPresentation && !_isSpreadsheet) {
      modeReasons['direction'] = scrollName;
      if (_isOfflineDocument) modeReasons['display'] = scrollName;
    }
    await showToolbarSettingsDialog(
      context,
      tr: _tr,
      items: _barItems(),
      modeReasons: modeReasons,
      progressHidden: _progressBarHidden,
      onProgressHidden: (val) {
        StorageService.setProgressBarHidden(val);
        setState(() => _progressBarHidden = val);
      },
      onReset: _resetViewerSettings,
      isOtherDefault: () => !_useVolumeTurn && _progressBarPosSetting == 'bottom' && _memoToolbarPos == 'bottom' && _toolbarPos == 'bottom' && !ScrollThumbBar.leftHanded.value,
    );
  }

  /// EPUB 전용 글자 크기 스크롤 휠 (도구 모음 막대 바로 위에 표시)
  void _toggleEpubFontSizeWheel() {
    if (_isOfflineDocument) return;
    setState(() => _epubFontSizeOpen = !_epubFontSizeOpen);
  }

  Widget _buildEpubFontSizeWheel(double bottomPadding) {
    const List<int> sizes = [12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32];
    final int initIdx = sizes.indexOf(_fontSize).clamp(0, sizes.length - 1);
    final Color sig = AppColors.of(context);
    double bottom = math.max<double>(bottomPadding + 16.0, 20.0) + 64.0;
    if (!_progressBarHidden && _progressBarPos == 'bottom') bottom += 44.0;
    if (_toolbarPos == 'top') bottom = math.max<double>(bottomPadding + 24.0, 28.0);
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () => setState(() => _epubFontSizeOpen = false),
          ),
        ),
        Positioned(
          left: 16.0 + _safeSides.left,
          right: 16.0 + _safeSides.right,
          bottom: bottom,
          child: Center(
            child: Material(
              color: Colors.black87,
              borderRadius: BorderRadius.circular(20),
              elevation: 8,
              clipBehavior: Clip.antiAlias,
              child: SizedBox(
                width: 96,
                height: 128,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    IgnorePointer(
                      child: Container(
                        width: 76,
                        height: 32,
                        decoration: BoxDecoration(
                          color: sig.withValues(alpha: 0.22),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: sig.withValues(alpha: 0.7), width: 1.2),
                        ),
                      ),
                    ),
                    ListWheelScrollView.useDelegate(
                      controller: FixedExtentScrollController(initialItem: initIdx),
                      itemExtent: 32,
                      diameterRatio: 1.4,
                      physics: const FixedExtentScrollPhysics(),
                      onSelectedItemChanged: (idx) {
                        final int pt = sizes[idx];
                        if (pt != _fontSize) _changeFontSize(pt - _fontSize);
                      },
                      childDelegate: ListWheelChildBuilderDelegate(
                        childCount: sizes.length,
                        builder: (ctx, idx) {
                          final int pt = sizes[idx];
                          final bool sel = pt == _fontSize;
                          return Center(
                            child: Text(
                              '${pt}pt',
                              style: TextStyle(
                                color: sel ? Colors.white : Colors.white54,
                                fontSize: sel ? 14.5 : 13,
                                fontWeight: sel ? FontWeight.w800 : FontWeight.w500,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  // EPUB: 지금 장의 처음/끝에 닿았는지, 첫/마지막 장인지
  bool _chAtStart = false, _chAtEnd = false, _chFirst = true, _chLast = false;

  /// 목차 열기: 책 화면을 그림으로 잠시 바꿔 두고 열어 움직임이 끊기지 않게
  Uint8List? _tocFreeze;
  // EPUB 스크롤 보기: [지금 위치, 장 전체 길이, 보이는 높이] (오른쪽 회색 막대)
  final ValueNotifier<List<double>> _epubScrollMetrics = ValueNotifier(const [0, 0, 0]);
  Future<void> _openToc() async {
    final bool docScroll = _pageModeScroll && _isOfflineDocument;
    if (!docScroll && _tocFreeze == null) {
      try {
        final bytes = await _pdfChannel.invokeMethod<Uint8List>('snapshotWebView', {
          'background': _isPaperTheme ? 0 : _getBgColor().toARGB32(), // 종이색: 질감이 그대로 보이게 투명
          'scale': 1.0,
        }).timeout(const Duration(milliseconds: 600));
        if (mounted && bytes != null && bytes.length > 512) {
          setState(() => _tocFreeze = bytes);
          await WidgetsBinding.instance.endOfFrame;
        }
      } catch (_) {}
    }
    if (!mounted) return;
    _scaffoldKey.currentState?.openDrawer();
  }

  /// 지금 가로 모드 2페이지로 보고 있는가
  bool get _bookmarkSpreadNow {
    final size = MediaQuery.sizeOf(context);
    return _spreadFor(size.width > size.height) && (!_isOfflineDocument || _docPageCount > 1);
  }

  /// 북마크 이름: 쪽 번호 ('12페이지', 2페이지 보기면 '12, 13페이지')
  String _bookmarkPageLabel(bool spread) {
    final int total = math.max(1, _docPageCount);
    final int page = (_docPage + 1).clamp(1, total).toInt();
    if (spread && page + 1 <= total) return '$page, ${page + 1}페이지';
    return '$page페이지';
  }

  /// 북마크 이름: 저장된 쪽 번호로 보여 줌
  String _bookmarkTitle(BookmarkItem bm) {
    final m = RegExp(r'^[a-z]+:(\d+)$').firstMatch(bm.position);
    if (m != null) {
      final int page = int.parse(m.group(1)!) + 1;
      return pagesLabel(page, bm.spread && (page + 1 <= _docPageCount || _docPageCount == 0) ? page + 1 : null, _tr);
    }
    return bm.label;
  }

  /// 북마크로 이동: 북마크할 때의 화면 회전·페이지 표시·페이지 모드로 돌려놓은 뒤 그 자리를 보여 줌
  Future<void> _openBookmark(BookmarkItem bm) async {
    setState(() => _initialCfi = bm.position);
    if (await restoreBookmarkView(bm,
        context: context,
        display: _pageDisplay,
        rotation: _rotationModeNow,
        scroll: _pageModeScroll,
        setDisplay: (d) async {
          await StorageService.setPageDisplay(d);
          _setPageDisplay(d);
        },
        setRotation: _applyRotation,
        setScroll: _setScrollModeTo)) {
      if (mounted) setState(() => _initialCfi = bm.position);
      await Future<void>.delayed(const Duration(milliseconds: 900));
      if (!mounted) return;
    }
    _readerDisplay(bm.position);
  }

  Future<void> _openBookmarkSheet() async {
    var bookmarks = await StorageService.getBookmarks(widget.filePath);
    if (mounted) {
      setState(() => _bookmarks = bookmarks);
    }
    final String? target = await _bookmarkTarget();
    if (!mounted) return;
    bool already = target != null && _isBookmarkedAt(target);

    // 북마크 목록: 페이지 모드 창처럼 가운데에 뜸. 더하거나 지우면 창 안만 다시 그림
    Future<void> reload(StateSetter set) async {
      final b = await StorageService.getBookmarks(widget.filePath);
      if (!mounted) return;
      setState(() => _bookmarks = b);
      set(() {
        bookmarks = b;
        already = target != null && _isBookmarkedAt(target);
      });
    }

    await showCenterPanel<void>(
      context,
      builder: (ctx, set) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            bookmarkSheetHeader(
              ctx,
              tr: _tr,
              already: already,
              canClear: bookmarks.isNotEmpty,
              addLabel: _tr('현재 페이지 북마크', 'Bookmark This Page', '添加当前页书签', '現在ページをブックマーク'),
              onClearAll: () async {
                if (!await confirmClearBookmarks(ctx, _tr)) return;
                await StorageService.clearBookmarks(widget.filePath);
                await reload(set);
              },
              onAdd: target == null ? null : () async {
                final now = DateTime.now();
                final bool spread = !_pageModeScroll && _bookmarkSpreadNow;
                await StorageService.addBookmark(
                  widget.filePath,
                  BookmarkItem(
                    id: now.millisecondsSinceEpoch.toString(),
                    label: _bookmarkPageLabel(spread),
                    position: target,
                    createdAt: '${now.month}/${now.day} ${now.hour}:${now.minute.toString().padLeft(2, '0')}',
                    spread: spread,
                    rotation: _rotationModeNow,
                    landscape: MediaQuery.sizeOf(context).width > MediaQuery.sizeOf(context).height,
                    display: _pageDisplay,
                    scroll: _pageModeScroll,
                    mode: bookmarkModeOf(scroll: _pageModeScroll, tap: _pageModeTap, slide: _useSwipeTurn),
                  ),
                );
                await reload(set);
              },
            ),
            // 목록 위 회색 선 없이, 북마크마다 둥근 카드 (휴지통의 파일처럼)
            if (bookmarks.isEmpty)
              Padding(
                padding: const EdgeInsets.all(24.0),
                child: Text(_tr('저장된 북마크가 없어요', 'No saved bookmarks', '暂无保存的书签', '保存されたブックマークはありません')),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(top: 2, bottom: 10),
                  itemCount: bookmarks.length,
                  itemBuilder: (_, idx) {
                    final bm = bookmarks[idx];
                    return bookmarkCard(ctx, ListTile(
                      leading: Icon(bm.spread ? Icons.menu_book : Icons.bookmark, color: Colors.amber),
                      title: Text(_bookmarkTitle(bm)),
                      subtitle: bookmarkSubtitle(ctx, bm, _tr),
                      trailing: IconButton(
                        icon: const TrashLidIcon(open: false),
                        onPressed: () async {
                          await StorageService.removeBookmark(widget.filePath, bm.id);
                          await reload(set);
                        },
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        _openBookmark(bm);
                      },
                    ));
                  },
                ),
              ),
          ],
        ),
    );
  }

  void _toggleControls() {
    setState(() {
      _showControls = !_showControls;
      if (!_showControls) _epubFontSizeOpen = false;
    });
  }

  // ── 파일 내 단어 검색 (한글·워드) ──
  bool _findOpen = false;

  // 파일 내 단어 찾기 (한글·워드): 스크롤 보기에서도 그 쪽으로 옮기고 쪽 그림 위에 형광펜
  String _findQuery = '';
  Future<int> _docFindSearch(String q) async {
    final n = await _hwpController.search(q);
    if (mounted) setState(() => _findQuery = n > 0 ? q : '');
    return n;
  }

  Future<void> _docFindGoto(int index) async {
    await _hwpController.showSearchResult(index);
  }

  void _closeFind() {
    if (_findQuery.isNotEmpty) setState(() => _findQuery = '');
    if (_isTxt) {
      _txtController.clearSearch();
    } else {
      unawaited(_hwpController.clearSearch());
    }
    setState(() => _findOpen = false);
  }

  // ── PPT 슬라이드 쇼: 가로 전체 화면, 검은 바탕, 화면을 누르거나 밀어서 넘김 ──
  bool _slideShow = false;
  bool _slideShowExitVisible = false;
  Timer? _slideShowExitTimer;
  double _slideShowDragDx = 0;

  String? _slideShowReturnCfi;

  Future<void> _startSlideShow() async {
    // 메모 편집 중이었으면 먼저 저장해 메모가 유실되지 않게 함
    if (_isMemoMode) {
      await _saveMemoSession();
    }
    _slideShowReturnCfi = _currentCfi;
    // 슬라이드 쇼는 항상 첫 슬라이드부터 시작한다
    final first = '$_documentPositionPrefix:0';
    setState(() {
      _slideShow = true;
      _showControls = false;
      _isMemoMode = false;
      _initialCfi = first;
    });
    _readerDisplay(first);
    _showSlideShowExit();
    try {
      await _pdfChannel.invokeMethod('setScreenOrientation', {'mode': 'landscape'});
    } catch (_) {}
  }

  Future<void> _endSlideShow() async {
    _slideShowExitTimer?.cancel();
    final String? returnCfi = _slideShowReturnCfi;
    _slideShowReturnCfi = null;
    setState(() {
      _slideShow = false;
      _slideShowExitVisible = false;
      _initialCfi = returnCfi ?? _currentCfi;
    });
    if (returnCfi != null && returnCfi.isNotEmpty && returnCfi != _currentCfi) {
      _readerDisplay(returnCfi);
    }
    final bool? want = StorageService.desiredLandscapeNotifier.value;
    try {
      await _pdfChannel.invokeMethod('setScreenOrientation', {
        'mode': want == null ? 'unspecified' : (want ? 'landscape' : 'portrait'),
      });
    } catch (_) {}

    // 슬라이드 쇼 종료 후 화면 방향·레이아웃이 안정되면 현재 슬라이드의 메모와 쪽 좌표를 다시 불러옴
    Future<void> restoreMemo() async {
      if (!mounted || _slideShow) return;
      final String key = _memoKeyFor(_memoBase);
      _currentPageLocationKey = key;
      final int seq = ++_memoLoadSeq;
      final strokes = await _getMemo(key);
      if (mounted && seq == _memoLoadSeq && !_slideShow) {
        setState(() => _memoStrokes = List<MemoStroke>.of(strokes));
      }
      if (_docVertical) {
        await _pushScrollMemos();
      } else {
        await _refreshPageFrames();
      }
    }

    unawaited(restoreMemo());
    Timer(const Duration(milliseconds: 280), () => unawaited(restoreMemo()));
    Timer(const Duration(milliseconds: 650), () => unawaited(restoreMemo()));
  }

  void _showSlideShowExit() {
    _slideShowExitTimer?.cancel();
    setState(() => _slideShowExitVisible = true);
    _slideShowExitTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _slideShowExitVisible = false);
    });
  }

  /// 슬라이드 쇼 화면 맨 위: 누르거나 밀어 넘기기, 위쪽을 누르면 끝내기 버튼
  Widget _buildSlideShowLayer() {
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, box) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) {
            if (d.localPosition.dy < box.maxHeight * 0.15) {
              _showSlideShowExit();
            } else if (d.localPosition.dx < box.maxWidth * 0.3) {
              _readerPrevious();
            } else {
              _readerNext();
            }
          },
          onHorizontalDragStart: (_) => _slideShowDragDx = 0,
          onHorizontalDragUpdate: (d) => _slideShowDragDx += d.delta.dx,
          onHorizontalDragEnd: (d) {
            final v = d.primaryVelocity ?? 0;
            if (_slideShowDragDx < -40 || v < -400) _readerNext();
            if (_slideShowDragDx > 40 || v > 400) _readerPrevious();
          },
          child: Align(
            alignment: Alignment.topRight,
            child: AnimatedOpacity(
              opacity: _slideShowExitVisible ? 1 : 0,
              duration: Anim.ms(200),
              child: IgnorePointer(
                ignoring: !_slideShowExitVisible,
                child: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Material(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(20),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(20),
                        onTap: _endSlideShow,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.close, color: Colors.white, size: 16),
                              const SizedBox(width: 6),
                              Text(_tr('슬라이드 쇼 끝내기', 'End Slide Show', '结束幻灯片放映', 'スライドショー終了'),
                                  style: const TextStyle(color: Colors.white, fontSize: 13)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Completer<void>? _relocateWaiter;

  // 본문 전체 영역과 WebView 영역 위치 (종이 질감·화면 그림 자리)
  final GlobalKey _epubBodyKey = GlobalKey();
  final GlobalKey _epubViewRectKey = GlobalKey();

  /// 넘길 수 있는지 (책처럼 넘기기): 마지막(첫) 쪽에서는 더 넘길 곳이 없음
  bool _canTurnSwipe(int dir) {
    if (_isOfflineDocument && _docPageCount > 0) {
      // 파워포인트는 마지막 슬라이드에도 애니메이션 단계가 남아 있을 수 있다 (남은 단계가 없으면 더 넘길 곳 없음)
      if (_isPresentation) {
        return dir > 0 ? _docPage < _docPageCount - 1 || _pptStepsLeft > 0 : _docPage > 0 || _posOrder(_currentCfi) % 100000 > 0;
      }
      // 두 쪽 보기는 두 쪽씩 넘어가므로, 다음 두 쪽의 첫 쪽이 있어야 넘길 수 있음
      final int step = _bookmarkSpreadNow ? 2 : 1;
      return dir > 0 ? _docPage + step <= _docPageCount - 1 : _docPage > 0;
    }
    if (!_isOfflineDocument) {
      // EPUB: 책의 마지막(첫) 화면에서는 더 넘길 곳이 없다
      return dir > 0 ? !_epubAtEnd : !_epubAtStart;
    }
    return true;
  }

  /// 쪽 위치 알림을 기다린다. 문서는 쪽 번호가 [until]을 만족할 때까지(다른 알림은 건너뜀).
  Future<bool> _vWaitRelocate(void Function() action, bool Function() until) async {
    final deadline = DateTime.now().add(const Duration(milliseconds: 1500));
    action();
    while (true) {
      if (_isOfflineDocument && until()) return true;
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) return _isOfflineDocument && until();
      final waiter = Completer<void>();
      _relocateWaiter = waiter;
      bool got = true;
      await waiter.future.timeout(left, onTimeout: () => got = false);
      if (identical(_relocateWaiter, waiter)) _relocateWaiter = null;
      if (!_isOfflineDocument) return got;
      if (!got) return until();
    }
  }

  Future<bool> _vTurnAndWait(int dir) {
    // 쪽 번호가 같아도 위치가 바뀌면 넘어간 것 (파워포인트 애니메이션 단계)
    final String? before = _currentCfi;
    final int beforePage = _docPage;
    return _vWaitRelocate(dir > 0 ? _readerNext : _readerPrevious, () => _docPage != beforePage || _currentCfi != before);
  }

  /// 문서 위치('docx:3', 'pptx:3:2' 등)를 앞뒤 비교용 숫자로 (쪽×100000 + 단계)
  int _posOrder(String? pos) {
    final m = RegExp(r'^[a-z]+:(\d+)(?::(\d+))?$').firstMatch(pos ?? '');
    if (m == null) return _docPage * 100000;
    return int.parse(m.group(1)!) * 100000 + int.parse(m.group(2) ?? '0');
  }

  // ── 종이처럼 말아 넘기기 (슬라이드) ──

  bool get _curlOn =>
      // PPT·엑셀은 책처럼 넘기지 않음. '애니메이션 멈추기'를 켜도 책처럼 넘기기는 그대로
      StorageService.pageCurl && _useSwipeTurn && !_pageModeScroll && !_isSpreadsheet && !_slideShow && !_isPresentation;

  /// 종이처럼 넘기기 설정이 바뀌면 EPUB 책 화면 스스로의 밀어 넘기기를 끄고/켬
  void _syncCurlSwipe() {
    if (_isOfflineDocument) return;
    try {
      _epubController.setSwipeEnabled(_useSwipeTurn && !_pageModeScroll && !_curlOn);
    } catch (_) {}
  }

  // 손가락이 닿을 때 미리 찍어 둔 화면 (밀고 뗐을 때 바로 말기 시작하게)
  Future<ui.Image?>? _curlPre;
  // 두 쪽 보기: 책처럼 넘기기 (손가락을 따라 모서리부터 말려 넘어감)
  late final BookCurlDrag _book = BookCurlDrag(
    vsync: this,
    capture: _captureForCurl,
    turn: (dir) {
      _hasTextSelection = false;
      return _vTurnAndWait(dir);
    },
    isRtl: () => _isMangaRtlMode,
    // 마지막(첫) 쪽에서는 넘기는 모습도 보이지 않음
    canTurn: _canTurnSwipe,
    paperOf: _curlPaper,
    // 넘긴 새 쪽이 늦게 그려지면(EPUB 장 바뀜·한글·워드) 다 그려진 뒤에 덮개를 걷음 → 검은·흰 화면이 비치지 않게
    waitForPage: () => true,
    beforeAfterCapture: _waitTurnedPageReady,
    // 새 쪽 그림을 찍어 붙이지 않고, 넘겨 둔 실제 화면이 다 그려지면 그대로 비쳐 보이게 (부드럽고 바로 보임)
    liveReady: _curlLiveReady,
    // 이전 쪽으로 되돌아올 때: 다음 쪽으로 넘어오며 떠나온 쪽 그림을 바로 씀 (글이 깜빡이지 않게)
    reverseFront: _takeBackShot,
  )..addListener(_onBookCurlChanged);

  // 지나온 쪽 그림들 (최근 10장, 한 장에 화면 한 장 크기 메모리). key = 그 쪽에서 다음 쪽으로 넘어가 도착한 쪽의 자리
  final List<({ui.Image image, String? key})> _backShots = [];
  int _navDir = 0; // 마지막 넘김 방향 (1 다음 쪽, -1 이전 쪽, 0 그 밖의 이동)
  String? _posKey; // 지금 쪽의 자리 (마지막으로 찍어 둔 그림 기준)

  /// 쪽이 바뀌기 직전: 다음 쪽으로 가면 지금 쪽 그림을 '되돌아올 때 쓸 그림'으로 보관, 이전 쪽으로 가면 다 쓴 것을 버림
  void _onPositionChanging() {
    final shot = _idleShot;
    final key = _idleShotKey ?? _posKey;
    if (_navDir > 0 && shot != null && _idleShotKey != null) {
      // 자리를 아직 못 적은 것(아주 빨리 넘김)은 버림
      _backShots.removeWhere((b) {
        if (b.key != null) return false;
        b.image.dispose();
        return true;
      });
      _backShots.add((image: shot, key: null));
      _idleShot = null; // 그림은 보관함으로 넘김
      while (_backShots.length > 10) {
        _backShots.removeAt(0).image.dispose();
      }
    } else if (_navDir < 0) {
      if (_backShots.isNotEmpty && key != null && _backShots.last.key == key) _backShots.removeLast().image.dispose();
    } else {
      _dropBackShots();
    }
    _navDir = 0;
    _dropIdleShot();
  }

  void _setIdleShot(ui.Image img, String key, List<Rect>? frames) {
    _idleShot?.dispose();
    _idleShot = img;
    _idleShotKey = key;
    _idleFrames = frames;
    _posKey = key;
    // 방금 다음 쪽으로 넘어와 자리를 못 적은 그림: 이 쪽이 도착한 쪽
    if (_backShots.isNotEmpty && _backShots.last.key == null) {
      final b = _backShots.removeLast();
      _backShots.add((image: b.image, key: key));
    }
  }

  ui.Image? _takeBackShot() {
    if (_backShots.isEmpty) return null;
    final last = _backShots.last;
    if (last.key == null || last.key != _curlShotKey()) return null;
    return last.image.clone();
  }

  void _dropBackShots() {
    for (final b in _backShots) {
      b.image.dispose();
    }
    _backShots.clear();
  }

  /// 넘겨 둔 실제 화면이 다 그려질 때까지 기다림
  Future<void> _curlLiveReady() async {
    if (_isTxt) {
      await SchedulerBinding.instance.endOfFrame;
      return;
    }
    if (_isOfflineDocument) {
      await _waitTurnedPageReady();
    } else {
      await SchedulerBinding.instance.endOfFrame;
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    // 책 화면이 지금 쪽을 실제로 그릴 준비가 될 때까지 (아직 그려지지 않은 흰 빈 곳이 비치지 않게)
    try {
      await _pdfChannel.invokeMethod('webVisualReady').timeout(const Duration(milliseconds: 900));
    } catch (_) {}
    await SchedulerBinding.instance.endOfFrame;
  }

  // ── 손가락을 대자마자 넘기기 시작하도록: 가만히 읽는 동안 지금 쪽을 미리 찍어 둠 ──
  ui.Image? _idleShot;
  String? _idleShotKey;
  List<Rect>? _idleFrames;
  Timer? _idleShotTimer;
  bool _bookWasBusy = false;

  String _curlShotKey() {
    if (!mounted) return '';
    final size = MediaQuery.sizeOf(context);
    return '${_currentCfi ?? ''}|$_docPage|${size.width.round()}x${size.height.round()}|${_getBgColor().toARGB32()}|$_bookmarkSpreadNow|$_lastReadyPage|$_isCurrentPageBookmarked|${_memoStrokes.length}|$_currentPageLocationKey';
  }

  void _dropIdleShot() {
    _idleShotTimer?.cancel();
    _idleShot?.dispose();
    _idleShot = null;
    _idleShotKey = null;
    _idleFrames = null;
  }

  /// 문서가 확대를 직접 그리는 파일 (한글·워드 쪽 넘김 보기. PPT는 슬라이드가 그림이라 제외)
  bool get _docLiveZoom => _isOfflineDocument && !_isTxt && !_isSpreadsheet && !_isPresentation && !_pageModeScroll && !_docVertical;

  static bool _sameMatrix(Matrix4 a, Matrix4 b) {
    for (int i = 0; i < 16; i++) {
      if ((a.storage[i] - b.storage[i]).abs() > 0.01) return false;
    }
    return true;
  }

  bool get _docViewNone => _sameMatrix(_docShownView.value, Matrix4.identity());

  /// 확대·이동이 바뀔 때마다 문서에 그 배율·자리를 알려 직접 그리게 함 (한 번에 하나씩, 밀린 것은 마지막 것만)
  void _onZoomMatrixChanged() {
    if (!_docLiveZoom) return;
    final Matrix4 m = _epubZoomController.value.clone();
    if (_viewSending) {
      _viewPending = m;
      return;
    }
    _sendDocView(m);
  }

  Future<void> _sendDocView(Matrix4 m) async {
    _viewSending = true;
    final double s = m.getMaxScaleOnAxis();
    final t = m.getTranslation();
    final Matrix4 shown = s < 1.001 ? Matrix4.identity() : m;
    try {
      // 이동 값은 문서 단위(CSS px)로: 태블릿은 앱 화면이 크게 보이므로 × _uiScale
      await _hwpController.setView(s < 1.001 ? 1 : s, s < 1.001 ? 0 : t.x * _uiScale, s < 1.001 ? 0 : t.y * _uiScale);
    } catch (_) {}
    _viewSending = false;
    if (!mounted) return;
    _docShownView.value = shown;
    final Matrix4? next = _viewPending;
    _viewPending = null;
    if (next != null && !_sameMatrix(next, m)) _sendDocView(next);
  }

  void _scheduleIdleShot() {
    _dropIdleShot();
    // 책처럼 넘기기용 (스냅샷 끄기 설정, 편집 모드 중이거나 방금 종료한 직후에는 찍지 않음)
    if (StorageService.pageSnapshotOff.value || !_curlOn || _isTxt || _isHwpEditMode || _inHwpEditCooldown) return;
    _idleShotTimer = Timer(const Duration(milliseconds: 380), () async {
      if (!mounted || !_curlOn || _book.busy || _isHwpEditMode || _inHwpEditCooldown) return;
      if (_epubZoomScale > 1.03 || !_docViewNone) return; // 확대해 둔 동안은 찍지 않음
      if (_isOfflineDocument && _lastReadyPage != _docPage) return; // 다 그려지면 다시 불림
      final key = _curlShotKey();
      final img = await _captureForCurl(screen: true);
      List<Rect>? frames;
      if (_isOfflineDocument) {
        frames = await _hwpController.pageFrames().timeout(const Duration(milliseconds: 300), onTimeout: () => const <Rect>[]);
      }
      if (!mounted || _book.busy || key != _curlShotKey() || img == null) {
        img?.dispose();
        return;
      }
      _setIdleShot(img, key, (frames == null || frames.isEmpty) ? null : frames);
    });
  }

  void _onBookCurlChanged() {
    final bool busy = _book.busy;
    if (_bookWasBusy && !busy) {
      _scheduleIdleShot(); // 다 넘어간 뒤 새 쪽을 찍어 둠
    }
    _bookWasBusy = busy;
  }

  /// 한글·워드: 넘긴 쪽의 그림까지 다 그려졌다는 알림(pageReady)을 기다림
  Future<void> _waitTurnedPageReady() async {
    if (!_isOfflineDocument || _isTxt) return;
    final end = DateTime.now().add(const Duration(milliseconds: 1500));
    while (mounted && _lastReadyPage != _docPage && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
  }

  /// 넘어가는 쪽(종이)의 자리: 워드·한글·PPT는 화면에 놓인 쪽 네모 (빈 여백은 넘어가지 않음).
  /// EPUB·TXT는 화면 전체가 종이
  Future<BookPaper?> _curlPaper(bool spread, bool fromRight, Size size) async {
    if (!_isOfflineDocument || _isTxt) return null;
    final cached = (_idleFrames != null && _idleShotKey == _curlShotKey()) ? _idleFrames! : null;
    final frames = cached ?? await _hwpController.pageFrames().timeout(const Duration(milliseconds: 300), onTimeout: () => const <Rect>[]);
    if (frames.isEmpty) return null;
    Rect px(Rect f) => Rect.fromLTWH(f.left * size.width, f.top * size.height, f.width * size.width, f.height * size.height);
    final pages = frames.map(px).toList();
    if (!spread) {
      final r = pages.first;
      return BookPaper(r, fromRight ? r.left : r.right);
    }
    // 두 쪽 보기: 책등은 두 쪽 사이 (한 쪽만 남은 마지막이면 그 쪽의 안쪽 가장자리)
    final double spine = pages.length >= 2
        ? (pages[0].right + pages[1].left) / 2
        : (pages[0].center.dx < size.width / 2 ? pages[0].right + 4 : pages[0].left - 4);
    final cand = pages.where((r) => fromRight ? r.center.dx > spine : r.center.dx < spine);
    if (cand.isEmpty) return null;
    return BookPaper(cand.first, spine);
  }


  // ── 글 고르기 ──
  final FloatingSelectionBar _pageBar = FloatingSelectionBar();

  // 워드·한글: 휴대폰 기본 글 선택은 여러 겹으로 놓인 글(한글은 SVG)에서 엉뚱한 곳부터 잡히고 튀어서,
  // 화면의 낱말 자리를 받아 앱이 직접 고름 (0.45초 누르면 낱말, 그대로 끌면 범위, 손잡이로 고침)
  final PageTextSelection _docSel = PageTextSelection();
  final GlobalKey _docSelKey = GlobalKey();
  Timer? _docPressTimer;
  bool _docPressSelecting = false;
  bool _docHandleDragging = false;
  Timer? _docCopyAutoScrollTimer;
  Timer? _docCopyScrollHideTimer;
  bool _docCopyScrolling = false;
  bool _docCopyRefreshing = false;
  bool _docCopyDragStart = false;
  Offset? _docCopyDragGlobal;
  bool _docScrollLocked = false;
  Offset? _docPendingExtend;

  void _syncDocScrollLock() {
    // 하이라이트가 있어도 스크롤 모드는 자유롭게 동작하고, 손잡이를 잡고 끌 때만 임시 잠금
    final bool lock = _docHandleDragging;
    if (lock == _docScrollLocked) return;
    _docScrollLocked = lock;
    _hwpController.setScrollLocked(lock);
    if (mounted) setState(() {});
  }

  void _stopDocCopyAutoScroll() {
    _docCopyAutoScrollTimer?.cancel();
    _docCopyAutoScrollTimer = null;
    _docCopyDragGlobal = null;
  }

  /// 스크롤 보기 문서: 고른 글 바탕을 문서 화면 안(쪽 칸)에 그림 — 앱 위에 그리면 스크롤할 때 한 박자 늦게 따라와 글과 어긋났음
  bool get _docCopyMarksInPage => _docVertical && _docSel.active && _docSel.anchored;
  bool _docCopyMarksSent = false;
  bool _docCopyMarksQueued = false;
  String _docCopyMarksLast = '';
  void _scheduleDocCopyMarks() {
    if (_docCopyMarksQueued) return;
    _docCopyMarksQueued = true;
    // 손잡이를 끄는 동안 한 장면에 한 번만 보냄
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _docCopyMarksQueued = false;
      if (!mounted) return;
      if (_docCopyMarksInPage) {
        // 스크롤만 했을 때는 쪽 안 자리가 그대로라 다시 보내지 않음
        final marks = _docSel.highlightNorm;
        final key = marks.map((m) => m.join(',')).join(';');
        if (key == _docCopyMarksLast) return;
        _docCopyMarksLast = key;
        _docCopyMarksSent = true;
        _hwpController.setCopyMarks(marks);
      } else if (_docCopyMarksSent) {
        _docCopyMarksSent = false;
        _docCopyMarksLast = '';
        _hwpController.setCopyMarks(const []);
      }
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// 움직이는 동안(스크롤·확대·축소)은 손잡이·막대를 잠시 숨김 (손잡이를 끄는 중이면 그대로)
  void _markDocCopyScrolling() {
    if (_docHandleDragging) return;
    if (!_docCopyScrolling && mounted) setState(() => _docCopyScrolling = true);
    _docCopyScrollHideTimer?.cancel();
    _docCopyScrollHideTimer = Timer(const Duration(milliseconds: 180), () {
      if (mounted && _docCopyScrolling) setState(() => _docCopyScrolling = false);
    });
  }

  /// 문서 화면이 알려 준 낱말들 → 층 기준 낱말 상자 (스크롤 보기면 쪽 번호·쪽 안 자리도)
  List<SelLine> _docWordsFrom(List<Map<String, Object?>> raw, Size s) {
    double v(Object? x) => (x as num?)?.toDouble() ?? 0;
    return [
      for (final b in raw)
        SelLine(
          '${b['t'] ?? ''}',
          Rect.fromLTWH(v(b['x']) * s.width, v(b['y']) * s.height, v(b['w']) * s.width, v(b['h']) * s.height),
          page: b['p'] is num ? (b['p'] as num).toInt() : -1,
          norm: b['p'] is num ? Rect.fromLTWH(v(b['px']), v(b['py']), v(b['pw']), v(b['ph'])) : null,
        ),
    ];
  }

  /// 낱말 상자들에서 그 쪽들의 지금 자리를 거꾸로 셈 (낱말의 화면 자리 ÷ 쪽 안 자리)
  static Map<int, Rect> _docSlotsFromWords(List<SelLine> words) {
    final out = <int, Rect>{};
    for (final w in words) {
      final n = w.norm;
      if (n == null || w.page < 0 || out.containsKey(w.page) || n.width <= 0 || n.height <= 0) continue;
      final double sw = w.rect.width / n.width, sh = w.rect.height / n.height;
      out[w.page] = Rect.fromLTWH(w.rect.left - n.left * sw, w.rect.top - n.top * sh, sw, sh);
    }
    return out;
  }

  void _onDocCopyHandleUpdate(bool start, Offset globalPos) {
    _docCopyDragStart = start;
    _docCopyDragGlobal = globalPos;
    if (!_docVertical) return;
    final h = MediaQuery.sizeOf(context).height;
    final bool nearBot = globalPos.dy > h - 84;
    final bool nearTop = globalPos.dy < 84;
    if (!nearBot && !nearTop) {
      _docCopyAutoScrollTimer?.cancel();
      _docCopyAutoScrollTimer = null;
      return;
    }
    _docCopyAutoScrollTimer ??= Timer.periodic(const Duration(milliseconds: 32), (_) async {
      final gp = _docCopyDragGlobal;
      if (!mounted || !_docHandleDragging || gp == null || !_docVertical) {
        _stopDocCopyAutoScroll();
        return;
      }
      final vh = MediaQuery.sizeOf(context).height;
      double dy = 0;
      if (gp.dy > vh - 84) {
        dy = ((gp.dy - (vh - 84)) / 60 * 14).clamp(5.0, 18.0);
      } else if (gp.dy < 84) {
        dy = -(((84 - gp.dy) / 60 * 14).clamp(5.0, 18.0));
      }
      if (dy == 0) return;
      await _hwpController.scrollByPx(dy);
      if (!mounted || !_docHandleDragging) return;
      final box = _docSelKey.currentContext?.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        if (!_docCopyRefreshing) {
          _docCopyRefreshing = true;
          try {
            final raw = await _hwpController.visibleTextBoxes();
            if (mounted && _docSel.active && raw.isNotEmpty) {
              final words = _docWordsFrom(raw, box.size);
              _docSel.mergeVisibleLines(PageTextSelection.linesFromWords(words));
              // 굴린 뒤의 쪽 자리로 모든 줄을 다시 놓음 (손잡이를 새 자리에 맞추기 전에)
              final slots = _docSlotsFromWords(words);
              if (slots.isNotEmpty) _docSel.reproject(slots);
            }
          } catch (_) {} finally {
            _docCopyRefreshing = false;
          }
        }
        if (mounted && _docHandleDragging) {
          _docSel.moveHandle(_docCopyDragStart, box.globalToLocal(gp) - const Offset(0, 28));
        }
      }
    });
  }
  bool _docDownOnControls = false;

  bool get _docSelectable => _isOfflineDocument && !_isTxt && !_isSpreadsheet && !(_isPresentation && _slideShow);

  Offset? _docLocal(Offset global) {
    final box = _docSelKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    return box.globalToLocal(global);
  }

  // 길게 누르기는 넘기기·스와이프 상태와 따로 셈 (그쪽 상태가 남아 있어도 글 고르기가 막히지 않게)
  Offset? _docPressAt;
  bool _docPressMoved = false;

  void _docSelDown(PointerDownEvent e) {
    _docPressTimer?.cancel();
    _docPressSelecting = false;
    _docPendingExtend = null;
    _docPressMoved = false;
    _docPressAt = e.position;
    if (!_docSelectable || _isMemoMode || _isHwpEditMode) return;
    final local = _docLocal(e.position);
    _docDownOnControls = local != null && _docSel.hitsControls(local);
    if (_docDownOnControls) return;
    final Offset at = e.position;
    _docPressTimer = Timer(const Duration(milliseconds: 450), () {
      if (!mounted || _docPressAt == null || _docPressMoved || _swipeActivePointers != 1 || _book.tracking) return;
      setState(() => _docPressSelecting = true);
      _syncDocScrollLock();
      _startDocSelect(at);
    });
  }

  Future<void> _startDocSelect(Offset global, {bool retry = true}) async {
    final box = _docSelKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final size = box.size;
    final raw = await _hwpController.visibleTextBoxes();
    if (!mounted) return;
    _docSel.lines = PageTextSelection.linesFromWords(_docWordsFrom(raw, size));
    // 사진으로 된 PPT 슬라이드: 글 상자가 없으면 슬라이드 그림의 글자를 읽어 그 자리에 겹쳐 고르게 함
    if (_docSel.lines.isEmpty && _isPresentation) {
      _docSel.lines = await _slideOcrLines(size);
      if (!mounted) return;
    }
    final local = box.globalToLocal(global);
    if (_docSel.selectWordAt(local)) {
      HapticFeedback.selectionClick();
      final pending = _docPendingExtend;
      if (pending != null) {
        _docPendingExtend = null;
        _docSel.extendTo(pending);
      }
      return;
    }
    // 글 자리를 아직 못 받았으면 한 번 더 받아 봄
    if (retry) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      if (mounted) return _startDocSelect(global, retry: false);
    }
    if (mounted) setState(() => _docPressSelecting = false);
    _syncDocScrollLock();
  }

  /// 사진으로 된 PPT 슬라이드의 글자를 읽어 화면 자리의 줄로 (같은 슬라이드는 한 번만 읽음)
  final Map<int, List<Map<String, Object?>>> _slideOcrCache = {};
  Future<List<SelLine>> _slideOcrLines(Size size) async {
    final int index = _docPage;
    final slide = await _hwpController.slideRect(index);
    if (slide == null) return const [];
    List<Map<String, Object?>>? cached = _slideOcrCache[index];
    if (cached == null) {
      List<Map<String, Object?>> found = const [];
      final b64 = await _hwpController.slideImage(index, width: 1400);
      if (b64 != null) {
        final tmpDir = Directory('${(await getTemporaryDirectory()).path}/ppt_copy_ocr');
        await tmpDir.create(recursive: true);
        final img = File('${tmpDir.path}/slide_$index.jpg');
        try {
          await img.writeAsBytes(base64Decode(b64), flush: true);
          final raw = await _pdfChannel.invokeMethod<List<Object?>>('ocrLines', {'path': img.path}) ?? const [];
          found = [for (final e in raw) if (e is Map && '${e['t'] ?? ''}'.trim().isNotEmpty && e['x'] is num && e['w'] is num) e.cast<String, Object?>()];
        } catch (_) {
        } finally {
          try {
            await img.delete();
          } catch (_) {}
        }
      }
      _slideOcrCache[index] = found;
      cached = found;
    }
    final ls = cached;
    final Rect r = Rect.fromLTWH(slide.left * size.width, slide.top * size.height, slide.width * size.width, slide.height * size.height);
    double v(Map<String, Object?> e, String k) => (e[k] as num?)?.toDouble() ?? 0;
    return [
      for (final e in ls)
        SelLine('${e['t']}'.trim(), Rect.fromLTWH(r.left + v(e, 'x') * r.width, r.top + v(e, 'y') * r.height, v(e, 'w') * r.width, v(e, 'h') * r.height)),
    ];
  }

  /// 길게 누르면 단어 하나만 선택하고, 영역 확장은 양쪽 손잡이로만 처리 (하이라이트 중에도 스크롤 허용)
  bool _docSelMove(PointerMoveEvent e) {
    final pressAt = _docPressAt;
    if (pressAt != null && (e.position - pressAt).distance > 12) {
      _docPressMoved = true;
      _docPressTimer?.cancel();
    }
    return _docHandleDragging;
  }

  void _docHighlight(List<Rect> rects) {
    final box = _docSelKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final s = box.size;
    _hwpController.highlightBoxes([for (final r in rects) Rect.fromLTWH(r.left / s.width, r.top / s.height, r.width / s.width, r.height / s.height)]);
  }

  /// EPUB [모두 선택]: 지금 보이는 쪽의 글 전체를 골라 [복사 | 공유] 막대를 띄움
  Future<void> _epubSelectAllPage() async {
    _clearEpubSelection();
    String text = '';
    try {
      text = (await _epubController.extractCurrentPageText()).text?.trim() ?? '';
    } catch (_) {}
    if (!mounted || text.isEmpty) return;
    final size = MediaQuery.sizeOf(context);
    _pageBar.show(
      context,
      Offset(size.width / 2, size.height * 0.3),
      tr: _tr,
      onCopy: () {
        _pageBar.hide();
        copyText(context, text, _tr);
      },
      onShare: () {
        _pageBar.hide();
        shareText(text);
      },
    );
  }

  /// 손가락이 가로로 끌리기 시작하면 책처럼 손가락을 따라 넘김
  void _bookTrackMove(PointerMoveEvent e) {
    if (_book.tracking) {
      _book.update(e.position);
      return;
    }
    final start = _swipeStartPos, t0 = _swipeStartTime;
    if (start == null || t0 == null || _book.busy || _docSel.active || _docPressSelecting || WordSelectionLayer.locked) return;
    if (!_curlOn || _swipeMultiTouch || _swipeActivePointers != 1) return;
    if (_epubZoomScale > 1.03 || _hasTextSelection || _docSel.active || _docPressSelecting || WordSelectionLayer.locked) return;
    if (_isMemoMode && (_isStylusEvent(e) || _allowFingerDrawing)) return;
    final Offset d = e.position - start;
    // 옆으로 움직이기 시작하면 그때 지금 화면을 찍어 둠 (그냥 누르기만 할 때는 찍지 않아 배터리·버벅임 절약)
    if (_curlPre == null && d.dx.abs() >= 5 && d.dx.abs() > d.dy.abs()) _curlPrecapture();
    if (d.dx.abs() < 16 || d.dx.abs() < d.dy.abs() * 1.2) return;
    if (DateTime.now().difference(t0).inMilliseconds > 400) return; // 길게 눌러 끄는 건 글 선택
    final pre = _curlPre;
    _curlPre = null;
    _book.begin(start, e.position, pre, spread: _bookmarkSpreadNow);
  }

  /// 화면에 다른 것(메뉴·안내·고른 글 막대 등)이 덮여 있지 않아 보이는 그대로 찍어도 됨
  bool get _screenCleanForShot =>
      mounted &&
      !_showControls &&
      !_isHwpEditMode &&
      !_inHwpEditCooldown &&
      !(_tapGuide?.mounted ?? false) &&
      !_bgMenuOpen &&
      !_book.busy &&
      !_docSel.active &&
      !_hasTextSelection &&
      _activeStrokePoints.isEmpty &&
      !_findOpen &&
      // 알림(저장 등)이 떠 있으면 화면 그대로 찍으면 알림까지 쪽 그림에 남아 넘길 때마다 보임
      !appToastVisible &&
      _epubZoomScale <= 1.03;

  /// 문서 화면 자리에 보이는 그대로를 GPU로 복사 (책 화면을 다시 그리지 않아 화면이 멈추지 않음)
  Future<ui.Image?> _screenShot() async {
    if (_isTxt || !_screenCleanForShot) return null;
    try {
      // 편안한 모드의 덮개 색은 걷어내고 받음 (넘기는 그림 위에 덮개가 또 덮여 색이 진해지지 않게)
      final r = await _pdfChannel.invokeMethod<Map>('pixelCopyRaw', {'untint': ComfortTint.untint}).timeout(const Duration(milliseconds: 800));
      if (r == null || !mounted) return null;
      final int w = (r['w'] as num).toInt(), h = (r['h'] as num).toInt();
      final Uint8List px = r['px'] as Uint8List;
      if (w <= 0 || h <= 0 || px.length < w * h * 4) return null;
      final done = Completer<ui.Image>();
      ui.decodeImageFromPixels(px, w, h, ui.PixelFormat.rgba8888, done.complete);
      final img = await done.future.timeout(const Duration(milliseconds: 1000));
      // 이 기기에서 화면 복사가 안 되면 검은 그림이 나옴 → 예전 방법으로
      if (await BookCurlDrag.looksBlank(img)) {
        img.dispose();
        return null;
      }
      return img;
    } catch (_) {
      return null;
    }
  }

  /// [screen]: 넘기기 막이 아직 덮이지 않았을 때(손가락을 대기 전·가만히 읽는 중) 보이는 그대로 복사해도 됨
  Future<ui.Image?> _captureForCurl({bool screen = false}) async {
    if (screen) {
      final shot = await _screenShot();
      if (shot != null) return shot;
    }
    // 아래 방법들은 문서 화면만 찍혀 그 위에 그린 메모·책갈피가 빠짐 → 같은 자리에 그려 넣음
    final ui.Image? img = await _captureBookOnly();
    return img == null ? null : _withPageMarks(img);
  }

  Future<ui.Image?> _captureBookOnly() async {
    // 워드·한글·EPUB: 문서 화면의 화소를 압축 없이 그대로 받음 (빠르고, 종이 질감 위의 투명한 곳도 살아 있음)
    if (!_isTxt) {
      final raw = await _rawWebViewShot();
      if (raw != null) {
        if (_isOfflineDocument || !await BookCurlDrag.looksBlank(raw)) return raw;
        raw.dispose(); // EPUB은 네이티브 그리기로 빈 그림이 나올 때가 있어 아래 방법으로
      }
    }
    if (!_isOfflineDocument) {
      // EPUB: 책 화면(WebView)이 직접 찍은 그림
      try {
        final bytes = await _epubController.takeScreenshot().timeout(const Duration(milliseconds: 900));
        if (bytes != null && bytes.isNotEmpty && mounted) {
          final codec = await ui.instantiateImageCodec(bytes, targetWidth: (MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context)).round());
          return (await codec.getNextFrame()).image;
        }
      } catch (_) {}
    }
    return _snapshotScreenFallback();
  }

  /// 책 화면 그림에 지금 쪽의 메모와 책갈피를 화면과 같은 자리에 그려 넣음
  /// (넘기는 종이에 메모가 찍혔다 안 찍혔다 하지 않게: 쪽을 막 넘겼으면 그 쪽 메모를 다 불러올 때까지 잠깐 기다림)
  Future<ui.Image> _withPageMarks(ui.Image img) async {
    try {
      await _memoLoading?.timeout(const Duration(milliseconds: 350));
    } catch (_) {}
    if (!mounted) return img;
    final stageBox = _book.layerKey.currentContext?.findRenderObject() as RenderBox?;
    if (stageBox == null || !stageBox.hasSize || stageBox.size.isEmpty) return img;
    final Size stage = stageBox.size;
    final List<MemoStroke> strokes = (_docVertical || _isHwpEditMode) ? const [] : _memoStrokes;
    final bool ribbon = !_pageModeScroll && _isCurrentPageBookmarked && _epubZoomScale <= 1.03;
    if (strokes.isEmpty && !ribbon) return img;
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    canvas.drawImage(img, Offset.zero, Paint());
    canvas.scale(img.width / stage.width, img.height / stage.height);
    if (strokes.isNotEmpty) {
      _MemoPainter(strokes: strokes, currentPoints: const [], map: _memoMap(stage)).paint(canvas, stage);
    }
    if (ribbon) {
      final Rect page = _ribbonPage(stage);
      paintBookmarkRibbon(canvas, Offset(page.left + math.min(18.0, page.width * 0.05), page.top));
    }
    final ui.Image out = await rec.endRecording().toImage(img.width, img.height);
    img.dispose();
    return out;
  }

  /// 마지막 방법: 지금 화면 그림 (TXT는 화면 그림, 그 밖은 책 화면을 직접 그림으로)
  Future<ui.Image?> _snapshotScreenFallback() async {
    try {
      if (_isTxt) {
        final boundary = _txtCaptureKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
        if (boundary == null) return null;
        return await boundary.toImage(pixelRatio: MediaQuery.devicePixelRatioOf(context));
      }
      final bytes = await _pdfChannel.invokeMethod<Uint8List>(
        'snapshotWebView',
        {'background': _isPaperTheme ? 0 : _getBgColor().toARGB32(), 'scale': 1.0},
      );
      if (bytes == null) return null;
      final codec = await ui.instantiateImageCodec(bytes);
      return (await codec.getNextFrame()).image;
    } catch (_) {
      return null;
    }
  }


  Future<ui.Image?> _rawWebViewShot() async {
    try {
      final r = await _pdfChannel
          .invokeMethod<Map>('snapshotWebViewRaw', {'background': _isPaperTheme ? 0 : _getBgColor().toARGB32()})
          .timeout(const Duration(milliseconds: 1500));
      if (r == null) return null;
      final int w = (r['w'] as num).toInt(), h = (r['h'] as num).toInt();
      final Uint8List px = r['px'] as Uint8List;
      if (w <= 0 || h <= 0 || px.length < w * h * 4) return null;
      final done = Completer<ui.Image>();
      ui.decodeImageFromPixels(px, w, h, ui.PixelFormat.rgba8888, done.complete);
      return await done.future.timeout(const Duration(milliseconds: 1500));
    } catch (_) {
      return null;
    }
  }

  /// 손가락이 닿으면 미리 지금 화면을 찍어 둠 (종이처럼 넘기기가 켜져 있을 때만)
  void _curlPrecapture() {
    if (!_curlOn || _book.busy) return;
    final old = _curlPre;
    final shot = _idleShot;
    // 미리 찍어 둔 지금 쪽이 있으면 바로 씀 (찍는 동안 기다리지 않음)
    final key = _curlShotKey();
    _curlPre = (shot != null && _idleShotKey == key)
        ? Future<ui.Image?>.value(shot.clone())
        : _captureForCurl(screen: true).then((img) {
            // 새로 찍은 지금 쪽도 보관 (되돌아올 때 쓸 그림의 자리를 적는 데도 씀)
            if (img != null && mounted && key == _curlShotKey()) _setIdleShot(img.clone(), key, null);
            return img;
          });
    old?.then((i) => i?.dispose());
  }

  /// 손가락으로 끌지 않고 빠르게 밀었을 때: 한 번에 책처럼 넘김
  void _curlTurn(double dx) {
    final pre = _curlPre;
    _curlPre = null;
    if (_book.busy || !mounted) {
      pre?.then((i) => i?.dispose());
      return;
    }
    final size = MediaQuery.sizeOf(context);
    _book.autoTurn(dx, pre, Offset(dx < 0 ? size.width * 0.9 : size.width * 0.1, size.height * 0.8), spread: _bookmarkSpreadNow);
  }

  /// 본문 + 책처럼 넘기기 막 + (워드·한글) 글 고르기 막
  // EPUB 메모 자리 이름: 쪽 첫 CFI (없으면 진행률)
  String _computeLocationKey(String? cfi, double prog) {
    if (cfi != null && cfi.trim().isNotEmpty) {
      return cfi.trim();
    }
    return 'prog_${(prog * 1000).round()}';
  }

  /// 메모를 쪽에 붙이는 문서 (워드·한글·PPT 넘겨 보기)
  bool get _memoPageAnchored => _isOfflineDocument && !_isTxt && !_isSpreadsheet && !_pageModeScroll;

  /// 메모 보기 이름. 문서(넘겨 보기)는 'view:쪽|2p|r' — 실제 저장은 쪽마다 ('pg:쪽')라 한 쪽·두 쪽 보기,
  /// 가로·세로 어디서 보든 같은 메모가 글자 위 같은 자리에 보임 (삼성 노트처럼).
  /// EPUB·TXT는 쪽 위치 + 두 쪽 보기('|2p') + (글이 다시 흐르므로) 가로 화면('|L')
  String _memoKeyFor(String base) {
    if (!mounted) return base;
    final size = MediaQuery.sizeOf(context);
    if (_memoPageAnchored) {
      final m = RegExp(r':(\d+)$').firstMatch(base);
      if (m != null) {
        final bool spread = _bookmarkSpreadNow;
        return 'view:${m.group(1)}${spread ? '|2p' : ''}${spread && _isMangaRtlMode ? '|r' : ''}';
      }
    }
    String k = base;
    if (!_pageModeScroll && _bookmarkSpreadNow) k += '|2p';
    if ((_isEpub || _isTxt) && size.width > size.height) k += '|L';
    return k;
  }

  static final RegExp _viewKeyRe = RegExp(r'^view:(\d+)(\|2p)?(\|r)?$');

  /// 'view:…' 보기에 보이는 쪽들 (화면 왼쪽부터)과 그 크기
  (List<int>, List<Size>)? _viewPagesOf(String key) {
    final m = _viewKeyRe.firstMatch(key);
    if (m == null) return null;
    final int p = int.parse(m.group(1)!);
    final List<int> pages = [p, if (m.group(2) != null && (_docPageCount <= 0 || p + 1 < _docPageCount)) p + 1];
    final List<int> order = m.group(3) != null ? pages.reversed.toList() : pages;
    Size sizeOf(int i) {
      final s = _docPageSizes;
      final Size z = (s != null && i >= 0 && i < s.length) ? s[i] : Size.zero;
      return (z.width > 0 && z.height > 0) ? z : const Size(1, 1.414);
    }

    return (order, [for (final i in order) sizeOf(i)]);
  }

  /// 메모 읽기: 문서 보기는 보이는 쪽들의 메모를 모아 보기 좌표로
  Future<List<MemoStroke>> _getMemo(String key) async {
    final v = _viewPagesOf(key);
    if (v == null) return StorageService.getLocationStrokes(widget.filePath, key);
    final (pages, sizes) = v;
    final double sumW = sizes.fold(0.0, (a, z) => a + z.width), maxH = sizes.map((z) => z.height).reduce(math.max);
    final out = <MemoStroke>[];
    double o = 0;
    for (int i = 0; i < pages.length; i++) {
      final double w = sizes[i].width, h = sizes[i].height;
      for (final s in await StorageService.getLocationStrokes(widget.filePath, 'pg:${pages[i]}')) {
        out.add(s.copyWith(
          dxList: [for (final x in s.dxList) (o + x * w) / sumW],
          dyList: [for (final y in s.dyList) y * h / maxH],
          strokeWidth: s.strokeWidth < 0.5 ? s.strokeWidth * w / sumW : s.strokeWidth,
        ));
      }
      o += w;
    }
    return out;
  }

  /// 메모 저장: 문서 보기는 획마다 시작한 쪽에 그 쪽 좌표로 나눠 저장
  Future<void> _saveMemo(String key, List<MemoStroke> strokes) async {
    final v = _viewPagesOf(key);
    if (v == null) { if (_isMemoMode) return Future.value(); return StorageService.saveLocationStrokes(widget.filePath, key, strokes); }
    final (pages, sizes) = v;
    final double sumW = sizes.fold(0.0, (a, z) => a + z.width), maxH = sizes.map((z) => z.height).reduce(math.max);
    final List<List<MemoStroke>> per = [for (final _ in pages) <MemoStroke>[]];
    for (final s in strokes) {
      if (s.dxList.isEmpty) continue;
      final double vx = s.dxList.first * sumW;
      int i = 0;
      double o = 0;
      for (; i < pages.length - 1; i++) {
        if (vx < o + sizes[i].width) break;
        o += sizes[i].width;
      }
      final double w = sizes[i].width, h = sizes[i].height;
      per[i].add(s.copyWith(
        dxList: [for (final x in s.dxList) (x * sumW - o) / w],
        dyList: [for (final y in s.dyList) y * maxH / h],
        strokeWidth: s.strokeWidth < 0.5 ? s.strokeWidth * sumW / w : s.strokeWidth,
      ));
    }
    for (int i = 0; i < pages.length; i++) {
      if (!_isMemoMode) await StorageService.saveLocationStrokes(widget.filePath, 'pg:${pages[i]}', per[i]);
    }
  }

  /// 보기 방식·화면 방향이 바뀌면 그 보기의 메모로 바꿔 보여 줌. 화면 크기가 바뀌면 쪽 네모도 다시 받음
  void _queueMemoSync() {
    if (_memoSyncQueued) return;
    _memoSyncQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _memoSyncQueued = false;
      if (!mounted) return;
      _syncScrollMarks();
      final Size size = MediaQuery.sizeOf(context);
      if (_framesForSize != size && _memoPageAnchored) {
        _framesForSize = size;
        _framesTimer?.cancel();
        _framesTimer = Timer(const Duration(milliseconds: 300), _refreshPageFrames);
      }
      final String k = _memoKeyFor(_memoBase);
      if (k == _currentPageLocationKey) return;
      _currentPageLocationKey = k;
      final int seq = ++_memoLoadSeq;
      setState(() {
        _memoStrokes = [];
        _activeStrokePoints.clear();
      });
      _getMemo(k).then((strokes) {
        if (mounted && seq == _memoLoadSeq && k == _currentPageLocationKey) setState(() => _memoStrokes = strokes);
      });
    });
  }

  /// 문서 화면의 쪽 자리를 다시 받음 (쪽이 다 그려졌을 때·화면 크기가 바뀐 뒤)
  Future<void> _refreshPageFrames() async {
    if (!_isOfflineDocument || _isTxt || _isSpreadsheet) return;
    // 쪽 자리는 확대하지 않은 화면에서만 잼 (확대 중 값은 메모·책갈피 자리를 틀리게 함)
    if (_epubZoomScale > 1.03 || !_docViewNone) return;
    final int seq = ++_framesSeq;
    final f = await _hwpController.pageSlots().timeout(const Duration(milliseconds: 500), onTimeout: () => const <DocPageSlot>[]);
    if (!mounted || seq != _framesSeq || f.isEmpty) return;
    final stageBox = _book.layerKey.currentContext?.findRenderObject() as RenderBox?;
    setState(() {
      _pageSlots = f;
      _fracsStage = stageBox != null && stageBox.hasSize ? stageBox.size : null;
    });
  }

  /// 책 화면 크기 [stage]에서의 쪽 자리들 (px, 화면 왼쪽부터, 실제 쪽만): (보이는 자리, 쪽 전체 자리).
  /// 화면을 돌려 크기가 바뀌었으면 문서가 다시 재 주기를 기다리지 않고 문서와 같은 규칙
  /// (여백 줄이기 네모가 화면에 꽉 차게, 가운데, 쪽 사이 8/3)으로 바로 계산 → 메모·책갈피가 늦게 따라오지 않음
  (List<Rect>, List<Rect>)? _layoutFor(Size stage) {
    final f = _pageSlots, old = _fracsStage;
    if (f == null || f.isEmpty || old == null || old.isEmpty) return null;
    Rect px(Rect r, Size z) => Rect.fromLTWH(r.left * z.width, r.top * z.height, r.width * z.width, r.height * z.height);
    final List<int> order = List<int>.generate(f.length, (i) => i)..sort((a, b) => f[a].frame.left.compareTo(f[b].frame.left));
    final frames = <Rect>[], pages = <Rect>[];
    if ((old.width - stage.width).abs() < 0.5 && (old.height - stage.height).abs() < 0.5) {
      for (final i in order) {
        if (!f[i].real) continue;
        frames.add(px(f[i].frame, stage));
        pages.add(px(f[i].page, stage));
      }
      return frames.isEmpty ? null : (frames, pages);
    }
    const double gap = 8 / 3;
    final int n = f.length;
    final List<double> w = [for (final e in f) e.page.width * old.width], h = [for (final e in f) e.page.height * old.height];
    final List<double> bw = [for (int i = 0; i < n; i++) f[i].box.width * w[i]], bh = [for (int i = 0; i < n; i++) f[i].box.height * h[i]];
    final double sumBw = bw.fold(0.0, (a, b) => a + b), maxBh = bh.reduce(math.max);
    if (sumBw <= 0 || maxBh <= 0) return null;
    final bool trimming = f.any((e) => e.box.width < 0.999 || e.box.height < 0.999);
    final double pad = trimming ? 0.96 : 1;
    final double availW = stage.width - gap * (n - 1), availH = stage.height;
    final double k = math.max(0.0001, math.min(availW * pad / sumBw, availH * pad / maxBh));
    double clamp(double v, double lo) => math.min(0, math.max(lo, v));
    final List<double> slotW = [for (int i = 0; i < n; i++) math.min(w[i] * k, availW * bw[i] / sumBw)];
    double x = (stage.width - (slotW.fold(0.0, (a, b) => a + b) + gap * (n - 1))) / 2;
    for (final i in order) {
      final double sw = slotW[i], sh = math.min(h[i] * k, availH);
      final double tx = clamp((sw - bw[i] * k) / 2 - f[i].box.left * w[i] * k, sw - w[i] * k);
      final double ty = clamp((sh - bh[i] * k) / 2 - f[i].box.top * h[i] * k, sh - h[i] * k);
      final double top = (stage.height - sh) / 2;
      if (f[i].real) {
        frames.add(Rect.fromLTWH(x, top, sw, sh));
        pages.add(Rect.fromLTWH(x + tx, top + ty, w[i] * k, h[i] * k));
      }
      x += sw + gap;
    }
    return frames.isEmpty ? null : (frames, pages);
  }

  /// 메모 좌표 자리 (책 화면 안 좌표): 문서는 보이는 쪽들 (쪽 전체 크기 기준), 그 밖은 책 화면 전체.
  /// 확대·이동한 만큼 함께 옮김 (삼성 노트처럼 메모가 쪽에 붙어 같이 커지고 움직임)
  _MemoMap _memoMap(Size stage) {
    // 한글·워드·PPT는 문서가 실제로 그려 보여 주는 확대를 따라 (글과 메모가 같은 순간에 움직이게)
    final Matrix4 m = _docLiveZoom ? _docShownView.value : _epubZoomController.value;
    final bool moved = (m.getMaxScaleOnAxis() - 1).abs() >= 0.001 || m.getTranslation().length2 >= 0.01;
    final l = _memoPageAnchored ? _layoutFor(stage) : null;
    if (l != null && l.$2.every((r) => r.width > 4 && r.height > 4)) {
      return _MemoMap(l.$2, l.$1, transform: moved ? m : null);
    }
    return _MemoMap.rect(Offset.zero & stage, transform: moved ? m : null);
  }

  /// [_memoMap]을 메모 그리는 층(화면 전체) 좌표로
  _MemoMap _memoMapInLayer(Size layerSize) {
    final stageBox = _book.layerKey.currentContext?.findRenderObject() as RenderBox?;
    final layerBox = _memoLayerKey.currentContext?.findRenderObject() as RenderBox?;
    if (stageBox == null || layerBox == null || !stageBox.attached || !layerBox.attached || !stageBox.hasSize || !layerBox.hasSize) {
      return _MemoMap.rect(Offset.zero & layerSize);
    }
    return _memoMap(stageBox.size).shifted(layerBox.globalToLocal(stageBox.localToGlobal(Offset.zero)));
  }

  /// 책갈피를 다는 쪽 (책 화면 안 좌표): 문서는 왼쪽 쪽의 보이는 자리, 그 밖은 책 화면
  Rect _ribbonPage(Size stage) {
    final l = (_isOfflineDocument && !_isTxt && !_pageModeScroll) ? _layoutFor(stage) : null;
    if (l != null) return l.$1.first; // 화면 왼쪽 쪽 (우→좌 읽기여도)
    return Offset.zero & stage;
  }

  Widget _curlStage(Widget content) {
    _queueMemoSync();
    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: [
        content,
        // 저장된 메모: 넘기는 종이 밑 (넘길 때 함께 넘어가고, 새 쪽 메모는 드러나는 만큼만 보임).
        // 한글·워드 스크롤 보기는 문서가 쪽 위에 직접 그림 (쪽과 함께 스크롤)
        if (_memoStrokes.isNotEmpty && !_docVertical && !_slideShow && !_isHwpEditMode && !_memoLayoutPending)
          Positioned.fill(
            child: IgnorePointer(
              child: LayoutBuilder(
                builder: (context, box) => AnimatedBuilder(
                  animation: Listenable.merge([_epubZoomController, _docShownView]), // 확대·이동하면 메모도 함께
                  builder: (context, _) => CustomPaint(
                    size: Size.infinite,
                    painter: _MemoPainter(
                      strokes: _memoStrokes,
                      currentPoints: const [],
                      map: _memoMap(box.biggest),
                    ),
                  ),
                ),
              ),
            ),
          ),
        // 북마크한 쪽: 쪽 왼쪽 위에 책갈피 (두 쪽 보기는 왼쪽 쪽에만)
        if (!_pageModeScroll && _isCurrentPageBookmarked && _epubZoomScale <= 1.03)
          Positioned.fill(
            child: IgnorePointer(
              child: LayoutBuilder(builder: (context, box) {
                final Rect page = _ribbonPage(box.biggest);
                return Stack(clipBehavior: Clip.none, children: [
                  // 쪽 테두리 안쪽 (테두리 위로 넘어가지 않게)
                  Positioned(left: page.left + math.min(18.0, page.width * 0.05), top: page.top, child: const BookmarkRibbon()),
                ]);
              }),
            ),
          ),
        Positioned.fill(
          child: BookCurlLayer(
            drag: _book,
            // 넘어가는 종이 뒷면·빈 곳 색: 지금 보는 배경색 (세피아면 세피아. 앱이 다크여도 검게 보이지 않게)
            // 한글·워드·TXT는 쪽 밖 바탕(간격 색)과 같게: 새 쪽이 오기 전 빈 곳이 하얗게 번쩍이지 않게
            paper: _isOfflineDocument ? kViewerGapColor : _getBgColor(),
            texture: _isPaperTheme ? BookCurlLayer.paperTexture(() => mounted ? setState(() {}) : null) : null,
            // 한 쪽 보기 종이 뒷면: 파일 안 테마를 따름 (라이트 = 흰 종이, 다크 = 검은 종이, 세피아 = 종이 질감)
            backside: _epubBgTheme == 'dark' ? _getBgColor() : (_isPaperTheme ? null : Colors.white),
            textureKey: _epubBodyKey,
            keepOverlay: _curlOn && !_isTxt,
          ),
        ),
        // 워드·한글: 길게 눌러 고른 글 — 바탕·손잡이·[복사 | 모두 선택 | 공유 | 형광펜] 막대
        if (_docSelectable)
          Positioned.fill(
            child: AnimatedBuilder(
              animation: _epubZoomController,
              builder: (context, child) {
                if (_docVertical) return child!;
                return Transform(
                  transform: _epubZoomController.value,
                  child: child,
                );
              },
              child: SizedBox.expand(
                key: _docSelKey,
                child: PageTextSelectLayer(
                sel: _docSel,
                tr: _tr,
                onHighlight: _docHighlight,
                paintRects: () => !_docCopyMarksInPage,
                hideHandles: _docCopyScrolling && !_docHandleDragging,
                onHandleDragStart: () {
                  _docCopyScrollHideTimer?.cancel();
                  if (_docCopyScrolling && mounted) setState(() => _docCopyScrolling = false);
                  _docHandleDragging = true;
                  _syncDocScrollLock();
                },
                onHandleDragUpdate: _onDocCopyHandleUpdate,
                onHandleDragEnd: () {
                  _stopDocCopyAutoScroll();
                  _docHandleDragging = false;
                  _syncDocScrollLock();
                },
              ),
              ),
            ),
          ),
      ],
    );
  }

  // ── 스와이프 페이지 넘김 보강 ──
  // WebView(epub.js)의 스와이프 인식은 (1) 빠른 튕김은 위쪽 확대 제스처에 빼앗기고,
  // (2) 손가락이 세로로 50px 이상 흔들리면 무시된다. 이 두 경우만 Flutter가 직접 넘겨
  // 한 번의 스와이프에 한 페이지만 넘어가도록 한다.
  int _swipeActivePointers = 0;
  bool _swipeMultiTouch = false;
  bool _swipeHandledByDrag = false;
  bool _swipeScaleStarted = false;
  Offset? _swipeStartPos;
  DateTime? _swipeStartTime;
  DateTime? _swipeFirstMoveTime;
  double _flickDx = 0.0;
  bool _hasTextSelection = false;

  bool get _swipeFlutterOwned =>
      !_isSpreadsheet && _useSwipeTurn && _epubZoomScale <= 1.03;

  bool _isStylusEvent(PointerEvent e) =>
      e.kind == PointerDeviceKind.stylus || e.kind == PointerDeviceKind.invertedStylus;

  void _swipeTrackDown(PointerDownEvent e) {
    if (_isSpreadsheet || _editBlockSwipe) return;
    if (_isMemoMode && _isStylusEvent(e)) return;
    _swipeActivePointers++;
    if (_swipeActivePointers == 1) {
      _docSelDown(e);
      // 지난 손동작에서 찍어 두고 쓰지 않은 그림은 버림 (새 그림은 손가락이 옆으로 움직이기 시작할 때 찍음)
      final stale = _curlPre;
      _curlPre = null;
      stale?.then((i) => i?.dispose());
      _swipeMultiTouch = false;
      _swipeHandledByDrag = false;
      _swipeScaleStarted = false;
      _swipeStartPos = e.position;
      _swipeStartTime = DateTime.now();
      _swipeFirstMoveTime = null;
    } else {
      _swipeMultiTouch = true;
      if (_docSel.active) {
        if (!_docCopyScrolling && mounted) setState(() => _docCopyScrolling = true);
        _docCopyScrollHideTimer?.cancel();
        _docCopyScrollHideTimer = Timer(const Duration(milliseconds: 220), () {
          if (mounted && _docCopyScrolling) setState(() => _docCopyScrolling = false);
        });
      }
      _docPressTimer?.cancel();
      if (_book.tracking) _book.end(cancel: true); // 두 손가락: 넘기기 취소
    }
  }

  void _swipeTrackMove(PointerMoveEvent e) {
    if (_editBlockSwipe) return;
    if (_docSelMove(e)) return; // 글 고르는 중: 넘기지 않음
    _bookTrackMove(e);
    final start = _swipeStartPos;
    if (start == null || _swipeFirstMoveTime != null) return;
    if ((e.position - start).distance > 12.0) {
      _swipeFirstMoveTime = DateTime.now();
    }
  }

  void _swipeTrackUp(PointerEvent e, {bool cancelled = false}) {
    if (_docHandleDragging || _docCopyAutoScrollTimer != null) {
      _stopDocCopyAutoScroll();
      _docHandleDragging = false;
      _syncDocScrollLock();
    }
    if (_isSpreadsheet) return;
    if (_isMemoMode && _isStylusEvent(e)) return;
    if (_swipeActivePointers > 0) _swipeActivePointers--;
    if (_editBlockSwipe) {
      if (_swipeActivePointers == 0) {
        _swipeStartPos = null;
        _swipeStartTime = null;
      }
      return;
    }
    if (_swipeActivePointers > 0) return;

    final start = _swipeStartPos;
    final startTime = _swipeStartTime;
    _swipeStartPos = null;
    _swipeStartTime = null;
    _docPressTimer?.cancel();
    _docPressAt = null;
    if (_docPressSelecting || _docDownOnControls) {
      // 길게 눌러 고른 뒤 손을 뗌 / 손잡이를 놓음: 넘기지 않음
      if (mounted) {
        setState(() {
          _docPressSelecting = false;
          _docDownOnControls = false;
        });
      } else {
        _docPressSelecting = false;
        _docDownOnControls = false;
      }
      _syncDocScrollLock();
      return;
    }
    if (_book.tracking) {
      // 책처럼 넘기는 중: 손을 뗀 곳에 따라 넘기거나 되돌림
      _book.end(cancel: cancelled || _swipeMultiTouch);
      return;
    }
    if (cancelled || start == null || startTime == null) return;
    if (_swipeMultiTouch || _swipeHandledByDrag) return;
    if (_epubZoomScale > 1.03 || _hasTextSelection || _docSel.active || _docPressSelecting || WordSelectionLayer.locked) return;

    // 길게 누른 뒤 끄는 동작(문장 선택 등)은 스와이프로 보지 않음
    final int holdMs = (_swipeFirstMoveTime ?? DateTime.now()).difference(startTime).inMilliseconds;
    if (holdMs > 400) return;

    final Offset d = e.position - start;
    final double adx = d.dx.abs();
    final double ady = d.dy.abs();

    if (!_useSwipeTurn) return;
    final bool isSwipe = adx >= 40.0 && adx > ady * 1.2;
    if (!isSwipe) return;

    if (_isOfflineDocument) {
      // TXT·워드·한글 화면은 스스로 스와이프를 처리하지 않으므로 항상 여기서 넘긴다
      _turnBySwipeDirection(d.dx);
      return;
    }
    if (_curlOn) {
      // 종이처럼 넘기기: EPUB도 책 화면 스스로 넘기지 않고 여기서 말아 넘김
      _turnBySwipeDirection(d.dx);
      return;
    }
    if (_swipeScaleStarted) {
      // 확대 제스처가 터치를 가져가 WebView가 못 받은 스와이프
      _turnBySwipeDirection(d.dx);
      return;
    }
    // WebView가 받은 스와이프: epub.js 기준(가로 50px 초과 & 세로 흔들림 50px 미만)을 통과하면
    // epub.js가 넘기므로 건드리지 않고, 기준에 걸려 무시되는 경우만 대신 넘긴다. 경계값 근처는 중복 방지를 위해 보류.
    final bool jsWouldTurn = adx > 55.0 && ady < 45.0;
    final bool nearJsBoundary = (adx > 45.0 && adx <= 55.0) || (ady >= 45.0 && ady < 55.0 && adx > 55.0);
    if (!jsWouldTurn && !nearJsBoundary) {
      _turnBySwipeDirection(d.dx);
    }
  }

  /// EPUB에서 길게 눌러 고른 글의 선택 표시를 지움
  void _clearEpubSelection() {
    _hasTextSelection = false;
    _selectedText = '';
    _pageBar.hide();
    try {
      if (!_isOfflineDocument) _epubController.clearSelection();
    } catch (_) {}
  }

  // 왼쪽으로 밀면 다음, 오른쪽으로 밀면 이전. 읽기 방향이 우→좌(세로쓰기 책·만화)면 반대로
  void _turnBySwipeDirection(double dx) {
    _hasTextSelection = false;
    setState(() => _activeStrokePoints.clear());
    if (_curlOn) {
      _curlTurn(dx);
      return;
    }
    if ((dx < 0) != _isMangaRtlMode) {
      _readerNext();
    } else {
      _readerPrevious();
    }
  }

  void _onFlickStart(DragStartDetails details) {
    if (_editBlockSwipe || _docSel.active || _docPressSelecting || WordSelectionLayer.locked) return;
    _swipeHandledByDrag = true;
    _flickDx = 0.0;
  }

  void _onFlickUpdate(DragUpdateDetails details) {
    if (_editBlockSwipe || _docSel.active || _docPressSelecting || WordSelectionLayer.locked) return;
    _flickDx += details.primaryDelta ?? details.delta.dx;
  }

  void _onFlickEnd(DragEndDetails details) {
    if (_editBlockSwipe || _swipeMultiTouch || _hasTextSelection || _docSel.active || _docPressSelecting || WordSelectionLayer.locked) return;
    final double vx = details.velocity.pixelsPerSecond.dx;
    if (vx.abs() >= 300.0) {
      _turnBySwipeDirection(vx);
    } else if (_flickDx.abs() >= 30.0) {
      _turnBySwipeDirection(_flickDx);
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_hwpSubPanel != null) setState(() => _hwpSubPanel = null);
    if (_isMemoMode &&
        (event.kind == PointerDeviceKind.stylus ||
            event.kind == PointerDeviceKind.invertedStylus)) {
      if (!_isStylusDown) {
        setState(() => _isStylusDown = true);
      }
      return;
    }
    // 이미 다른 손가락이 닿아 있으면(두 손가락) 그 동작은 탭이 아님
    if (_pointerDownPosition != null && _pointerDownTime != null && _tapPointers > 0) {
      _swipeMultiTouch = true;
    }
    _tapPointers++;
    _pointerDownPosition = event.position;
    _pointerDownTime = DateTime.now();
  }
  int _tapPointers = 0;

  void _handlePointerUp(PointerUpEvent event, Size screenSize) {
    if (_tapPointers > 0) _tapPointers--;
    // 두 손가락 중 하나를 먼저 뗀 경우: 나머지를 뗄 때까지 기다림 (탭으로 처리하지 않음)
    if (_tapPointers > 0) return;
    if (_isStylusDown &&
        (event.kind == PointerDeviceKind.stylus ||
            event.kind == PointerDeviceKind.invertedStylus)) {
      setState(() => _isStylusDown = false);
      return;
    }
    if (_pointerDownPosition == null || _pointerDownTime == null) return;
    if (_isMemoMode &&
        (event.kind == PointerDeviceKind.stylus ||
            event.kind == PointerDeviceKind.invertedStylus)) {
      return;
    }
    final distance = (event.position - _pointerDownPosition!).distance;
    final duration = DateTime.now().difference(_pointerDownTime!).inMilliseconds;

    // 그림 위에서 글을 골라 둔 상태: 탭은 메뉴를 열지 않고 고른 글만 지움 (복사 버튼은 먼저 처리됨)
    // 워드·한글에서 글을 골라 둔 상태 / 모두 선택 막대: 탭은 메뉴를 열지 않고 고른 것만 지움
    if (_docSel.active || _pageBar.shown) {
      final local = _docLocal(event.position);
      if (distance < 24.0 && duration < 380 && !(local != null && _docSel.hitsControls(local))) {
        _docSel.clear();
        _pageBar.hide();
        _docPressSelecting = false;
        _docDownOnControls = false;
        _syncDocScrollLock();
      }
      _pointerDownPosition = null;
      _pointerDownTime = null;
      return;
    }
    if (WordSelectionLayer.active.value) {
      if (distance < 24.0 && duration < 380 && !WordSelectionLayer.containsGlobal(event.position)) {
        WordSelectionLayer.clearAll();
      }
      _pointerDownPosition = null;
      _pointerDownTime = null;
      return;
    }
    // 두 손가락(확대·축소)을 쓴 동작은 탭으로 보지 않음
    final bool multiTouch = _swipeMultiTouch || _tapPointers > 0;
    // 엑셀: 길게 눌러 골라 둔 칸이 있으면 이번 누름은 그 표시만 지움 (메뉴는 그대로)
    if (_isSpreadsheet && _hwpController.cellSelected && distance < 24.0 && duration < 380 && !multiTouch) {
      _hwpController.cellSelected = false;
      _pointerDownPosition = null;
      _pointerDownTime = null;
      return;
    }
    if (distance < 24.0 && duration < 380 && !multiTouch) {
      if (_hasTextSelection && !_isOfflineDocument) {
        // EPUB 선택 상태에서는 epubView.js가 손잡이·빈 곳 탭을 구분해 해제하므로 Flutter가 성급히 지우지 않음
      } else {
        _tapOrDoubleTap(event.position);
      }
    }
    _pointerDownPosition = null;
    _pointerDownTime = null;
  }

  // 확대·축소한 화면을 빠르게 두 번 누르면 원래 크기로 (확대·축소돼 있을 때만 한 번 누름을 잠깐 기다려 봄)
  // 스크롤 보기도 모두: EPUB·TXT·한글·워드(문서가 직접 확대·축소)
  DateTime? _lastTapAt;
  Offset _lastTapPos = Offset.zero;
  bool? _controlsBeforeTap;
  bool get _anyZoomed => _epubZoomScale > 1.03 || _scrollCtrl.zoomed || (_docVertical && (_hwpController.scrollZoom - 1).abs() > 0.01);

  Orientation? _zoomOrientation;

  /// 확대한 채로 화면을 돌리면 원래 크기로 돌려놓고 돌림
  void _resetZoomOnRotate(BuildContext context) {
    final Orientation o = MediaQuery.orientationOf(context);
    final Orientation? prev = _zoomOrientation;
    _zoomOrientation = o;
    if (prev == null || prev == o || !_anyZoomed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _resetAnyZoom();
    });
  }

  void _resetAnyZoom() {
    if (_epubZoomScale > 1.0001) {
      _epubZoomController.value = Matrix4.identity();
      setState(() => _epubZoomScale = 1.0);
    }
    _scrollCtrl.resetZoom();
    if (_docVertical && (_hwpController.scrollZoom - 1).abs() > 0.01) _hwpController.resetScrollZoom();
  }

  void _tapOrDoubleTap(Offset pos) {
    final now = DateTime.now();
    if (_anyZoomed && _lastTapAt != null && now.difference(_lastTapAt!).inMilliseconds < 260 && (pos - _lastTapPos).distance < 60) {
      _lastTapAt = null;
      if (_controlsBeforeTap != null && _showControls != _controlsBeforeTap) {
        setState(() => _showControls = _controlsBeforeTap!);
      }
      _controlsBeforeTap = null;
      HapticFeedback.selectionClick();
      _resetAnyZoom();
      return;
    }
    if (_anyZoomed) {
      _lastTapAt = now;
      _lastTapPos = pos;
      _controlsBeforeTap = _showControls;
    } else {
      _lastTapAt = null;
      _controlsBeforeTap = null;
    }
    // 핀치 줌 인/아웃 상태에서도 한 번 탭하면 기다리지 않고 메뉴가 즉시 열림
    _onReaderTap(pos);
  }

  /// 화면을 한 번 눌렀을 때: 탭 모드면 위쪽은 메뉴, 아래 왼쪽·오른쪽은 이전·다음 쪽
  /// (메뉴가 떠 있거나 필기 중이면 메뉴만 닫음. '이전'·'다음' 칸은 읽기 방향과 상관없이 그대로)
  void _onReaderTap(Offset global) {
    if (_isHwpEditMode) return;
    if (!_pageModeTap || _showControls || _isMemoMode || _slideShow) {
      _toggleControls();
      return;
    }
    switch (tapZoneAt(uiScaledPosition(context, global), MediaQuery.sizeOf(context))) {
      case TapZone.menu:
        _toggleControls();
      case TapZone.left:
        _tapTurn(-1);
      case TapZone.right:
        _tapTurn(1);
      case TapZone.none:
        break; // 탭 영역에서 '없음'으로 둔 칸
    }
  }

  void _tapTurn(int dir) {
    if (_pageModeScroll) {
      // 스크롤 모드: 원래 순서대로 한 화면씩 (TXT는 쪽 목록, 한글·워드·EPUB은 문서 화면이 직접 굴림)
      if (_docScrollActive) {
        _scrollCtrl.scrollByScreen(dir);
      } else if (dir > 0) {
        _readerNext();
      } else {
        _readerPrevious();
      }
      return;
    }
    final int effDir = _isMangaRtlMode ? -dir : dir;
    if (effDir > 0) {
      _turnNext();
    } else {
      _turnPrev();
    }
  }

  Color _getBgColor() {
    if (_epubBgTheme == 'dark') return const Color(0xFF1E1E1E);
    if (_epubBgTheme == 'sepia') return const Color(0xFFFBF0D9);
    return const Color(0xFFFFFFFF);
  }

  Color _getFgColor() {
    if (_epubBgTheme == 'dark') return const Color(0xFFD4D4D4);
    if (_epubBgTheme == 'sepia') return const Color(0xFF3B2F2F);
    return const Color(0xFF000000);
  }

  EpubTheme _buildTheme() {
    // 종이색: 화면 뒤에 종이 질감 그림을 깔고 책 바탕은 투명하게
    final String cssBg = _epubBgTheme == 'dark'
        ? '#1E1E1E'
        : (_epubBgTheme == 'sepia' ? 'transparent' : '#FFFFFF');
    final String cssFg = _epubBgTheme == 'dark'
        ? '#D4D4D4'
        : (_epubBgTheme == 'sepia' ? '#3B2F2F' : '#000000');

    return EpubTheme.custom(
      backgroundDecoration: _isPaperTheme ? null : BoxDecoration(color: _getBgColor()),
      foregroundColor: _getFgColor(),
      customCss: {
        // 책 자체 CSS가 html에 여백을 주면 쪽(단) 경계가 어긋나 글이 두 쪽에 걸쳐 보인다 → 여백 제거
        'html': {
          'padding': '0 !important',
          'margin': '0 !important',
        },
        ':root, html, body': {
          'color-scheme': _epubBgTheme == 'dark' ? 'dark !important' : 'light !important',
          'background': '$cssBg !important',
          'background-color': '$cssBg !important',
          'color': '$cssFg !important',
        },
        'p, div, section, article, span, main, h1, h2, h3, h4, h5, h6, li, td, th, blockquote': {
          'background-color': 'transparent !important',
          'color': '$cssFg !important',
          'word-break': 'keep-all',
          // 글자를 크게 해서 한 단어(띄어쓰기 없는 긴 글)가 쪽 너비보다 길어지면 그때만 줄을 바꿈 (옆 쪽으로 넘치지 않게)
          'overflow-wrap': 'break-word',
          'line-height': '1.75',
          'text-align': 'justify',
        },
        // 책 화면 위 여백: 기본 20 → 8 (첫 줄이 위쪽에서 바로 시작하게)
        'html body': {
          'padding-top': '8px !important',
        },
        'pre, code': {
          'white-space': 'pre-wrap !important',
          'overflow-wrap': 'anywhere',
        },
        'img, svg, video, table': {
          'max-width': '100% !important',
        },
        // 고른 글 바탕: 한글·워드·PDF와 같은 파란색
        '::selection': {
          'background': 'rgba(26, 115, 232, 0.30)',
        },
        // 사용자가 고른 EPUB 글꼴 (앱 저장소의 글꼴 파일을 같은 주소에서 읽음)
        if (_epubFont != null) ...{
          '@font-face': {
            'font-family': "'FReaderEpubFont'",
            'src': "url('https://appassets.androidplatform.net/userfonts/${_epubFont!.file}')",
          },
          'body, p, div, section, article, span, main, h1, h2, h3, h4, h5, h6, li, td, th, blockquote, a, em, strong, b, i': {
            'font-family': "'FReaderEpubFont' !important",
          },
        },
      },
    );
  }

  /// 파일 안 '편안한 모드': 화면 전체(상단바·목차 포함) 위에 앱의 편안한 모드와 같은 따뜻한 색
  /// 앱도 편안한 모드면 앱 덮개가 그대로 덮고 있으므로 따로 덮지 않음 (두 번 덮이면 진해짐)
  Widget _withDocComfort(Widget child) {
    if (!_docComfort || ComfortTint.on) return child;
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        const Positioned.fill(child: IgnorePointer(child: ColoredBox(color: ComfortTint.color))),
      ],
    );
  }

  /// 배경 색상 고르기: 화면 회전 창과 동일한 카드형 창으로 라이트·다크·편안함(·EPUB 세피아) 선택
  Future<void> _pickBgTheme(BuildContext btnCtx) async {
    setState(() => _bgMenuOpen = true);
    final picked = await showBgThemeDialog(
      context,
      current: _docComfort ? 'comfort' : _epubBgTheme,
      allowSepia: _isEpub,
      tr: _tr,
    );
    if (mounted) setState(() => _bgMenuOpen = false);
    if (picked == null || !mounted) return;
    // 편안한 모드: 라이트 화면 위에 앱의 편안한 모드와 같은 따뜻한 색을 덮음
    final bool comfort = picked == 'comfort';
    if (comfort != _docComfort) {
      await StorageService.setDocComfort(comfort);
      ComfortTint.filePref = comfort;
      ComfortTint.setFile(this, comfort);
      setState(() => _docComfort = comfort);
    }
    final String mode = comfort ? 'white' : picked;
    if (mode != _epubBgTheme) await _setEpubThemeMode(mode);
  }

  /// 배경 색상 메뉴가 열려 있는 동안 (아이콘 움직임)
  bool _bgMenuOpen = false;

  Future<void> _setEpubThemeMode(String mode) async {
    await StorageService.setEpubBgTheme(mode);
    setState(() {
      _initialCfi = _currentCfi;
      _epubBgTheme = mode;
    });
    try {
      if (!_isOfflineDocument) _epubController.updateTheme(theme: _buildTheme());
    } catch (_) {}
  }

  void _changeFontSize(int delta) {
    setState(() => _fontSize = (_fontSize + delta).clamp(12, 32).toInt());
    if (!_isOfflineDocument) _epubController.setFontSize(fontSize: _fontSize.toDouble());
  }

  /// 뷰어 표시에서 페이지 번호를 누르고 숫자를 입력하면 해당 페이지로 이동 (설정에서 페이지 번호가 활성화된 경우만 작동)
  Future<void> _showJumpToPageDialog() async {
    final int totalEstPages = _isOfflineDocument ? math.max(1, _docPageCount) : (_chapters.isNotEmpty ? _chapters.length * 10 : 100);
    final int curEstPage = _isOfflineDocument
        ? (_docPage + 1).clamp(1, totalEstPages).toInt()
        : ((_progress * totalEstPages).round()).clamp(1, totalEstPages).toInt();
    final ctrl = TextEditingController(text: '$curEstPage');
    ctrl.selection = TextSelection(baseOffset: 0, extentOffset: ctrl.text.length);

    final targetPageOneBased = await showPopDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          _tr(
            '페이지 이동 (1 ~ $totalEstPages)',
            'Go to Page (1 - $totalEstPages)',
            '跳转到页码 (1 ~ $totalEstPages)',
            'ページ移動 (1 ~ $totalEstPages)',
          ),
        ),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(
            hintText: '1 ~ $totalEstPages',
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (val) {
            final parsed = int.tryParse(val.trim());
            Navigator.pop(ctx, parsed);
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(_tr('취소', 'Cancel', '取消', 'キャンセル')),
          ),
          ElevatedButton(
            onPressed: () {
              final parsed = int.tryParse(ctrl.text.trim());
              Navigator.pop(ctx, parsed);
            },
            child: Text(_tr('이동', 'Go', '跳转', '移動')),
          ),
        ],
      ),
    );

    if (targetPageOneBased != null && mounted) {
      final int clamped = targetPageOneBased.clamp(1, totalEstPages).toInt();
      final double targetProg = totalEstPages <= 1
          ? 0.0
          : _isOfflineDocument
              ? ((clamped - 1) / (totalEstPages - 1)).clamp(0.0, 1.0).toDouble() // 문서: 정확히 그 쪽으로
              : ((clamped - 1) / totalEstPages).clamp(0.0, 1.0).toDouble();
      setState(() {
        _progress = targetProg;
        _activeStrokePoints.clear();
      });
      _readerProgress(targetProg);
    }
  }

  /// 진행바에 표시할 '지금 쪽/전체 쪽' (페이지 이동 창·하단 정보 표시와 같은 계산)
  String _progressPageLabel([double? progress]) {
    final int totalEstPages = _isOfflineDocument ? math.max(1, _docPageCount) : (_chapters.isNotEmpty ? _chapters.length * 10 : 100);
    final int curEstPage = _isOfflineDocument
        ? (_docPage + 1).clamp(1, totalEstPages).toInt()
        : (((progress ?? _progress) * totalEstPages).round()).clamp(1, totalEstPages).toInt();
    return '$curEstPage/$totalEstPages';
  }

  /// 진행바를 길게 눌러 끌어 옮기기 (놓으면 아래·왼쪽·오른쪽 중 가까운 가장자리로, 기억해 둠)
  bool _barMoving = false;
  double _progressAtBarDown = 0;
  Widget _movableBar(Widget Function() horizontalBody, Widget Function() verticalBody, Positioned p) => Positioned(
        key: p.key,
        left: p.left,
        top: p.top,
        right: p.right,
        bottom: p.bottom,
        width: p.width,
        height: p.height,
        child: HoldToMove(
          sides: const ['bottom', 'top', 'left', 'right'],
          current: _progressBarPosSetting,
          // 끄는 동안 손가락을 따라가는 진행바 (가장자리 근처에서는 그 자리 모양)
          feedback: (side) {
            final bool v = side == 'left' || side == 'right';
            return SizedBox(
              width: v ? 40.0 : barDragMaxLength(context, vertical: false),
              height: v ? barDragMaxLength(context, vertical: true) : 38.0,
              child: v ? verticalBody() : horizontalBody(),
            );
          },
          onDown: () => _progressAtBarDown = _progress,
          onHoldStart: () {
            _barMoving = true;
            // 누른 순간 진행바 값이 바뀌었으면 되돌림 (옮기는 동안은 이동하지 않음)
            setState(() => _progress = _progressAtBarDown);
          },
          // 손을 뗀 순간 진행바 안의 슬라이더가 받는 '끝' 처리보다 늦게 풂
          onEnd: () => Future.microtask(() => _barMoving = false),
          onDrop: (side) async {
            setState(() => _progressBarPosSetting = side);
            await StorageService.setProgressBarPosition(side);
          },
          child: p.child,
        ),
      );

  /// 진행도 UI의 화살표를 맨 처음(0.0)과 맨 마지막(1.0)으로 즉시 이동하는 용도로 변경!
  Widget _buildEpubProgressBar(double bottomInset) {
    if (!_showControls || _progressBarPos == 'hidden' || (!_isOfflineDocument && _chapters.length <= 1 && _progress <= 0.0)) {
      return const Positioned(
        key: ValueKey('epub_progress_bar_hidden'),
        left: 0,
        bottom: 0,
        width: 0,
        height: 0,
        child: SizedBox.shrink(),
      );
    }

    final double val = _progress.clamp(0.0, 1.0).toDouble();
    final double baseBottom = math.max<double>(bottomInset + 24.0, 28.0);

    // 진행바 몸통: 가로(아래·위) / 세로(왼쪽·오른쪽). 끄는 동안 손가락을 따라가는 모양에도 씀
    Widget horizontalBody() => Material(
          elevation: 5,
          color: Colors.black87,
          borderRadius: BorderRadius.circular(19),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.first_page, color: Colors.white, size: 16),
                  tooltip: '처음으로 이동',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                  onPressed: _jumpToFirstPage,
                ),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      // 라이트·편안한 모드: 게이지(지나온 부분)는 시그니처 색
                      activeTrackColor: Theme.of(context).brightness == Brightness.light ? AppColors.signature : null,
                      thumbColor: Theme.of(context).brightness == Brightness.light ? AppColors.signatureDeep : null,
                      trackHeight: 2.8,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.0),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 11.0),
                    ),
                    child: Slider(
                      value: val,
                      min: 0.0,
                      max: 1.0,
                      onChanged: (v) {
                        if (!_barMoving) setState(() => _progress = v);
                      },
                      onChangeEnd: (v) {
                        if (_barMoving) {
                          setState(() => _progress = _progressAtBarDown);
                          return;
                        }
                        _readerProgress(v);
                      },
                    ),
                  ),
                ),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _showJumpToPageDialog(),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                    child: Text(
                      _progressPageLabel(),
                      style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Colors.white),
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.last_page, color: Colors.white, size: 16),
                  tooltip: '마지막으로 이동',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                  onPressed: _jumpToLastPage,
                ),
              ],
            ),
          ),
        );
    Widget verticalBody() => Material(
        elevation: 5,
        color: Colors.black87,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              IconButton(
                icon: const Icon(Icons.vertical_align_top, color: Colors.white, size: 16),
                tooltip: '처음으로 이동',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                onPressed: _jumpToFirstPage,
              ),
              Expanded(
                child: RotatedBox(
                  quarterTurns: 1,
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      // 라이트·편안한 모드: 게이지(지나온 부분)는 시그니처 색
                      activeTrackColor: Theme.of(context).brightness == Brightness.light ? AppColors.signature : null,
                      thumbColor: Theme.of(context).brightness == Brightness.light ? AppColors.signatureDeep : null,
                      trackHeight: 2.8,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.0),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 11.0),
                    ),
                    child: Slider(
                      value: val,
                      min: 0.0,
                      max: 1.0,
                      onChanged: (v) {
                        if (!_barMoving) setState(() => _progress = v);
                      },
                      onChangeEnd: (v) {
                        if (_barMoving) {
                          setState(() => _progress = _progressAtBarDown);
                          return;
                        }
                        _readerProgress(v);
                      },
                    ),
                  ),
                ),
              ),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _showJumpToPageDialog(),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
                  // 세로 진행바는 폭이 좁아 긴 쪽 번호는 글자를 줄여서 표시
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      _progressPageLabel(),
                      style: const TextStyle(fontSize: 9.5, fontWeight: FontWeight.bold, color: Colors.white),
                    ),
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.vertical_align_bottom, color: Colors.white, size: 16),
                tooltip: '마지막으로 이동',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                onPressed: _jumpToLastPage,
              ),
            ],
          ),
        ),
      );

    // 아래·위: 가로 막대 (위면 상단바 바로 아래)
    if (_progressBarPos == 'bottom' || _progressBarPos == 'top') {
      return _movableBar(horizontalBody, verticalBody, Positioned(
        key: const ValueKey('epub_progress_bar'),
        left: 14.0 + _safeSides.left + ((_memoBarBesideProgress && _memoToolbarPos == 'left') ? _memoBarSideInset : 0.0),
        right: 14.0 + _safeSides.right + ((_memoBarBesideProgress && _memoToolbarPos == 'right') ? _memoBarSideInset : 0.0),
        top: _progressBarPos == 'top' ? _topBarsTop : null,
        bottom: _progressBarPos == 'top' ? null : baseBottom,
        height: 38.0,
        child: horizontalBody(),
      ));
    }

    final double topInset = MediaQuery.paddingOf(context).top;
    final bool memoBarVisible = _isMemoMode;
    // 메모 도구모음이 상단/하단에 있으면 세로 진행바가 그만큼 비켜 준다
    final double safeTopOffset = topInset + (_showControls ? 64.0 + _topBarsSpace : 16.0) + ((memoBarVisible && _memoToolbarPos == 'top') ? 52.0 : 0.0);
    final double safeBottomOffset = baseBottom + ((memoBarVisible && _memoToolbarPos == 'bottom') ? 96.0 : 8.0);
    return _movableBar(horizontalBody, verticalBody, Positioned(
      key: const ValueKey('epub_progress_bar'),
      top: safeTopOffset,
      bottom: safeBottomOffset,
      left: _progressBarPos == 'left' ? 8.0 + _safeSides.left : null,
      right: _progressBarPos == 'right' ? 8.0 + _safeSides.right : null,
      width: 40.0,
      child: verticalBody(),
    ));
  }

  @override
  void dispose() {
    _hwpKbTimer?.cancel();
    _xlsxFormulaCtrl.dispose();
    _xlsxFormulaFocus.dispose();
    ToolbarLayout.current.removeListener(_onToolbarLayout);
    MemoTools.changed.removeListener(_onToolbarLayout);
    _outlineProgress.dispose();
    _framesTimer?.cancel();
    _tintHold.dispose();
    ComfortTint.releaseFile(this);
    _epubZoomController.removeListener(_onZoomMatrixChanged);
    _docShownView.dispose();
    _dropIdleShot();
    _dropBackShots();
    if (_tapGuide?.mounted ?? false) _tapGuide!.remove();
    SystemBars.leaveViewer();
    _snapHideTimer?.cancel();
    _slideShowExitTimer?.cancel();
    if (_slideShow) {
      // 슬라이드 쇼 중에 나가면 화면 방향을 원래대로
      final bool? want = StorageService.desiredLandscapeNotifier.value;
      _pdfChannel.invokeMethod('setScreenOrientation', {
        'mode': want == null ? 'unspecified' : (want ? 'landscape' : 'portrait'),
      }).catchError((_) => null);
    }
    _book.dispose();
    _docPressTimer?.cancel();
    _stopDocCopyAutoScroll();
    _docCopyScrollHideTimer?.cancel();
    _docSel.removeListener(_syncDocScrollLock);
    _docSel.dispose();
    _pageBar.hide();
    _epubLoadWatchdog?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _volumeKeyService.stopListening();
    super.dispose();
  }

  /// 도구 모음 [페이지 이동] 아이콘 (단독·조합)
  String get _pageModeIconMode => pageModeIconKey(scroll: _pageModeScroll, tap: _pageModeTap, slide: _useSwipeTurn, volume: _useVolumeTurn);

  // 도구 모음(화면 아래 가로 막대)에 들어가는 기능들
  /// 도구 모음 자리 ('bottom' / 'top' / 'left' / 'right', 길게 눌러 끌어 옮김)
  String _toolbarPos = 'bottom';

  /// 상단바 바로 아래 (위쪽에 둔 진행바·도구 모음이 놓이는 곳)
  double get _topBarsTop => MediaQuery.paddingOf(context).top + 64.0;

  /// 위쪽에 둔 진행바(38 + 간격)·도구 모음(52 + 간격)이 차지하는 높이 (그 밑의 것들이 비켜 줌)
  double get _topBarsSpace => _showControls ? (_progressBarPos == 'top' ? 44.0 : 0.0) + (_toolbarPos == 'top' ? 60.0 : 0.0) : 0.0;

  Widget _buildQuickToolBar(double bottomInset) {
    final bool vertical = _toolbarPos == 'left' || _toolbarPos == 'right';
    final List<QuickToolItem> barItems = ToolbarLayout.current.value.barFor(_barItems());
    // 도구 모음 설정: 맨 끝에 고정
    final QuickToolItem pinned = QuickToolItem(
      icon: const Icon(Icons.tune, color: Colors.white, size: 18),
      tooltip: _tr('도구 설정', 'Tool Settings', '工具设置', 'ツール設定'),
      onTap: _showViewerSettingsSheet,
    );
    final Widget bar = HoldToMove(
      sides: const ['bottom', 'top', 'left', 'right'],
      current: _toolbarPos,
      // 끄는 동안 손가락을 따라가는 도구 모음 (가장자리 근처에서는 그 자리 모양)
      feedback: (side) {
        final bool v = side == 'left' || side == 'right';
        return ConstrainedBox(
          constraints: BoxConstraints(maxWidth: v ? 64 : barDragMaxLength(context, vertical: false), maxHeight: v ? barDragMaxLength(context, vertical: true) : 64),
          child: QuickToolBar(vertical: v, items: barItems, pinned: pinned),
        );
      },
      // 아이콘을 길게 누르면 뜨는 이름 풍선은 옮기기 시작할 때 닫음
      onHoldStart: () => Tooltip.dismissAllToolTips(),
      onDrop: (side) async {
        setState(() => _toolbarPos = side);
        await StorageService.setToolbarPosition(side);
      },
      child: QuickToolBar(vertical: vertical, items: barItems, pinned: pinned),
    );
    final double bottom = math.max<double>(bottomInset + 16.0, 20.0) + 8.0 + (_progressBarPos == 'bottom' ? 44.0 : 0.0);
    // 위·아래: 가로 (위면 상단바 아래, 위쪽 진행바가 있으면 그 밑)
    if (!vertical) {
      final bool top = _toolbarPos == 'top';
      return Positioned(
        key: const ValueKey('quick_tool_bar'),
        left: 12.0 + _safeSides.left,
        right: 12.0 + _safeSides.right,
        top: top ? _topBarsTop + (_progressBarPos == 'top' ? 44.0 : 0.0) : null,
        bottom: top ? null : bottom,
        child: Center(child: bar),
      );
    }
    // 세로: 상단바 아래부터 진행바 위까지, 같은 쪽에 세로 진행바가 있으면 그 안쪽으로
    final bool left = _toolbarPos == 'left';
    final double side = 10.0 + (left ? _safeSides.left : _safeSides.right) + (_progressBarPos == _toolbarPos ? 48.0 : 0.0);
    return Positioned(
      key: const ValueKey('quick_tool_bar'),
      left: left ? side : null,
      right: left ? null : side,
      top: _topBarsTop + (_progressBarPos == 'top' ? 44.0 : 0.0),
      bottom: bottom - 8.0,
      child: Center(child: bar),
    );
  }

  /// 상단바·도구 모음에 둘 수 있는 모든 아이콘 (이 파일에서 쓸 수 있는 것만). 어디에 어떤 순서로 둘지는 [ToolbarLayout]
  Map<String, QuickToolItem> _barItems() {
    final list = <QuickToolItem>[
      if (_isEpub)
        QuickToolItem(
          id: 'prevChapter',
          icon: Icon(Icons.keyboard_arrow_up_rounded, color: _chFirst ? Colors.white38 : Colors.white, size: 22),
          tooltip: _tr('이전 챕터', 'Previous Chapter', '上一章', '前の章'),
          onTap: () {
            if (_chFirst) return;
            HapticFeedback.selectionClick();
            setState(() {
              _chAtStart = false;
              _chAtEnd = false;
            });
            _epubController.goChapter(-1);
          },
          closeAfterTap: false,
        ),
      if (_isEpub)
        QuickToolItem(
          id: 'nextChapter',
          icon: Icon(Icons.keyboard_arrow_down_rounded, color: _chLast ? Colors.white38 : Colors.white, size: 22),
          tooltip: _tr('다음 챕터', 'Next Chapter', '下一章', '次の章'),
          onTap: () {
            if (_chLast) return;
            HapticFeedback.selectionClick();
            setState(() {
              _chAtStart = false;
              _chAtEnd = false;
            });
            _epubController.goChapter(1);
          },
          closeAfterTap: false,
        ),
      QuickToolItem(
        id: 'prev',
        icon: const Icon(Icons.skip_previous_rounded, color: Colors.white, size: 19),
        tooltip: _tr('이전 파일로 이동', 'Previous File', '上一个文件', '前のファイル'),
        onTap: () => _openAdjacentFileInSameGroup(-1),
        enabled: _prevFilePath != null,
        closeAfterTap: true,
      ),
      QuickToolItem(
        id: 'next',
        icon: const Icon(Icons.skip_next_rounded, color: Colors.white, size: 19),
        tooltip: _tr('다음 파일로 이동', 'Next File', '下一个文件', '次のファイル'),
        onTap: () => _openAdjacentFileInSameGroup(1),
        enabled: _nextFilePath != null,
        closeAfterTap: true,
      ),
      QuickToolItem(
        id: 'rotate',
        // 누르면 회전 설정 창 (자동 / 세로 고정 / 가로 고정). 아이콘은 고른 설정 모양, 고정이면 시그니처 색
        icon: WiggleOnChange(
          trigger: _rotateTapCount,
          // 설정 창에서 고른 것과 같은 아이콘
          child: rotationGlyph(
            _rotationModeNow,
            color: StorageService.desiredLandscapeNotifier.value != null ? AppColors.signature : Colors.white,
            size: 17,
          ),
        ),
        tooltip: _tr('화면 회전', 'Rotate Screen', '旋转屏幕', '画面回転'),
        onTap: _pickRotation,
        closeAfterTap: true,
      ),
      if (!_isPresentation)
      QuickToolItem(
        id: 'display',
        // 페이지 표시 (한 페이지 / 두 페이지 / 자동)
        // 설정 창에서 고른 것과 같은 아이콘
        icon: pageDisplayGlyph(
          _pageDisplay,
          color: _pageDisplay != 'one' ? AppColors.signature : Colors.white,
          size: 17,
        ),
        tooltip: _tr('페이지 표시', 'Page Display', '页面显示', 'ページ表示'),
        onTap: _pickPageDisplay,
        closeAfterTap: true,
      ),
      // 한글·워드: 여백 줄이기 (켜면 시그니처 색)
      if (_isWordOrHwp)
        QuickToolItem(
          id: 'trim',
          icon: Icon(Icons.fit_screen_rounded, color: _trimMargins ? AppColors.signature : Colors.white, size: 19),
          tooltip: _tr('여백 줄이기', 'Trim Margins', '缩小页边距', '余白を減らす'),
          onTap: _toggleTrimMargins,
          closeAfterTap: false,
        ),
      // 페이지 모드 (탭 / 슬라이드 / 스크롤): 지금 모드 아이콘
      QuickToolItem(
        id: 'mode',
        icon: PageModeIcon(mode: _pageModeIconMode, color: Colors.white, size: 19),
        tooltip: _tr('페이지 이동', 'Page Turning', '翻页', 'ページ移動'),
        onTap: _pickPageMode,
        closeAfterTap: true,
      ),
      // TXT·PPT 및 스크롤 모드에서는 읽기 방향 전환을 숨김
      if (!_isTxt && !_isPresentation && !_pageModeScroll)
      QuickToolItem(
        id: 'direction',
        label: _tr('읽기 방향', 'Reading Direction', '阅读方向', '読む方向'),
        icon: _buildDualDirectionIcon(),
        tooltip: _isMangaRtlMode
            ? _tr('읽기 방향 전환 (우 → 좌)', 'Reading Direction (R → L)', '切换阅读方向 (右 → 左)', '読書方向切替 (右 → 左)')
            : _tr('읽기 방향 전환 (좌 → 우)', 'Reading Direction (L → R)', '切换阅读方向 (左 → 右)', '読書方向切替 (左 → 右)'),
        onTap: () async {
          // 스크롤 모드는 원본 순서 그대로라 읽기 방향을 바꾸지 않음
          if (_pageModeScroll) {
            showAppToast(context, _tr('스크롤 모드 미지원', 'Not available in scroll mode', '滚动模式不支持', 'スクロールモード非対応'));
            return;
          }
          final nextRtl = !_isMangaRtlMode;
          await StorageService.setBookReadingDirectionRtl(widget.filePath, nextRtl);
          setState(() => _isMangaRtlMode = nextRtl);
          if (!_isOfflineDocument) {
            try {
              _epubController.setSwipeReversed(nextRtl);
            } catch (_) {}
          }
          if (mounted) {
            showAppToast(
              context,
              nextRtl
                  ? _tr('읽기 방향 (우 → 좌)', 'Reading (R → L)', '阅读方向 (右 → 左)', '読書方向 (右 → 左)')
                  : _tr('읽기 방향 (좌 → 우)', 'Reading (L → R)', '阅读方向 (左 → 右)', '読書方向 (左 → 右)'),
            );
          }
        },
      ),
      if (!_isOfflineDocument)
        QuickToolItem(
          id: 'fontsize',
          icon: Icon(Icons.format_size_rounded, color: _epubFontSizeOpen ? AppColors.signature : Colors.white, size: 19),
          active: _epubFontSizeOpen,
          tooltip: _tr('글자 크기', 'Font Size', '字体大小', '文字サイズ'),
          onTap: _toggleEpubFontSizeWheel,
          closeAfterTap: false,
        ),
      // 메모를 쓸 수 없는 보기(한글·워드 밖의 스크롤 모드)에서는 메모 단추를 숨김
      if (!_pageModeScroll || _docVertical)
      QuickToolItem(
        id: 'memo',
        icon: const MemoToolIcon(kind: 'memo', color: Colors.white, size: 22),
        active: _isMemoMode,
        tooltip: _tr('메모', 'Memo', '笔记', 'メモ'),
        onTap: () {
          if (_isMemoMode) {
            unawaited(_cancelMemoSession());
            return;
          }
          _beginMemoSession();
        },
        closeAfterTap: true,
      ),
      if (_canHwpEdit)
        QuickToolItem(
          id: 'edit',
          icon: Icon(Icons.edit_note_rounded, color: _isHwpEditMode ? AppColors.signature : Colors.white, size: 20),
          tooltip: _tr('편집', 'Edit', '编辑', '編集'),
          onTap: _toggleHwpEditMode,
          closeAfterTap: true,
        ),
      if (_bookmarksOn)
      QuickToolItem(
        id: 'bookmark',
        icon: Icon(
          _isCurrentPageBookmarked ? Icons.bookmarks : Icons.bookmarks_outlined,
          color: _isCurrentPageBookmarked ? Colors.amber : Colors.white,
          size: 17,
        ),
        tooltip: _tr('북마크', 'Bookmarks', '书签', 'ブックマーク'),
        onTap: _openBookmarkSheet,
        closeAfterTap: true,
      ),
      // 상단바에 있던 것들 (도구 모음 설정에서 어디에 둘지 고름)
      // 파일 내 단어 검색 (한글·워드·PPT·TXT)
      if (_snapEligible || _isPresentation || _isTxt)
        QuickToolItem(
          id: 'find',
          icon: const Icon(Icons.search, color: Colors.white, size: 18),
          tooltip: _tr('파일 내 단어 검색', 'Find in File', '在文件中查找', 'ファイル内検索'),
          label: _tr('단어 검색', 'Find in File', '在文件中查找', 'ファイル内検索'),
          onTap: () => setState(() {
            _findOpen = true;
            _showControls = false;
          }),
        ),
      // PPT에서만: 슬라이드 쇼
      if (_isPresentation)
        QuickToolItem(
          id: 'slideshow',
          icon: const Icon(Icons.slideshow, color: Colors.white, size: 17),
          tooltip: _tr('슬라이드 쇼', 'Slide Show', '幻灯片放映', 'スライドショー'),
          onTap: _startSlideShow,
        ),
      // 배경 색상 (라이트·다크, EPUB은 종이색도): 메뉴가 열려 있는 동안 달 그림자(또는 양피지)가 미끄러지듯 바뀜
      if (!_isPresentation && !_isSpreadsheet)
        QuickToolItem(
          id: 'theme',
          icon: MorphIcon(
            child: _epubBgTheme == 'sepia'
                ? ParchmentIcon(key: const ValueKey('bg-sepia'), size: 19, open: _bgMenuOpen, color: Colors.white)
                : MoonMorphIcon(key: const ValueKey('bg-moon'), size: 19, filled: _epubBgTheme == 'dark', open: _bgMenuOpen, color: Colors.white),
          ),
          tooltip: _tr('배경 색상', 'Background Color', '背景颜色', '背景色'),
          onTapWith: _pickBgTheme,
        ),
      // TXT·PPT는 목차 없음
      if (!_isTxt && !_isPresentation)
        QuickToolItem(
          id: 'toc',
          icon: const Icon(Icons.list, color: Colors.white, size: 17),
          tooltip: _tr('목차', 'Contents', '目录', '目次'),
          onTap: _openToc,
        ),
    ];
    return {for (final it in list) it.id: it};
  }

  /// 지금 보고 있는 쪽(2페이지 보기면 두 쪽)의 글을 보여 주고 복사할 수 있게 함
  static final List<int> _hwpFontSizeOptions = List<int>.generate(43, (i) => i + 6); // 6pt ~ 48pt
  static const List<Color> _hwpTextColorOptions = [
    Color(0xFF000000),
    Color(0xFF555555),
    Color(0xFFD32F2F),
    Color(0xFFEF6C00),
    Color(0xFFF9A825),
    Color(0xFF2E7D32),
    Color(0xFF1565C0),
    Color(0xFF283593),
    Color(0xFF6A1B9A),
  ];

  String _colorToHex(Color c) {
    final int rgb = c.toARGB32() & 0x00FFFFFF;
    return '#${rgb.toRadixString(16).padLeft(6, '0')}';
  }

  /// 편집 모드 종료 직후 남아 있을 수 있는 터치·제스처 상태를 모두 초기화 (편집 후 터치 먹통 방지)
  void _resetTouchAfterEdit() {
    _hwpKbTimer?.cancel();
    _hwpKbTimer = null;
    _swipeActivePointers = 0;
    _tapPointers = 0;
    _swipeMultiTouch = false;
    _swipeHandledByDrag = false;
    _swipeScaleStarted = false;
    _swipeStartPos = null;
    _swipeStartTime = null;
    _pointerDownPosition = null;
    _pointerDownTime = null;
    _docPressTimer?.cancel();
    _docPressAt = null;
    _docPressSelecting = false;
    _docDownOnControls = false;
    _hwpHasSelection = false;
    _snapCaptureSerial++;
    _syncDocScrollLock();
  }

  /// 저장 단추를 눌렀을 때만 파일에 수정 내용을 기록하고 편집 종료
  Future<void> _saveHwpEdits() async {
    if (!_canHwpEdit || _hwpSaving) return;
    setState(() => _hwpSaving = true);
    try {
      if (_hwpHasEdits) {
        final bool preferHwpx = widget.filePath.toLowerCase().endsWith('.hwpx');
        final res = await _hwpController.exportEditedBytes(preferHwpx: preferHwpx);
        bool savedFile = false;
        if (res != null && res['ok'] == true && res['dirty'] == true) {
          if (res['kind'] == 'docx_edits' && res['edits'] is List) {
            savedFile = await DocxSaveService.applyEditsToFile(widget.filePath, res['edits'] as List<dynamic>);
          } else if (res['base64'] is String) {
            final List<int> bytes = base64Decode(res['base64'] as String);
            final File tmp = File('${widget.filePath}.eri_tmp');
            await tmp.writeAsBytes(bytes, flush: true);
            await tmp.rename(widget.filePath);
            savedFile = true;
          }
        }
        // 저장하면 파일이 바뀌어 저장해 둔 쪽 화면이 옛 내용이 됨 → 쓰던 쪽 화면을 모두 지우고 새로 찍게 함
        if (savedFile) await _purgePageSnaps();
      }
      FocusManager.instance.primaryFocus?.unfocus();
      await _hwpController.setKeyboardInset(0);
      await _hwpController.setEditMode(false);
      if (_docVertical) unawaited(_hwpController.setScrollMemos({for (final e in _scrollMemos.entries) e.key: _jsStrokes(e.value)}));
      if (!mounted) return;
      _hwpEditExitedAt = DateTime.now();
      _dropIdleShot();
      _dropBackShots();
      _snapHide();
      _resetTouchAfterEdit();
      setState(() {
        _isHwpEditMode = false;
        _hwpHasEdits = false;
        _hwpHasSelection = false;
        _hwpCanUndo = false;
        _hwpCanRedo = false;
        _hwpSubPanel = null;
        _lastHwpKbInset = 0;
      });
      showAppToast(context, _tr('저장', 'Saved', '已保存', '保存'));
    } finally {
      if (mounted) setState(() => _hwpSaving = false);
    }
  }

  /// 취소 단추: 아무런 편집이 없어도 즉시 편집 종료, 수정 내용이 있으면 모두 원복 후 종료
  Future<void> _cancelHwpEditMode() async {
    if (!_isHwpEditMode) return;
    _hwpEditExitedAt = DateTime.now();
    _dropIdleShot();
    _dropBackShots();
    _snapHide();
    _resetTouchAfterEdit();
    unawaited(() async {
      try {
        final dir = await PageSnapshotService.documentDir(widget.filePath);
        if (dir != null && dir.existsSync()) dir.deleteSync(recursive: true);
      } catch (_) {}
    }());
    setState(() {
      _isHwpEditMode = false;
      _hwpHasEdits = false;
      _hwpHasSelection = false;
      _hwpCanUndo = false;
      _hwpCanRedo = false;
      _hwpSubPanel = null;
      _lastHwpKbInset = 0;
    });
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(_hwpController.setKeyboardInset(0));
    unawaited(_hwpController.cancelEditSession());
    if (_docVertical) unawaited(_hwpController.setScrollMemos({for (final e in _scrollMemos.entries) e.key: _jsStrokes(e.value)}));
  }

  void _toggleHwpEditMode() {
    if (!_canHwpEdit) return;
    if (_isHwpEditMode) {
      unawaited(_cancelHwpEditMode());
      return;
    }
    setState(() {
      _isHwpEditMode = true;
      _hwpHasEdits = false;
      _hwpHasSelection = false;
      _hwpCanUndo = false;
      _hwpCanRedo = false;
      _hwpSubPanel = null;
      _showControls = false;
      _isMemoMode = false;
      _isEraserMode = false;
    });
    _snapCaptureSerial++;
    _snapHide();
    _dropIdleShot();
    _dropBackShots();
    if (_docVertical) unawaited(_hwpController.setScrollMemos(const {}));
    _hwpController.setEditMode(true);
  }

  Widget _hwpTextColorBarIcon(Color iconColor, Color barColor) {
    return SizedBox(
      width: 22,
      height: 22,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            'A',
            style: TextStyle(
              color: iconColor,
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              height: 1.0,
            ),
          ),
          const SizedBox(height: 1.5),
          Container(
            width: 15,
            height: 4,
            decoration: BoxDecoration(
              color: barColor,
              borderRadius: BorderRadius.circular(2),
              border: Border.all(color: Colors.white70, width: 0.9),
            ),
          ),
        ],
      ),
    );
  }

  /// 글자 크기(스크롤 휠) / 글자 색 설정 패널: 자판에 가려지지 않도록 편집 막대 바로 위에 표시
  Widget _buildHwpSubPanel() {
    final Color sig = AppColors.of(context);
    if (_hwpSubPanel == 'size') {
      final int initIdx = _hwpFontSizeOptions.indexOf(_hwpFontSizePt).clamp(0, _hwpFontSizeOptions.length - 1);
      return Material(
        color: Colors.black87,
        borderRadius: BorderRadius.circular(20),
        elevation: 6,
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: 92,
          height: 118,
          child: Stack(
            alignment: Alignment.center,
            children: [
              IgnorePointer(
                child: Container(
                  width: 72,
                  height: 32,
                  decoration: BoxDecoration(
                    color: sig.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: sig.withValues(alpha: 0.7), width: 1.2),
                  ),
                ),
              ),
              ListWheelScrollView.useDelegate(
                controller: FixedExtentScrollController(initialItem: initIdx),
                itemExtent: 32,
                diameterRatio: 1.4,
                physics: const FixedExtentScrollPhysics(),
                onSelectedItemChanged: (idx) {
                  final int pt = _hwpFontSizeOptions[idx];
                  if (pt != _hwpFontSizePt) {
                    setState(() => _hwpFontSizePt = pt);
                    unawaited(_hwpController.editApplyFormat({'fontSizePt': pt}));
                  }
                },
                childDelegate: ListWheelChildBuilderDelegate(
                  childCount: _hwpFontSizeOptions.length,
                  builder: (ctx, idx) {
                    final int pt = _hwpFontSizeOptions[idx];
                    final bool sel = pt == _hwpFontSizePt;
                    return Center(
                      child: Text(
                        '${pt}pt',
                        style: TextStyle(
                          color: sel ? Colors.white : Colors.white54,
                          fontSize: sel ? 14.5 : 13,
                          fontWeight: sel ? FontWeight.w800 : FontWeight.w500,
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
    }
    if (_hwpSubPanel == 'color') {
      return Material(
        color: Colors.black87,
        borderRadius: BorderRadius.circular(20),
        elevation: 6,
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: _hwpTextColorOptions.map((col) {
                final bool sel = col.toARGB32() == _hwpTextColor.toARGB32();
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  child: GestureDetector(
                    onTap: () {
                      setState(() {
                        _hwpTextColor = col;
                        _hwpSubPanel = null;
                      });
                      unawaited(_hwpController.editApplyFormat({'textColor': _colorToHex(col)}));
                    },
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: col,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: sel ? sig : Colors.white70,
                          width: sel ? 2.6 : 1.0,
                        ),
                      ),
                      child: sel ? const Icon(Icons.check, color: Colors.white, size: 14) : null,
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }

  /// 문서 편집 막대: 메모 도구 모음 막대(MemoToolbar)와 동일한 형태
  /// 순서: 볼드체 · 글자 크기 · 글자 색 · 되돌리기 · 다시 실행 · 취소 · 저장
  Widget _buildHwpInlineEditBar(double bottomPadding) {
    final double kb = MediaQuery.viewInsetsOf(context).bottom;
    if ((kb - _lastHwpKbInset).abs() > 1.0) {
      _lastHwpKbInset = kb;
      // 자판이 올라오는 매 프레임마다 WebView 리플로우를 유발하지 않도록 애니메이션 종료 후 1회만 전달
      _hwpKbTimer?.cancel();
      _hwpKbTimer = Timer(const Duration(milliseconds: 140), () {
        if (mounted && _isHwpEditMode) unawaited(_hwpController.setKeyboardInset(_lastHwpKbInset));
      });
    }
    final double bottomOffset = kb > 0 ? kb + 8.0 : math.max<double>(bottomPadding + 24.0, 28.0);
    final Map<String, Widget> allEdit = {
      'bold': MemoToolButton(
        icon: Icons.format_bold_rounded,
        label: _tr('볼드체', 'Bold', '粗体', '太字'),
        active: _hwpBold,
        onTap: () {
          final next = !_hwpBold;
          setState(() {
            _hwpBold = next;
            _hwpSubPanel = null;
          });
          unawaited(_hwpController.editApplyFormat({'bold': next}));
        },
      ),
      'italic': MemoToolButton(
        icon: Icons.format_italic_rounded,
        label: _tr('기울임', 'Italic', '斜体', '斜体'),
        active: _hwpItalic,
        onTap: () {
          final next = !_hwpItalic;
          setState(() {
            _hwpItalic = next;
            _hwpSubPanel = null;
          });
          unawaited(_hwpController.editApplyFormat({'italic': next}));
        },
      ),
      'underline': MemoToolButton(
        icon: Icons.format_underlined_rounded,
        label: _tr('밑줄', 'Underline', '下划线', '下線'),
        active: _hwpUnderline,
        onTap: () {
          final next = !_hwpUnderline;
          setState(() {
            _hwpUnderline = next;
            _hwpSubPanel = null;
          });
          unawaited(_hwpController.editApplyFormat({'underline': next}));
        },
      ),
      'size': MemoToolButton(
        icon: Icons.format_size_rounded,
        label: _tr('글자 크기', 'Font size', '字号', '文字サイズ'),
        active: _hwpSubPanel == 'size',
        onTap: () => setState(() => _hwpSubPanel = _hwpSubPanel == 'size' ? null : 'size'),
      ),
      'color': MemoToolButton(
        iconBuilder: (c) => _hwpTextColorBarIcon(c, _hwpTextColor),
        label: _tr('글자 색', 'Text color', '文字颜色', '文字色'),
        active: _hwpSubPanel == 'color',
        onTap: () => setState(() => _hwpSubPanel = _hwpSubPanel == 'color' ? null : 'color'),
      ),
      'undo': MemoToolButton(
        icon: Icons.undo,
        label: _tr('되돌리기', 'Undo', '撤销', '元に戻す'),
        enabled: _hwpCanUndo,
        onTap: () {
          setState(() => _hwpSubPanel = null);
          unawaited(_hwpController.editUndo());
        },
      ),
      'redo': MemoToolButton(
        icon: Icons.redo,
        label: _tr('다시 실행', 'Redo', '重做', 'やり直し'),
        enabled: _hwpCanRedo,
        onTap: () {
          setState(() => _hwpSubPanel = null);
          unawaited(_hwpController.editRedo());
        },
      ),
    };
    final List<Widget> items = ToolbarLayout.current.value.editFor(allEdit);
    final List<Widget> pinned = [
      Semantics(
        button: true,
        label: _tr('취소', 'Cancel', '取消', 'キャンセル'),
        child: InkResponse(
          radius: 18,
          onTap: _hwpSaving ? null : () => unawaited(_cancelHwpEditMode()),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: kMemoToolExtent, minHeight: kMemoToolExtent),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: Text(
                  _tr('취소', 'Cancel', '取消', 'キャンセル'),
                  style: const TextStyle(color: Colors.white70, fontSize: 14, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ),
        ),
      ),
      MemoDoneButton(
        label: _hwpSaving ? _tr('저장 중', 'Saving', '保存中', '保存中') : _tr('저장', 'Save', '保存', '保存'),
        onTap: _hwpSaving ? () {} : () => unawaited(_saveHwpEdits()),
      ),
    ];

    return Positioned(
      key: const ValueKey('hwp_edit_toolbar'),
      bottom: bottomOffset,
      left: 12 + _safeSides.left,
      right: 12 + _safeSides.right,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_hwpSubPanel != null) ...[
            Center(child: _buildHwpSubPanel()),
            const SizedBox(height: 8),
          ],
          Center(child: MemoToolbar(children: items, pinned: pinned)),
        ],
      ),
    );
  }

  // ── 엑셀(.xlsx/.xlsm) 셀·수식·서식 편집 모드 ──
  static const List<int> _xlsxFontSizeOptions = [8, 9, 10, 11, 12, 14, 16, 18, 20, 24, 28, 32, 36];
  static const List<Color> _xlsxFillColorOptions = [
    Color(0xFFFFF9C4),
    Color(0xFFFFE0B2),
    Color(0xFFFFCDD2),
    Color(0xFFC8E6C9),
    Color(0xFFBBDEFB),
    Color(0xFFE1BEE7),
    Color(0xFFE0E0E0),
    Color(0xFFF5F5F5),
  ];

  void _syncXlsxFormatState(int sheetIdx, int row, int col) {
    final editor = _xlsxEditor;
    if (editor == null) return;
    final fmt = editor.getCellFormat(sheetIdx, row, col);
    _xlsxBold = fmt.bold;
    _xlsxItalic = fmt.italic;
    _xlsxUnderline = fmt.underline;
    _xlsxFontSizePt = fmt.fontSizePt;
    _xlsxAlign = fmt.align;
    _xlsxTextColor = _parseHexColor(fmt.textColorHex) ?? const Color(0xFF000000);
    _xlsxBgColor = _parseHexColor(fmt.bgColorHex);
  }

  Color? _parseHexColor(String? hex) {
    if (hex == null || !hex.startsWith('#') || hex.length != 7) return null;
    final v = int.tryParse(hex.substring(1), radix: 16);
    return v == null ? null : Color(0xFF000000 | v);
  }

  Future<void> _enterXlsxEditMode() async {
    if (!_canXlsxEdit || _isXlsxEditMode) return;
    final editor = await XlsxWorkbookEditor.openFile(widget.filePath);
    if (!mounted) return;
    if (editor == null) {
      showAppToast(context, _tr('이 엑셀 파일은 편집할 수 없어요', 'This Excel file cannot be edited', '无法编辑此 Excel 文件', 'このExcelファイルは編集できません'));
      return;
    }
    _xlsxEditor = editor;
    final resolved = editor.resolveSelection(_docPage, 1, 1);
    _xlsxEditRow = resolved.$1;
    _xlsxEditCol = resolved.$2;
    _xlsxEditAddress = resolved.$3;
    _xlsxSelectionRange = resolved.$4;
    _xlsxSubPanel = null;
    _xlsxFormulaCtrl.text = editor.getCellInputText(_docPage, _xlsxEditRow, _xlsxEditCol);
    _syncXlsxFormatState(_docPage, _xlsxEditRow, _xlsxEditCol);
    setState(() {
      _findOpen = false;
      _isXlsxEditMode = true;
    });
    await _hwpController.setEditMode(true);
    await _hwpController.selectSpreadsheetCell(_xlsxSelectionRange);
  }

  Future<void> _onXlsxCellTap(int sheet, int row, int col, String address) async {
    final editor = _xlsxEditor;
    if (!_isXlsxEditMode || editor == null) return;
    final resolved = editor.resolveSelection(sheet, row, col);
    final int targetRow = resolved.$1;
    final int targetCol = resolved.$2;
    final String targetLabel = resolved.$3;
    final String targetRange = resolved.$4;

    // 병합된 셀이면 전체 병합 범위가 선택되도록 캔버스 선택 영역 즉시 갱신
    if (targetRange != address) {
      unawaited(_hwpController.selectSpreadsheetCell(targetRange));
    }

    if (_xlsxEditRow != targetRow || _xlsxEditCol != targetCol) {
      await _applyXlsxCellEdit(reload: true, nextTarget: (sheet, targetRow, targetCol, targetLabel, targetRange));
      return;
    }
    setState(() {
      _xlsxEditRow = targetRow;
      _xlsxEditCol = targetCol;
      _xlsxEditAddress = targetLabel;
      _xlsxSelectionRange = targetRange;
      _xlsxFormulaCtrl.text = editor.getCellInputText(sheet, targetRow, targetCol);
      _syncXlsxFormatState(sheet, targetRow, targetCol);
    });
  }

  Future<void> _applyXlsxCellEdit({bool reload = true, (int, int, int, String, String)? nextTarget}) async {
    final editor = _xlsxEditor;
    if (!_isXlsxEditMode || editor == null || _xlsxReloading) return;
    final bool changed = editor.setCellInput(_docPage, _xlsxEditRow, _xlsxEditCol, _xlsxFormulaCtrl.text);
    if (nextTarget != null) {
      _xlsxEditRow = nextTarget.$2;
      _xlsxEditCol = nextTarget.$3;
      _xlsxEditAddress = nextTarget.$4;
      _xlsxSelectionRange = nextTarget.$5;
      _xlsxFormulaCtrl.text = editor.getCellInputText(nextTarget.$1, nextTarget.$2, nextTarget.$3);
      _syncXlsxFormatState(nextTarget.$1, nextTarget.$2, nextTarget.$3);
    } else {
      _xlsxFormulaCtrl.text = editor.getCellInputText(_docPage, _xlsxEditRow, _xlsxEditCol);
      _syncXlsxFormatState(_docPage, _xlsxEditRow, _xlsxEditCol);
    }
    if (mounted) setState(() {});
    if (changed && reload) {
      _xlsxReloading = true;
      try {
        final bool ok = await _hwpController.reloadSpreadsheetBytes(editor.exportBytes(), selectCell: _xlsxSelectionRange);
        if (!ok && mounted) {
          editor.undo();
          _xlsxFormulaCtrl.text = editor.getCellInputText(_docPage, _xlsxEditRow, _xlsxEditCol);
          _syncXlsxFormatState(_docPage, _xlsxEditRow, _xlsxEditCol);
          setState(() {});
          showAppToast(context, _tr('수식을 적용할 수 없어 이전 상태로 되돌렸어요', 'Could not apply formula; reverted to previous state', '无法应用公式，已恢复为之前的状态', '数式を適用できなかったため元に戻しました'));
        }
      } finally {
        _xlsxReloading = false;
      }
    }
  }

  Future<void> _applyXlsxCellFormat({
    bool? bold,
    bool? italic,
    bool? underline,
    int? fontSizePt,
    String? textColorHex,
    String? bgColorHex,
    bool clearBg = false,
    String? align,
  }) async {
    final editor = _xlsxEditor;
    if (!_isXlsxEditMode || editor == null || _xlsxReloading) return;
    // 입력줄에 아직 반영 안 된 텍스트가 있으면 먼저 반영
    editor.setCellInput(_docPage, _xlsxEditRow, _xlsxEditCol, _xlsxFormulaCtrl.text);
    editor.setCellFormat(
      _docPage,
      _xlsxEditRow,
      _xlsxEditCol,
      bold: bold,
      italic: italic,
      underline: underline,
      fontSizePt: fontSizePt,
      textColorHex: textColorHex,
      bgColorHex: bgColorHex,
      clearBg: clearBg,
      align: align,
    );
    _syncXlsxFormatState(_docPage, _xlsxEditRow, _xlsxEditCol);
    if (mounted) setState(() {});
    _xlsxReloading = true;
    try {
      final bool ok = await _hwpController.reloadSpreadsheetBytes(editor.exportBytes(), selectCell: _xlsxSelectionRange);
      if (!ok && mounted) {
        editor.undo();
        _syncXlsxFormatState(_docPage, _xlsxEditRow, _xlsxEditCol);
        setState(() {});
        showAppToast(context, _tr('서식을 적용할 수 없어 이전 상태로 되돌렸어요', 'Could not apply format; reverted to previous state', '无法应用格式，已恢复为之前的状态', '書式を適用できなかったため元に戻しました'));
      }
    } finally {
      _xlsxReloading = false;
    }
  }

  Future<void> _undoXlsxEdit() async {
    final editor = _xlsxEditor;
    if (editor == null || !editor.canUndo || _xlsxReloading) return;
    editor.undo();
    _xlsxFormulaCtrl.text = editor.getCellInputText(_docPage, _xlsxEditRow, _xlsxEditCol);
    _syncXlsxFormatState(_docPage, _xlsxEditRow, _xlsxEditCol);
    if (mounted) setState(() {});
    _xlsxReloading = true;
    try {
      await _hwpController.reloadSpreadsheetBytes(editor.exportBytes(), selectCell: _xlsxSelectionRange);
    } finally {
      _xlsxReloading = false;
    }
  }

  Future<void> _redoXlsxEdit() async {
    final editor = _xlsxEditor;
    if (editor == null || !editor.canRedo || _xlsxReloading) return;
    editor.redo();
    _xlsxFormulaCtrl.text = editor.getCellInputText(_docPage, _xlsxEditRow, _xlsxEditCol);
    _syncXlsxFormatState(_docPage, _xlsxEditRow, _xlsxEditCol);
    if (mounted) setState(() {});
    _xlsxReloading = true;
    try {
      await _hwpController.reloadSpreadsheetBytes(editor.exportBytes(), selectCell: _xlsxSelectionRange);
    } finally {
      _xlsxReloading = false;
    }
  }

  Future<void> _saveXlsxEdits() async {
    final editor = _xlsxEditor;
    if (!_isXlsxEditMode || editor == null || _xlsxSaving) return;
    setState(() => _xlsxSaving = true);
    try {
      FocusManager.instance.primaryFocus?.unfocus();
      final bool pendingChanged = editor.setCellInput(_docPage, _xlsxEditRow, _xlsxEditCol, _xlsxFormulaCtrl.text);
      if (editor.dirty || pendingChanged) {
        await editor.saveToFile(widget.filePath);
        if (pendingChanged) {
          await _hwpController.reloadSpreadsheetBytes(editor.exportBytes());
        }
      }
      await _hwpController.setEditMode(false);
      if (!mounted) return;
      setState(() {
        _isXlsxEditMode = false;
        _xlsxEditor = null;
        _xlsxSubPanel = null;
      });
      showAppToast(context, _tr('저장', 'Saved', '已保存', '保存'));
    } finally {
      if (mounted) setState(() => _xlsxSaving = false);
    }
  }

  Future<void> _cancelXlsxEditMode() async {
    if (!_isXlsxEditMode) return;
    final editor = _xlsxEditor;
    FocusManager.instance.primaryFocus?.unfocus();
    final bool wasDirty = editor?.dirty ?? false;
    await _hwpController.setEditMode(false);
    if (wasDirty && editor != null) {
      await _hwpController.reloadSpreadsheetBytes(editor.originalBytes);
    }
    if (!mounted) return;
    setState(() {
      _isXlsxEditMode = false;
      _xlsxEditor = null;
      _xlsxSubPanel = null;
    });
  }

  Future<void> _showXlsxFunctionPicker() async {
    final bool isKo = StorageService.appLangNotifier.value == 'ko';
    String query = '';
    final XlsxFuncInfo? picked = await showViewerDialog<XlsxFuncInfo>(
      context,
      (ctx) {
        final bool compact = ViewerSheetScope.of(ctx);
        final cs = Theme.of(ctx).colorScheme;
        final Widget panel = viewerPanel(
          ctx,
          color: cs.surfaceContainerLow,
          elevation: 0,
          width: math.min(460, MediaQuery.sizeOf(ctx).width - 32),
          maxHeight: compact ? MediaQuery.sizeOf(ctx).height * (2 / 3) : MediaQuery.sizeOf(ctx).height * 0.72,
          child: StatefulBuilder(
            builder: (ctx, setSheet) {
              final q = query.trim().toLowerCase();
              final filtered = q.isEmpty
                  ? kXlsxFunctionCatalog
                  : kXlsxFunctionCatalog.where((f) =>
                      f.name.toLowerCase().contains(q) ||
                      f.descKo.toLowerCase().contains(q) ||
                      f.descEn.toLowerCase().contains(q) ||
                      f.categoryKo.toLowerCase().contains(q) ||
                      f.categoryEn.toLowerCase().contains(q)).toList();
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 16, 8),
                    child: Text(_tr('함수 넣기', 'Insert Function', '插入函数', '関数を挿入'),
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: TextField(
                      autofocus: false,
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: const Icon(Icons.search, size: 18),
                        hintText: _tr('함수 이름 검색 (예: SUM, IF, VLOOKUP)', 'Search function (e.g. SUM, IF)', '搜索函数（如 SUM, IF）', '関数を検索（例: SUM, IF）'),
                        filled: true,
                        fillColor: cs.surfaceContainerHighest,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      ),
                      onChanged: (v) => setSheet(() => query = v),
                    ),
                  ),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                      itemCount: filtered.length,
                      itemBuilder: (ctx, idx) {
                        final f = filtered[idx];
                        final showCat = idx == 0 || filtered[idx - 1].categoryKo != f.categoryKo;
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (showCat)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(8, 10, 8, 4),
                                child: Text(isKo ? f.categoryKo : f.categoryEn,
                                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.of(ctx))),
                              ),
                            ListTile(
                              dense: true,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              title: Row(children: [
                                Text(f.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(f.syntax,
                                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant, fontFamily: 'monospace'),
                                      overflow: TextOverflow.ellipsis),
                                ),
                              ]),
                              subtitle: Text(isKo ? f.descKo : f.descEn, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                              onTap: () => Navigator.of(ctx).pop(f),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          ),
        );
        return compact ? panel : Center(child: panel);
      },
    );
    if (picked == null || !mounted) return;
    final String cur = _xlsxFormulaCtrl.text;
    final String insert = cur.trim().isEmpty ? '=${picked.name}(' : '${picked.name}(';
    final sel = _xlsxFormulaCtrl.selection;
    if (cur.trim().isEmpty || !sel.isValid) {
      final next = cur.trim().isEmpty ? insert : '$cur$insert';
      _xlsxFormulaCtrl.value = TextEditingValue(text: next, selection: TextSelection.collapsed(offset: next.length));
    } else {
      final next = cur.replaceRange(sel.start, sel.end, insert);
      _xlsxFormulaCtrl.value = TextEditingValue(text: next, selection: TextSelection.collapsed(offset: sel.start + insert.length));
    }
    _xlsxFormulaFocus.requestFocus();
  }

  Widget _buildXlsxFormulaBar(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final editor = _xlsxEditor;
    final bool isFormula = editor?.isFormulaCell(_docPage, _xlsxEditRow, _xlsxEditCol) ?? false;
    final String preview = isFormula ? (editor?.getCellDisplayValue(_docPage, _xlsxEditRow, _xlsxEditCol) ?? '') : '';
    final String badgeText = _xlsxSelectionRange.contains(':') ? _xlsxSelectionRange : _xlsxEditAddress;
    return Material(
      color: isDark ? cs.surfaceContainer : const Color(0xFFF6F7F9),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // 셀 번호 배지 (시그니처 색 대신 무채색 검은 글씨)
                Container(
                  constraints: const BoxConstraints(minWidth: 44),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: isDark ? cs.surfaceContainerHighest : const Color(0xFFE9EBEF),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    badgeText,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: cs.onSurface),
                  ),
                ),
                const SizedBox(width: 4),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: _showXlsxFunctionPicker,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    decoration: BoxDecoration(
                      color: isDark ? cs.surfaceContainerHigh : Colors.white,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: cs.outlineVariant),
                    ),
                    child: Text('fx', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, fontStyle: FontStyle.italic, color: cs.onSurface)),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: TextField(
                    controller: _xlsxFormulaCtrl,
                    focusNode: _xlsxFormulaFocus,
                    keyboardType: TextInputType.multiline,
                    minLines: 1,
                    maxLines: 4,
                    style: TextStyle(fontSize: 14, color: cs.onSurface),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: isDark ? cs.surfaceContainerHigh : Colors.white,
                      hintText: _tr('값 또는 =수식 입력', 'Value or =formula', '输入值或 =公式', '値または =数式を入力'),
                      hintStyle: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: cs.outlineVariant)),
                      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: cs.outlineVariant)),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.backspace_outlined, size: 19, color: cs.onSurfaceVariant),
                  tooltip: _tr('셀 비우기', 'Clear cell', '清空单元格', 'セルをクリア'),
                  onPressed: () {
                    _xlsxFormulaCtrl.clear();
                    unawaited(_applyXlsxCellEdit());
                  },
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.check_rounded, size: 22, color: cs.onSurface),
                  tooltip: _tr('적용', 'Apply', '应用', '適用'),
                  onPressed: () => _applyXlsxCellEdit(),
                ),
              ],
            ),
          ),
          if (isFormula && preview.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 5),
              child: Text(
                '${_tr('계산 결과', 'Result', '计算结果', '計算結果')}: $preview',
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.6)),
        ],
      ),
    );
  }

  /// 엑셀 서식 편집 도구 막대 (볼드·기울임·밑줄·글자 크기·글자 색·배경 색·정렬)
  Widget _buildXlsxFormatBar(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    Widget fmtBtn({required Widget icon, required String tooltip, required bool active, required VoidCallback onTap}) {
      return Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Container(
            width: 36,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? AppColors.of(context).withValues(alpha: 0.18) : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: icon,
          ),
        ),
      );
    }

    return Material(
      color: isDark ? cs.surfaceContainerLow : Colors.white,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 42,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  fmtBtn(
                    icon: Icon(Icons.format_bold_rounded, size: 20, color: _xlsxBold ? AppColors.of(context) : cs.onSurface),
                    tooltip: _tr('볼드체', 'Bold', '粗体', '太字'),
                    active: _xlsxBold,
                    onTap: () {
                      setState(() => _xlsxSubPanel = null);
                      unawaited(_applyXlsxCellFormat(bold: !_xlsxBold));
                    },
                  ),
                  fmtBtn(
                    icon: Icon(Icons.format_italic_rounded, size: 20, color: _xlsxItalic ? AppColors.of(context) : cs.onSurface),
                    tooltip: _tr('기울임', 'Italic', '斜体', '斜体'),
                    active: _xlsxItalic,
                    onTap: () {
                      setState(() => _xlsxSubPanel = null);
                      unawaited(_applyXlsxCellFormat(italic: !_xlsxItalic));
                    },
                  ),
                  fmtBtn(
                    icon: Icon(Icons.format_underlined_rounded, size: 20, color: _xlsxUnderline ? AppColors.of(context) : cs.onSurface),
                    tooltip: _tr('밑줄', 'Underline', '下划线', '下線'),
                    active: _xlsxUnderline,
                    onTap: () {
                      setState(() => _xlsxSubPanel = null);
                      unawaited(_applyXlsxCellFormat(underline: !_xlsxUnderline));
                    },
                  ),
                  const SizedBox(width: 2),
                  fmtBtn(
                    icon: Text('$_xlsxFontSizePt', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: _xlsxSubPanel == 'size' ? AppColors.of(context) : cs.onSurface)),
                    tooltip: _tr('글자 크기', 'Font size', '字号', '文字サイズ'),
                    active: _xlsxSubPanel == 'size',
                    onTap: () => setState(() => _xlsxSubPanel = _xlsxSubPanel == 'size' ? null : 'size'),
                  ),
                  fmtBtn(
                    icon: _hwpTextColorBarIcon(cs.onSurface, _xlsxTextColor),
                    tooltip: _tr('글자 색', 'Text color', '文字颜色', '文字色'),
                    active: _xlsxSubPanel == 'color',
                    onTap: () => setState(() => _xlsxSubPanel = _xlsxSubPanel == 'color' ? null : 'color'),
                  ),
                  fmtBtn(
                    icon: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.format_color_fill_rounded, size: 17, color: cs.onSurface),
                        Container(
                          width: 16,
                          height: 3,
                          decoration: BoxDecoration(
                            color: _xlsxBgColor ?? Colors.transparent,
                            border: _xlsxBgColor == null ? Border.all(color: cs.outlineVariant, width: 0.7) : null,
                            borderRadius: BorderRadius.circular(1),
                          ),
                        ),
                      ],
                    ),
                    tooltip: _tr('배경 색', 'Fill color', '背景色', '背景色'),
                    active: _xlsxSubPanel == 'bg',
                    onTap: () => setState(() => _xlsxSubPanel = _xlsxSubPanel == 'bg' ? null : 'bg'),
                  ),
                  VerticalDivider(width: 14, indent: 10, endIndent: 10, color: cs.outlineVariant),
                  fmtBtn(
                    icon: Icon(Icons.format_align_left_rounded, size: 19, color: _xlsxAlign == 'left' ? AppColors.of(context) : cs.onSurface),
                    tooltip: _tr('왼쪽 정렬', 'Align left', '左对齐', '左揃え'),
                    active: _xlsxAlign == 'left',
                    onTap: () {
                      setState(() => _xlsxSubPanel = null);
                      unawaited(_applyXlsxCellFormat(align: 'left'));
                    },
                  ),
                  fmtBtn(
                    icon: Icon(Icons.format_align_center_rounded, size: 19, color: _xlsxAlign == 'center' ? AppColors.of(context) : cs.onSurface),
                    tooltip: _tr('가운데 정렬', 'Align center', '居中对齐', '中央揃え'),
                    active: _xlsxAlign == 'center',
                    onTap: () {
                      setState(() => _xlsxSubPanel = null);
                      unawaited(_applyXlsxCellFormat(align: 'center'));
                    },
                  ),
                  fmtBtn(
                    icon: Icon(Icons.format_align_right_rounded, size: 19, color: _xlsxAlign == 'right' ? AppColors.of(context) : cs.onSurface),
                    tooltip: _tr('오른쪽 정렬', 'Align right', '右对齐', '右揃え'),
                    active: _xlsxAlign == 'right',
                    onTap: () {
                      setState(() => _xlsxSubPanel = null);
                      unawaited(_applyXlsxCellFormat(align: 'right'));
                    },
                  ),
                ],
              ),
            ),
          ),
          if (_xlsxSubPanel == 'size')
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                children: [
                  for (final pt in _xlsxFontSizeOptions)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text('$pt', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                        selected: pt == _xlsxFontSizePt,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) {
                          setState(() => _xlsxSubPanel = null);
                          unawaited(_applyXlsxCellFormat(fontSizePt: pt));
                        },
                      ),
                    ),
                ],
              ),
            ),
          if (_xlsxSubPanel == 'color')
            SizedBox(
              height: 42,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                children: [
                  for (final col in _hwpTextColorOptions)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: GestureDetector(
                        onTap: () {
                          setState(() => _xlsxSubPanel = null);
                          unawaited(_applyXlsxCellFormat(textColorHex: _colorToHex(col)));
                        },
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: col,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: col.toARGB32() == _xlsxTextColor.toARGB32() ? AppColors.of(context) : cs.outlineVariant,
                              width: col.toARGB32() == _xlsxTextColor.toARGB32() ? 2.5 : 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          if (_xlsxSubPanel == 'bg')
            SizedBox(
              height: 42,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: GestureDetector(
                      onTap: () {
                        setState(() => _xlsxSubPanel = null);
                        unawaited(_applyXlsxCellFormat(clearBg: true));
                      },
                      child: Container(
                        width: 28,
                        height: 28,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                          border: Border.all(color: _xlsxBgColor == null ? AppColors.of(context) : cs.outlineVariant, width: _xlsxBgColor == null ? 2.5 : 1),
                        ),
                        child: const Icon(Icons.block_rounded, size: 15, color: Colors.black54),
                      ),
                    ),
                  ),
                  for (final col in _xlsxFillColorOptions)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: GestureDetector(
                        onTap: () {
                          setState(() => _xlsxSubPanel = null);
                          unawaited(_applyXlsxCellFormat(bgColorHex: _colorToHex(col)));
                        },
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: col,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: _xlsxBgColor?.toARGB32() == col.toARGB32() ? AppColors.of(context) : cs.outlineVariant,
                              width: _xlsxBgColor?.toARGB32() == col.toARGB32() ? 2.5 : 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.6)),
        ],
      ),
    );
  }

  /// Excel has a two-dimensional viewport. Do not wrap it in the book reader's
  /// InteractiveViewer, page-swipe recognizers, tap zones or annotation layers.
  Widget _buildSpreadsheetReader(bool isLandscape) {
    return PopScope(
      canPop: !_findOpen && !_isXlsxEditMode,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_findOpen) {
          _closeFind();
        } else if (_isXlsxEditMode) {
          unawaited(_cancelXlsxEditMode());
        }
      },
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: _getBgColor(),
        body: SafeArea(
          top: false,
          child: Column(
            key: _epubBodyKey,
            children: [
              if (_findOpen)
                FindInFileBar(
                  onSearch: _hwpController.search,
                  onGoto: _hwpController.showSearchResult,
                  onClose: _closeFind,
                  tr: _tr,
                )
              else if (_isXlsxEditMode)
                Material(
                  color: Colors.black87,
                  child: SafeArea(
                    bottom: false,
                    child: SizedBox(
                      height: 48,
                      child: Row(children: [
                        IconButton(
                          icon: const Icon(Icons.close, color: Colors.white, size: 21),
                          tooltip: _tr('취소', 'Cancel', '取消', 'キャンセル'),
                          onPressed: _xlsxSaving ? null : () => _cancelXlsxEditMode(),
                        ),
                        Expanded(
                          child: Text(
                            _tr('엑셀 편집', 'Edit Sheet', '编辑表格', 'シート編集'),
                            style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        IconButton(
                          icon: Icon(Icons.undo_rounded, color: (_xlsxEditor?.canUndo ?? false) ? Colors.white : Colors.white38, size: 21),
                          tooltip: _tr('되돌리기', 'Undo', '撤销', '元に戻す'),
                          onPressed: (_xlsxEditor?.canUndo ?? false) && !_xlsxSaving ? _undoXlsxEdit : null,
                        ),
                        IconButton(
                          icon: Icon(Icons.redo_rounded, color: (_xlsxEditor?.canRedo ?? false) ? Colors.white : Colors.white38, size: 21),
                          tooltip: _tr('다시 실행', 'Redo', '重做', 'やり直す'),
                          onPressed: (_xlsxEditor?.canRedo ?? false) && !_xlsxSaving ? _redoXlsxEdit : null,
                        ),
                        TextButton(
                          onPressed: _xlsxSaving ? null : _saveXlsxEdits,
                          child: _xlsxSaving
                              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : Text(_tr('저장', 'Save', '保存', '保存'),
                                  style: TextStyle(color: AppColors.signature, fontWeight: FontWeight.w800, fontSize: 15)),
                        ),
                        const SizedBox(width: 4),
                      ]),
                    ),
                  ),
                )
              else
                Material(
                  color: Colors.black87,
                  child: SafeArea(
                    bottom: false,
                    child: SizedBox(
                      height: 48,
                      child: Row(children: [
                        IconButton(
                          icon: const Icon(Icons.arrow_back, color: Colors.white, size: 20),
                          onPressed: () => Navigator.maybePop(context),
                        ),
                        Expanded(child: Text(widget.bookTitle,
                            style: const TextStyle(color: Colors.white, fontSize: 14),
                            overflow: TextOverflow.ellipsis, maxLines: 1)),
                        if (_canXlsxEdit)
                          IconButton(
                            icon: const Icon(Icons.edit_note_rounded, color: Colors.white, size: 23),
                            tooltip: _tr('편집', 'Edit', '编辑', '編集'),
                            onPressed: _docPageCount > 0 ? _enterXlsxEditMode : null,
                          ),
                        IconButton(
                          icon: const Icon(Icons.search, color: Colors.white, size: 21),
                          tooltip: _tr('파일 내 단어 검색', 'Find in File', '在文件中查找', 'ファイル内検索'),
                          onPressed: _docPageCount > 0 ? () => setState(() => _findOpen = true) : null,
                        ),
                        const SizedBox(width: 4),
                      ]),
                    ),
                  ),
                ),
              // 상단 시트 막대 (이상한 경계선 제거, 깔끔한 흰 배경 + 연한 회색 단추)
              Material(
                color: Theme.of(context).brightness == Brightness.dark ? Theme.of(context).colorScheme.surface : Colors.white,
                child: SpreadsheetTabBar(
                  names: [for (final chapter in _chapters) chapter.title],
                  selectedIndex: _docPage,
                  onSelected: (index) async {
                    if (_isXlsxEditMode && _xlsxEditor != null) {
                      await _applyXlsxCellEdit(reload: false);
                      await _hwpController.selectSheet(index);
                      if (!mounted) return;
                      final resolved = _xlsxEditor!.resolveSelection(index, 1, 1);
                      setState(() {
                        _xlsxEditRow = resolved.$1;
                        _xlsxEditCol = resolved.$2;
                        _xlsxEditAddress = resolved.$3;
                        _xlsxSelectionRange = resolved.$4;
                        _xlsxFormulaCtrl.text = _xlsxEditor!.getCellInputText(index, resolved.$1, resolved.$2);
                        _syncXlsxFormatState(index, resolved.$1, resolved.$2);
                      });
                      await _hwpController.selectSpreadsheetCell(_xlsxSelectionRange);
                    } else {
                      await _hwpController.selectSheet(index);
                    }
                  },
                  atBottom: false,
                ),
              ),
              if (_isXlsxEditMode) _buildXlsxFormulaBar(context),
              if (_isXlsxEditMode) _buildXlsxFormatBar(context),
              Expanded(
                child: AfterRouteTransition(
                  builder: (_) => UiUnscale(child: _buildDocumentViewer(isLandscape)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _uiScale = UiScale.of(context);
    _resetZoomOnRotate(context);
    final double _slideKbNow = _isHwpEditMode && !_pageModeScroll ? MediaQuery.viewInsetsOf(context).bottom : 0.0;
    if (_lastSlideEditKb > 0 && _slideKbNow <= 0) {
      final double s = _epubZoomController.value.getMaxScaleOnAxis();
      if ((s - 1.0).abs() <= 0.03 && !_sameMatrix(_epubZoomController.value, Matrix4.identity())) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && (_epubZoomController.value.getMaxScaleOnAxis() - 1.0).abs() <= 0.03) {
            _epubZoomController.value = Matrix4.identity();
          }
        });
      }
    }
    _lastSlideEditKb = _slideKbNow;
    // 메뉴를 띄운 동안에는 상태표시줄도 함께 보임
    SystemBars.viewerStatus(_showControls);
    if (_isLoading) {
      return Scaffold(body: FileLoadingView(label: _tr('파일 여는 중…', 'Opening file…', '正在打开文件', 'ファイルを開いています')));
    }

    // 키보드(페이지 이동 창 등)가 올라올 때 화면 전체가 매 프레임 다시 그려지지 않도록 필요한 값만 구독
    final screenSize = MediaQuery.sizeOf(context);
    final bottomPadding = MediaQuery.viewPaddingOf(context).bottom;
    final bool isLandscape = screenSize.width > screenSize.height;
    if (_isSpreadsheet) return _buildSpreadsheetReader(isLandscape);
    final EpubSpread spreadSetting =
        _spreadFor(isLandscape) ? EpubSpread.always : EpubSpread.none;

    final String epubViewerKey =
        '${_activeFilePath}_${spreadSetting}_${_epubBgTheme}_${_pageModeScroll ? 'scroll' : 'page'}_$_epubViewerGeneration';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_isOfflineDocument) _startEpubLoadWatchdog(epubViewerKey);
    });

    // 쪽 뒤 바탕: 한글·워드·TXT는 뷰어 배경 설정(라이트=흰색, 다크=검은색),
    // PPT·엑셀은 앱 테마(라이트=흰색, 다크·밝은 다크=검은색), EPUB은 책 배경색 그대로
    final bgColor = (_isWordOrHwp || _isTxt)
        ? viewerThemeBackdrop(_epubBgTheme)
        : (_isPresentation || _isSpreadsheet)
            ? viewerBackdrop(context)
            : _getBgColor();

    return PopScope(
      canPop: !_slideShow && !_findOpen && !_isHwpEditMode && !_isMemoMode,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_isHwpEditMode) {
          unawaited(_cancelHwpEditMode());
          return;
        }
        if (_isMemoMode) {
          unawaited(() async {
            await _cancelMemoSession();
            if (mounted) Navigator.of(context).pop();
          }());
          return;
        }
        if (!didPop && _findOpen) {
          _closeFind(); // 뒤로 가기: 검색만 닫음
          return;
        }
        if (!didPop && _slideShow) {
          _endSlideShow(); // 뒤로 가기: 슬라이드 쇼만 끝냄
          return;
        }
      },
      child: _withDocComfort(Scaffold(
      // 페이지 이동 창의 키보드가 올라와도 뒤의 책 화면은 줄이지 않는다 (줄어드는 동안 버벅임)
      resizeToAvoidBottomInset: false,
      key: _scaffoldKey,
      backgroundColor: _slideShow ? Colors.black : ((!_isEpub && !_isSpreadsheet) ? kViewerGapColor : bgColor),
      onDrawerChanged: (open) {
        if (!open && _tocFreeze != null) {
          // 닫히는 움직임이 끝난 뒤 실제 화면으로
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() => _tocFreeze = null);
          });
        }
      },
      // TXT·PPT는 목차 없음. 화면 왼쪽 끝을 밀어 목차가 열리지 않게 (목차는 위 단추로만)
      drawerEnableOpenDragGesture: false,
      drawer: _isTxt || _isPresentation ? null : Drawer(
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.all(16.0),
                child: Text(_tr('목차', 'Contents', '目录', '目次'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              ),
              const Divider(height: 1),
              Expanded(
                child: ValueListenableBuilder<double?>(
                  valueListenable: _outlineProgress,
                  builder: (context, outlineProgress, _) => outlineProgress != null
                    ? OutlineProgressView(
                        progress: outlineProgress,
                        label: _tr('목차 만드는 중', 'Building contents', '正在生成目录', '目次を作成中'),
                        hint: _tr('처음 한 번만 만들고, 다음부터는 바로 보여요', 'Only the first time — next time it opens instantly', '仅首次生成，下次直接显示', '初回のみ作成し、次回からはすぐ表示されます'),
                      )
                    : _chapters.isEmpty
                        ? NoTocView(label: _tr('표시할 목차가 없어요', 'No contents to show', '没有可显示的目录', '表示できる目次がありません'))
                        : ListView.builder(
                  itemCount: _chapters.length,
                  itemBuilder: (context, index) {
                    final chapter = _chapters[index];
                    final int level = index < _chapterLevels.length ? _chapterLevels[index] : 1;
                    return ListTile(
                      // 제목 단계만큼 들여쓰기, 큰 제목은 굵게
                      contentPadding: EdgeInsets.only(left: 16.0 + (level - 1).clamp(0, 4) * 18.0, right: 16),
                      title: Text(
                        chapter.title.trim(),
                        style: _chapterLevels.isEmpty
                            ? null
                            : TextStyle(
                                fontSize: level <= 1 ? 15.5 : 14,
                                fontWeight: level <= 1 ? FontWeight.w700 : FontWeight.w400,
                              ),
                      ),
                      // 목차 항목이 있는 쪽 번호
                      trailing: _chapterLevels.isEmpty
                          ? null
                          : Text(
                              '${(int.tryParse(chapter.href.split(':').last) ?? 0) + 1}',
                              style: TextStyle(fontSize: 12.5, color: Theme.of(context).colorScheme.onSurfaceVariant),
                            ),
                      onTap: () {
                        Navigator.pop(context);
                        _readerDisplay(chapter.href);
                        if (_showControls) _toggleControls();
                      },
                    );
                  },
                )),
              ),
            ],
          ),
        ),
      ),
      body: Stack(
          key: _epubBodyKey,
          fit: StackFit.expand,
          children: [
            // 종이색: 화면 전체에 종이 질감
            if (_isPaperTheme)
              const Positioned.fill(
                child: IgnorePointer(
                  child: Image(image: AssetImage('assets/textures/paper.jpg'), fit: BoxFit.cover, gaplessPlayback: true),
                ),
              ),
            // 뷰어 본문 (EPUB 제외: 상단·하단 카메라/내비게이션 영역까지 페이지 표시 + 상단바 내려올 때 페이지도 함께 내려옴)
            Positioned.fill(
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(
                  end: (!_slideShow && !_isEpub && !_isSpreadsheet && (_showControls || _findOpen))
                      ? ((MediaQuery.paddingOf(context).top > 0 ? MediaQuery.paddingOf(context).top : SystemBars.stableTop(context)) + 48.0)
                      : 0.0,
                ),
                duration: Anim.ms(145),
                curve: Curves.easeOutCubic,
                builder: (_, dy, child) => dy == 0.0 ? child! : Transform.translate(offset: Offset(0, dy), child: child),
                child: Padding(
                  padding: _slideShow
                      ? EdgeInsets.zero
                      : (_isEpub
                          ? EdgeInsets.only(top: _readerTextTop, bottom: (bottomPadding > 0 ? bottomPadding : 8.0) + 20.0)
                          : (_isSpreadsheet
                              ? EdgeInsets.only(top: 12.0, bottom: (bottomPadding > 0 ? bottomPadding : 8.0) + 20.0)
                              : EdgeInsets.zero)),
                  child: IgnorePointer(
                  key: _epubViewRectKey,
                  ignoring: (_isMemoMode && (_isStylusDown || _allowFingerDrawing)),
                  child: Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: (event) {
                      _swipeTrackDown(event);
                      _handlePointerDown(event);
                    },
                    onPointerMove: (event) {
                      _swipeTrackMove(event);
                    },
                    onPointerUp: (event) {
                      _swipeTrackUp(event);
                      _handlePointerUp(event, screenSize);
                    },
                    onPointerCancel: (event) {
                      if (_tapPointers > 0) _tapPointers--;
                      if (_tapPointers == 0) {
                        _pointerDownPosition = null;
                        _pointerDownTime = null;
                      }
                      _swipeTrackUp(event, cancelled: true);
                      if (_isStylusDown) {
                        setState(() => _isStylusDown = false);
                      }
                    },
                    child: _curlStage(
                      InteractiveViewer(
                      transformationController: _epubZoomController,
                      // 문서 스크롤 보기는 목록이 직접 확대·이동을 맡음 (겹치면 확대가 잘 안 됨)
                      // 메모 중에도 (손으로 그리기가 아니면) 손가락으로 확대한 쪽을 옮김 (삼성 노트처럼: 펜은 쓰고 손가락은 움직임)
                      boundaryMargin: _isHwpEditMode
                          ? ((_epubZoomScale - 1.0).abs() <= 0.03 && MediaQuery.viewInsetsOf(context).bottom > 0
                              ? EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom + 96.0)
                              : EdgeInsets.fromLTRB(260, 260, 260, math.max(260.0, MediaQuery.viewInsetsOf(context).bottom + 96.0)))
                          : (_epubZoomScale < 0.98 ? const EdgeInsets.all(220) : EdgeInsets.zero),
                      panEnabled: !_isSpreadsheet && !_docScrollActive && !_docHandleDragging && (!_isMemoMode || !_allowFingerDrawing) && (_epubZoomScale > 1.03 || _epubZoomScale < 0.98 || (_isHwpEditMode && !_hwpHasSelection && MediaQuery.viewInsetsOf(context).bottom > 0)),
                      scaleEnabled: !_isSpreadsheet && !(_pageModeScroll && _isOfflineDocument) && (!_isMemoMode || !_allowFingerDrawing),
                      minScale: 0.6,
                      maxScale: 4.5,
                      onInteractionStart: (_) {
                        // 확대/이동 제스처가 터치를 가져가면 WebView는 스와이프를 받지 못함
                        _swipeScaleStarted = true;
                      },
                      onInteractionUpdate: (_) {
                        final s = _epubZoomController.value.getMaxScaleOnAxis();
                        if ((s - _epubZoomScale).abs() > 0.02) {
                          if (_docSel.active && !_docCopyScrolling) _docCopyScrolling = true;
                          _docCopyScrollHideTimer?.cancel();
                          _docCopyScrollHideTimer = Timer(const Duration(milliseconds: 200), () {
                            if (mounted && _docCopyScrolling) setState(() => _docCopyScrolling = false);
                          });
                          setState(() => _epubZoomScale = s);
                        }
                      },
                      onInteractionEnd: (_) {
                        final s = _epubZoomController.value.getMaxScaleOnAxis();
                        final double kb = MediaQuery.viewInsetsOf(context).bottom;
                        if (s > 0.97 && s < 1.03) {
                          if (_isHwpEditMode && kb > 0) {
                            final t = _epubZoomController.value.getTranslation();
                            final double clampedY = t.y.clamp(-(kb + 96.0), 0.0).toDouble();
                            _epubZoomController.value = Matrix4.translationValues(0.0, clampedY, 0.0);
                          } else {
                            _epubZoomController.value = Matrix4.identity();
                          }
                          if (_epubZoomScale != 1.0) {
                            setState(() => _epubZoomScale = 1.0);
                          }
                        } else if ((s - _epubZoomScale).abs() > 0.01) {
                          setState(() => _epubZoomScale = s);
                        }
                      },
                      child: RawGestureDetector(
                        behavior: HitTestBehavior.translucent,
                        // 빠르게 튕기는 스와이프는 WebView보다 먼저 Flutter가 받아 직접 페이지를 넘긴다.
                        // 손가락 한 개일 때만 (두 손가락이면 확대·축소가 가져가게), 스크롤 모드에서는 쓰지 않음
                        gestures: {
                          if (_swipeFlutterOwned && !_pageModeScroll && !_docSel.active && !_docPressSelecting && !_editBlockSwipe && !WordSelectionLayer.locked)
                            _OneFingerHorizontalDrag: GestureRecognizerFactoryWithHandlers<_OneFingerHorizontalDrag>(
                              () => _OneFingerHorizontalDrag(),
                              (r) => r
                                ..onStart = _onFlickStart
                                ..onUpdate = _onFlickUpdate
                                ..onEnd = _onFlickEnd,
                            ),
                        },
                        child: AfterRouteTransition(builder: (_) => UiUnscale(child: _isOfflineDocument ? _buildDocumentViewer(isLandscape) : Stack(fit: StackFit.expand, children: [
// 목차를 여닫는 동안에는 책 화면(WebView)을 잠시 그림으로 바꿔 끊김 없이
Offstage(offstage: _tocFreeze != null, child: EpubViewer(
                          key: ValueKey(epubViewerKey),
                          epubController: _epubController,
                    epubSource: EpubSource.fromFile(File(_activeFilePath)),
                    // 프로젝트에 포함한 EPUB 뷰어(vendor)는 안드로이드에서 같은 출처의 https 주소로
                    // 장(chapter)을 필요할 때마다 파일에서 읽어 보여 준다 (책 전체를 한 번에 넘기지 않음)
                    useLocalServer: true,
                    initialCfi: _initialCfi,
                    onEpubLoaded: () {
                      if (mounted && !_epubDisplayed) setState(() => _epubDisplayed = true);
                      _epubDisplayed = true;
                      _epubController.setSwipeReversed(_isMangaRtlMode);
                      _epubController.setSwipeEnabled(_useSwipeTurn && !_pageModeScroll && !_curlOn);
                      _epubLoadWatchdog?.cancel();
                    },
                    onLoadError: (error) => _handleEpubLoadError(error.message),
                    displaySettings: EpubDisplaySettings(
                      // 스크롤 모드: 장을 이어 붙여 세로로 / 그 외: 쪽 넘김
                      flow: _pageModeScroll ? EpubFlow.scrolled : EpubFlow.paginated,
                      snap: !_pageModeScroll,
                      spread: spreadSetting,
                      fontSize: _fontSize,
                      theme: _buildTheme(),
                    ),
                    // 글을 길게 눌러 고르면: 휴대폰 기본 메뉴(복사 | 모두 선택 | 공유)와 형광펜 칠하기
                    // 휴대폰 기본 메뉴는 기기마다 'false'·'앱 관리' 같은 엉뚱한 항목이 섞여 나와서 직접 만든 메뉴만 씀
                    selectionContextMenu: EpubContextMenu(
                      hideDefaultSystemItems: true,
                      items: [
                        EpubContextMenuItem(
                          id: 2,
                          title: _tr('복사', 'Copy', '复制', 'コピー'),
                          action: () {
                            final t = _selectedText;
                            _clearEpubSelection();
                            copyText(context, t, _tr);
                          },
                        ),
                        EpubContextMenuItem(
                          id: 3,
                          title: _tr('모두 선택', 'Select all', '全选', 'すべて選択'),
                          action: () => _epubSelectAllPage(),
                        ),
                        EpubContextMenuItem(
                          id: 4,
                          title: _tr('공유', 'Share', '分享', '共有'),
                          action: () {
                            final t = _selectedText;
                            _clearEpubSelection();
                            shareText(t);
                          },
                        ),
                        EpubContextMenuItem(
                          id: 1,
                          title: _tr('형광펜 칠하기', 'Highlight', '荧光笔', 'マーカー'),
                          action: () {
                            if (_selectedCfiRange != null) {
                              _epubController.addHighlight(
                                cfi: _selectedCfiRange!,
                                color: Colors.amber,
                              );
                            }
                            _clearEpubSelection();
                          },
                        ),
                      ],
                    ),
                    onChaptersLoaded: (chapters) {
                      setState(() => _chapters = chapters);
                      if (!_hasRestoredInitialPosition) {
                        _hasRestoredInitialPosition = true;
                        if (_initialCfi != null && _initialCfi!.isNotEmpty) {
                          Future.delayed(const Duration(milliseconds: 150), () {
                            _epubController.display(cfi: _initialCfi!);
                          });
                        } else if (_progress > 0.01) {
                          Future.delayed(const Duration(milliseconds: 150), () {
                            _readerProgress(_progress);
                          });
                        }
                      }
                    },
                    onTextSelected: (epubTextSelection) {
                      _selectedCfiRange = epubTextSelection.selectionCfi;
                      _selectedText = epubTextSelection.selectedText;
                      _hasTextSelection = true;
                      final t = epubTextSelection.selectedText.trim();
                      if (mounted && t.isNotEmpty) {
                        final size = MediaQuery.sizeOf(context);
                        _pageBar.show(
                          context,
                          Offset(size.width / 2, MediaQuery.paddingOf(context).top + 96),
                          tr: _tr,
                          onCopy: () {
                            final s = _selectedText;
                            _clearEpubSelection();
                            copyText(context, s, _tr);
                          },
                          onSelectAll: () => _epubSelectAllPage(),
                          onShare: () {
                            final s = _selectedText;
                            _clearEpubSelection();
                            shareText(s);
                          },
                        );
                      }
                    },
                    onSelectionChanging: () {
                      _pageBar.hide();
                    },
                    onDeselection: () {
                      _hasTextSelection = false;
                      _pageBar.hide();
                    },
                    onScrollMetrics: (top, height, client) => _epubScrollMetrics.value = [top, height, client],
                    onChapterEdge: (atStart, atEnd, first, last) {
                      if (!mounted) return;
                      if (atStart != _chAtStart || atEnd != _chAtEnd || first != _chFirst || last != _chLast) {
                        setState(() {
                          _chAtStart = atStart;
                          _chAtEnd = atEnd;
                          _chFirst = first;
                          _chLast = last;
                        });
                      }
                    },
                    onRelocated: (value) async {
                      if (!_epubDisplayed && mounted) setState(() => _epubDisplayed = true);
                      if (!_pageModeScroll) _hasTextSelection = false;
                      final waiter = _relocateWaiter;
                      if (waiter != null && !waiter.isCompleted) waiter.complete();
                      if (!_hasRestoredInitialPosition &&
                          _initialCfi != null &&
                          value.progress < 0.01 &&
                          _progress > 0.05) {
                        return;
                      }
                      _hasRestoredInitialPosition = true;
                      if (value.startCfi != _currentCfi) _onPositionChanging();
                      _currentCfi = value.startCfi;
                      if (!_book.busy) _scheduleIdleShot();
                      _epubAtStart = value.atStart;
                      _epubAtEnd = value.atEnd;
                      final double clampedProg = value.progress.clamp(0.0, 1.0).toDouble();
                      final String newLocKey = _computeLocationKey(value.startCfi, clampedProg);

                      StorageService.saveLastPosition(widget.filePath, value.startCfi);
                      StorageService.saveProgress(widget.filePath, clampedProg);
                      StorageService.savePageLabel(widget.filePath, _progressPageLabel(clampedProg));

                      // 페이지 이동 시 해당 페이지(CFI)에 저장된 필기만 불러와서 표시 (보기 방식·화면 방향별)
                      final String memoKey = _memoKeyFor(newLocKey);
                      final int memoSeq = ++_memoLoadSeq;
                      final Future<List<MemoStroke>> load = _getMemo(memoKey);
                      _memoLoading = load;
                      final pageStrokes = await load;
                      if (mounted && memoSeq == _memoLoadSeq) {
                        setState(() {
                          _epubSinglePage = _chapters.length <= 1 && value.chapterTotalPages == 1;
                          _epubLocated = true;
                          _progress = clampedProg;
                          _memoBase = newLocKey;
                          _currentPageLocationKey = memoKey;
                          _memoStrokes = pageStrokes;
                          _activeStrokePoints.clear();
                        });
                      }
                    },
                    )),
                          if (_tocFreeze != null)
                            Positioned.fill(child: IgnorePointer(child: Image.memory(_tocFreeze!, fit: BoxFit.fill, gaplessPlayback: true))),
                          // 스크롤 보기: 오른쪽 회색 막대 (끌면 장 안에서 바로 이동)
                          if (_pageModeScroll && _tocFreeze == null && _epubDisplayed)
                            Positioned.fill(
                              child: ValueListenableBuilder<List<double>>(
                                valueListenable: _epubScrollMetrics,
                                builder: (context, m, _) {
                                  final double top = m[0], height = m[1], client = m[2];
                                  if (height <= client + 1 || client <= 0) return const SizedBox.shrink();
                                  return ScrollThumbBar(
                                    // 세피아: 종이 질감 위에서도 잘 보이게 진한 갈색
                                    color: _isPaperTheme ? const Color(0xFF6B4A22) : null,
                                    ratio: top / (height - client),
                                    viewFraction: client / height,
                                    onDragRatio: (r) {
                                      _epubScrollMetrics.value = [r * (height - client), height, client];
                                      _epubController.scrollToRatio(r);
                                    },
                                  );
                                },
                              ),
                            ),
                          // 처음 열 때: 돌아가는 원 + '파일 여는 중'
                          if (!_epubDisplayed)
                            Positioned.fill(
                              child: IgnorePointer(
                                // 종이색: 단색으로 덮지 않고 뒤의 종이 질감이 그대로 보이게
                                child: ColoredBox(
                                  color: _isPaperTheme ? Colors.transparent : _getBgColor(),
                                  child: FileLoadingView(label: _tr('파일 여는 중…', 'Opening file…', '正在打开文件', 'ファイルを開いています'), background: _getBgColor()),
                                ),
                              ),
                            ),
                        ]))),
                      ),
                    ),
                    ),
                  ),
                ),
              ),
              ),
            ),

            // S펜 전용 페이지별 필기/지우개 오버레이 (EagerStylusPanGestureRecognizer로 S펜 이동 시 화면 움직임 100% 차단 + 손가락은 페이지 스와이프)
            // (저장된 메모는 책 화면 안(넘기는 종이 밑)에 그림: 쪽을 넘길 때 새 쪽 메모가 미리 보이지 않게)
            if (_isMemoMode && !_slideShow)
              Positioned.fill(
                child: KeyedSubtree(
                  key: _memoLayerKey,
                  child: LayoutBuilder(
                  builder: (context, constraints) {
                    final double drawWidth = constraints.maxWidth;
                    final double drawHeight = constraints.maxHeight;
                    return StylusOnlyDrawingLayer(
                      enabled: _isMemoMode,
                      allowTouch: _allowFingerDrawing,
                      passThroughTouch: true,
                      onStylusDown: (event) {
                        if (!_isStylusDown) {
                          setState(() => _isStylusDown = true);
                        }
                        final bool useEraser =
                            _isEraserMode || event.kind == PointerDeviceKind.invertedStylus;
                        // 한글·워드 스크롤 보기: 쪽 자리를 다시 받아 쪽에 붙여 씀
                        if (_docVertical) {
                          final pos = event.localPosition;
                          _lastEraserPos = null;
                          _scrollSlotsLoad = _refreshScrollSlots();
                          if (useEraser) {
                            _scrollSlotsLoad!.then((_) {
                              if (mounted && _isStylusDown) _eraseScrollAt(pos);
                            });
                          } else {
                            setState(() => _activeStrokePoints
                              ..clear()
                              ..add(pos));
                          }
                          return;
                        }
                        if (useEraser) {
                          _eraseStartStrokes = _memoStrokes;
                          _eraseStrokeAt(event.localPosition, _memoMapInLayer(Size(drawWidth, drawHeight)));
                        } else {
                          setState(() {
                            _activeStrokePoints
                              ..clear()
                              ..add(event.localPosition);
                          });
                        }
                      },
                      onStylusMove: (event) {
                        final bool useEraser =
                            _isEraserMode || event.kind == PointerDeviceKind.invertedStylus;
                        if (useEraser) {
                          if (_docVertical) {
                            _eraseScrollAt(event.localPosition);
                          } else {
                            _eraseStrokeAt(event.localPosition, _memoMapInLayer(Size(drawWidth, drawHeight)));
                          }
                        } else {
                          setState(() {
                            _activeStrokePoints.add(event.localPosition);
                          });
                        }
                      },
                      onStylusUp: (event) async {
                        _lastEraserPos = null;
                        if (_isStylusDown) {
                          setState(() => _isStylusDown = false);
                        }
                        final bool useEraser =
                            _isEraserMode || event.kind == PointerDeviceKind.invertedStylus;
                        if (_docVertical) {
                          if (useEraser) {
                            await _finishScrollErase();
                          } else if (_activeStrokePoints.isNotEmpty) {
                            await _finishScrollStroke();
                          }
                          return;
                        }
                        if (useEraser) {
                          _finishEraseHistory();
                          final locKey = _currentPageLocationKey;
                          await _saveMemo(locKey, _memoStrokes);
                        } else if (_activeStrokePoints.isNotEmpty &&
                            drawWidth > 0 &&
                            drawHeight > 0) {
                          final locKey = _currentPageLocationKey;
                          // 문서: 쪽 네모 기준으로 저장 (가로·세로로 돌려도 쪽 위 같은 자리에 같은 크기로)
                          if (_memoPageAnchored && (_pageSlots?.isEmpty ?? true)) await _refreshPageFrames();
                          if (!mounted) return;
                          final _MemoMap map = _memoMapInLayer(Size(drawWidth, drawHeight));
                          final st = MemoTools.s;
                          final double zoom = _epubZoomController.value.getMaxScaleOnAxis();
                          final double? autoPx = st.autoWidth
                              ? await _resolveAutoMemoWidth(List<Offset>.of(_activeStrokePoints), Size(drawWidth, drawHeight))
                              : null;
                          final double widthPx = autoPx ?? (st.width * zoom); // 굵기 (화면 점)
                          final fracs = [for (final p in finishMemoPoints(_activeStrokePoints)) map.toFrac(p)];
                          final stroke = MemoStroke(
                            dxList: [for (final f in fracs) f.dx],
                            dyList: [for (final f in fracs) f.dy],
                            colorValue: st.color.toARGB32(),
                            // 굵기는 쪽 너비에 대한 비율 (확대하면 함께 굵어지고 화면을 돌려도 쪽과 같이)
                            strokeWidth: widthPx / map.unit,
                            kind: st.tool,
                          );
                          _memoHistory.record(locKey, _memoStrokes);
                          final list = List<MemoStroke>.from(_memoStrokes)..add(stroke);
                          setState(() {
                            _memoStrokes = list;
                            _activeStrokePoints.clear();
                          });
                          await _saveMemo(locKey, list);
                        }
                      },
                      onStylusCancel: (_) {
                        _lastEraserPos = null;
                        if (_docVertical) unawaited(_finishScrollErase());
                        _finishEraseHistory();
                        setState(() {
                          _isStylusDown = false;
                          _activeStrokePoints.clear();
                        });
                      },
                      child: CustomPaint(
                        painter: _MemoPainter(
                          strokes: const [],
                          currentPoints: _activeStrokePoints,
                          // 확대한 만큼 굵게 (쪽 기준 굵기)
                          activeScale: _docVertical ? _hwpController.scrollZoom : _epubZoomController.value.getMaxScaleOnAxis(),
                        ),
                      ),
                    );
                  },
                ),
                ),
              ),

            // 파일 내 단어 검색 막대
            if (_findOpen)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: FindInFileBar(
                  onSearch: _isTxt ? _txtController.search : _docFindSearch,
                  onGoto: _isTxt ? _txtController.showSearchResult : _docFindGoto,
                  onClose: _closeFind,
                  tr: _tr,
                ),
              ),
            // 상단 컨트롤 바
            if (_showControls && !_findOpen)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: AnnotatedRegion<SystemUiOverlayStyle>(
                // 메뉴와 함께 보이는 상태표시줄: 검은 막대 위라 흰 아이콘
                value: SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent),
                child: Material(
                  color: Colors.black87,
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                      child: LayoutBuilder(
                        builder: (context, barConstraints) {
                          const btnConstraints = BoxConstraints(minWidth: 38, minHeight: 40);
                          const btnPadding = EdgeInsets.symmetric(horizontal: 6, vertical: 4);

                          // 기본 순서: 파일 내 단어 검색 · (PPT 슬라이드 쇼) · 배경 색상 · 목차 (도구 모음 설정은 도구 모음 맨 오른쪽)
                          final actionButtons = <Widget>[
                          // 도구 모음 설정에서 상단바에 둔 아이콘 (왼쪽부터)
                          for (final it in ToolbarLayout.current.value.topFor(_barItems()))
                            topBarButton(it, padding: btnPadding, constraints: btnConstraints),
                        ];

                          return Row(
                            children: [
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                padding: btnPadding,
                                constraints: btnConstraints,
                                icon: const Icon(Icons.arrow_back, color: Colors.white, size: 17),
                                onPressed: () => Navigator.maybePop(context),
                              ),
                              // 파일 이름은 화면 방향과 상관없이 항상 표시 (남는 공간을 모두 사용)
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 6),
                                  child: Text(
                                    widget.bookTitle,
                                    style: const TextStyle(color: Colors.white, fontSize: 14),
                                    overflow: TextOverflow.ellipsis,
                                    maxLines: 1,
                                  ),
                                ),
                              ),
                              topBarActionStrip(actionButtons),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                )),
              ),

            _buildEpubProgressBar(bottomPadding),

            // EPUB 전용 글자 크기 스크롤 휠 (도구 모음 막대 바로 위)
            if (_isEpub && _showControls && _epubFontSizeOpen && !_slideShow)
              _buildEpubFontSizeWheel(bottomPadding),

            // 도구 모음: 아래(가로) 또는 왼쪽·오른쪽(세로). 길게 눌러 끌어 옮김 (상단바·진행바와 함께 보였다 사라짐)
            if (_showControls) _buildQuickToolBar(bottomPadding),
            // 메모 도구 모음: 파일 도구 모음보다 위에 (아래에 둘 때는 도구 모음 바로 위)

            if (_isHwpEditMode && _canHwpEdit && !_slideShow) _buildHwpInlineEditBar(bottomPadding),
            if (_isMemoMode && !_slideShow) _buildMemoToolbar(bottomPadding),
            // PPT 슬라이드 쇼: 맨 위에서 모든 터치를 받는다
            if (_slideShow) _buildSlideShowLayer(),
          ],
        ),
      )),
    );
  }
}

/// 손가락 한 개로 가로로 미는 동작만 받는 인식기 (두 번째 손가락이 닿으면 물러나 확대·축소가 이기게)
class _OneFingerHorizontalDrag extends HorizontalDragGestureRecognizer {
  int _down = 0;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _down++;
    if (_down > 1) {
      resolve(GestureDisposition.rejected);
      return;
    }
    super.addAllowedPointer(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _down = 0;
    super.didStopTrackingLastPointer(pointer);
  }

  @override
  void rejectGesture(int pointer) {
    _down = 0;
    super.rejectGesture(pointer);
  }
}

