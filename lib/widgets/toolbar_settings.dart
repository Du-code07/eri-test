import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:shared_preferences/shared_preferences.dart';

import 'app_colors.dart';
import 'direction_arrow_icon.dart';
import 'memo_tools.dart' show EraserIcon, FingerDrawIcon, MemoToolIcon, MemoTools;
import 'morph_icons.dart' show MoonMorphIcon;
import 'quick_tool_bar.dart';
import 'ui_scale.dart';
import 'viewer_dialogs.dart' show PageModeIcon, ViewerSheetPull, ViewerSheetScope, pageDisplayGlyph, rotationGlyph, showViewerDialog, viewerPanel;

/// 파일 보기 화면의 상단바·도구 모음·메모 도구·편집 도구에 어떤 아이콘을 어떤 순서로 둘지 (모든 뷰어가 함께 씀)
/// - [top]: 상단바 (왼쪽부터, 숨기지 않은 것 최대 [maxTop]개)
/// - [bar]: 도구 모음 (왼쪽부터)
/// - [hidden]: 상단바·도구 모음에서 숨긴 아이콘
/// - [memo] / [memoHidden]: 메모 도구 순서 및 숨김 (메모 도구끼리만 순서 변경)
/// - [edit] / [editHidden]: 편집 도구 순서 및 숨김 (편집 도구끼리만 순서 변경)
class ToolbarLayout {
  ToolbarLayout({
    required this.top,
    required this.bar,
    required this.hidden,
    List<String>? memo,
    Set<String>? memoHidden,
    List<String>? edit,
    Set<String>? editHidden,
  })  : memo = memo ?? List.of(defaultMemo),
        memoHidden = memoHidden ?? <String>{},
        edit = edit ?? List.of(defaultEdit),
        editHidden = editHidden ?? <String>{};

  final List<String> top;
  final List<String> bar;
  final Set<String> hidden;
  final List<String> memo;
  final Set<String> memoHidden;
  final List<String> edit;
  final Set<String> editHidden;

  static const int visibleTopSlots = 5;
  static const String _key = 'toolbar_layout_v1';

  static const List<String> _legacyDefaultTop = ['find', 'slideshow', 'theme', 'toc'];
  static const List<String> _legacyDefaultBar = ['prevChapter', 'nextChapter', 'prev', 'next', 'rotate', 'display', 'trim', 'mode', 'direction', 'fontsize', 'memo', 'edit', 'bookmark'];
  static const List<String> _legacyDefaultTop2 = ['memo', 'edit'];
  static const List<String> _legacyDefaultBar2 = ['prevChapter', 'nextChapter', 'fontsize', 'slideshow', 'direction', 'prev', 'next', 'rotate', 'display', 'mode', 'trim', 'find', 'bookmark', 'toc', 'theme'];

  static const List<String> defaultTop = ['memo', 'edit', 'theme'];
  static const List<String> defaultBar = [
    'prevChapter',
    'nextChapter',
    'fontsize',
    'slideshow',
    'prev',
    'next',
    'direction',
    'rotate',
    'display',
    'mode',
    'trim',
    'find',
    'bookmark',
    'toc',
  ];
  static const List<String> defaultMemo = ['finger', 'pen', 'hl', 'tape', 'eraser', 'hideAll', 'undo', 'redo'];
  static const List<String> defaultEdit = ['bold', 'italic', 'underline', 'size', 'color', 'undo', 'redo'];

  /// 지금 쓰는 배치 (뷰어들이 함께 보고, 바뀌면 다시 그림)
  static final ValueNotifier<ToolbarLayout> current = ValueNotifier<ToolbarLayout>(ToolbarLayout.defaults());

  factory ToolbarLayout.defaults() => ToolbarLayout(
        top: List.of(defaultTop),
        bar: List.of(defaultBar),
        hidden: <String>{},
        memo: List.of(defaultMemo),
        memoHidden: <String>{},
        edit: List.of(defaultEdit),
        editHidden: <String>{},
      );

  ToolbarLayout copy() => ToolbarLayout(
        top: List.of(top),
        bar: List.of(bar),
        hidden: Set.of(hidden),
        memo: List.of(memo),
        memoHidden: Set.of(memoHidden),
        edit: List.of(edit),
        editHidden: Set.of(editHidden),
      );

  static bool _listEq(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// 기본 배치·숨김 상태인지 여부
  bool get isDefault =>
      hidden.isEmpty &&
      memoHidden.isEmpty &&
      editHidden.isEmpty &&
      _listEq(top, defaultTop) &&
      _listEq(bar, defaultBar) &&
      _listEq(memo, defaultMemo) &&
      _listEq(edit, defaultEdit);

  /// 저장해 둔 배치를 읽음 (나중에 새로 생긴 아이콘은 각 목록 끝에 붙임)
  static Future<void> load() async {
    try {
      final String? raw = (await SharedPreferences.getInstance()).getString(_key);
      if (raw == null) return;
      final Map<String, dynamic> m = jsonDecode(raw) as Map<String, dynamic>;
      final known = {...defaultTop, ...defaultBar};
      final List<String> top = [for (final e in (m['top'] as List? ?? const [])) if (known.contains(e)) e as String];
      final List<String> bar = [for (final e in (m['bar'] as List? ?? const [])) if (known.contains(e) && !top.contains(e)) e as String];
      for (final id in [...defaultTop, ...defaultBar]) {
        if (!top.contains(id) && !bar.contains(id)) bar.add(id);
      }
      final hidden = {for (final e in (m['hidden'] as List? ?? const [])) if (known.contains(e)) e as String};
      // 이전 기본값을 그대로 쓰던 사용자는 새 기본 배치로 자동 전환
      if (hidden.isEmpty && ((_listEq(top, _legacyDefaultTop) && _listEq(bar, _legacyDefaultBar)) || (_listEq(top, _legacyDefaultTop2) && _listEq(bar, _legacyDefaultBar2)))) {
        top
          ..clear()
          ..addAll(defaultTop);
        bar
          ..clear()
          ..addAll(defaultBar);
      }

      final knownMemo = defaultMemo.toSet();
      final List<String> memo = [];
      for (final e in (m['memo'] as List? ?? const [])) {
        if (e is String && knownMemo.contains(e) && !memo.contains(e)) memo.add(e);
      }
      for (final id in defaultMemo) {
        if (!memo.contains(id)) memo.add(id);
      }
      final memoHidden = {for (final e in (m['memoHidden'] as List? ?? const [])) if (e is String && knownMemo.contains(e)) e};

      final knownEdit = defaultEdit.toSet();
      final List<String> edit = [];
      for (final e in (m['edit'] as List? ?? const [])) {
        if (e is String && knownEdit.contains(e) && !edit.contains(e)) edit.add(e);
      }
      for (final id in defaultEdit) {
        if (!edit.contains(id)) edit.add(id);
      }
      final editHidden = {for (final e in (m['editHidden'] as List? ?? const [])) if (e is String && knownEdit.contains(e)) e};

      current.value = ToolbarLayout(
        top: top,
        bar: bar,
        hidden: hidden,
        memo: memo,
        memoHidden: memoHidden,
        edit: edit,
        editHidden: editHidden,
      );
    } catch (_) {}
  }

  static Future<void> save(ToolbarLayout l) async {
    current.value = l;
    await (await SharedPreferences.getInstance()).setString(
      _key,
      jsonEncode({
        'top': l.top,
        'bar': l.bar,
        'hidden': l.hidden.toList(),
        'memo': l.memo,
        'memoHidden': l.memoHidden.toList(),
        'edit': l.edit,
        'editHidden': l.editHidden.toList(),
      }),
    );
  }

  /// [items] 가운데 [ids] 순서로, 숨기지 않은 것만
  List<QuickToolItem> pick(List<String> ids, Map<String, QuickToolItem> items) =>
      [for (final id in ids) if (!hidden.contains(id) && items[id] != null) items[id]!];

  /// 상단바에 보일 것 (개수 제한 없음, 화면에서는 5개 폭을 보여 주고 나머지는 가로 슬라이드)
  List<QuickToolItem> topFor(Map<String, QuickToolItem> items) => pick(top, items);

  /// 뷰어 도구에 보일 것
  List<QuickToolItem> barFor(Map<String, QuickToolItem> items) => pick(bar, items);

  /// 메모 도구 모음에 보일 것 (설정한 순서대로, 숨기지 않은 것만)
  List<Widget> memoFor(Map<String, Widget> items) =>
      [for (final id in memo) if (!memoHidden.contains(id) && items[id] != null) items[id]!];

  /// 편집 도구 모음에 보일 것 (설정한 순서대로, 숨기지 않은 것만)
  List<Widget> editFor(Map<String, Widget> items) =>
      [for (final id in edit) if (!editHidden.contains(id) && items[id] != null) items[id]!];
}

/// 도구 모음 설정 목록에 보일 아이콘 (테마 글자색으로, 이 파일에서 쓰지 않는 아이콘도 자리를 옮길 수 있게 모두)
Widget toolbarCatalogIcon(String id, Color color, {double size = 20}) => switch (id) {
      'find' => Icon(Icons.search, color: color, size: size),
      'slideshow' => Icon(Icons.slideshow, color: color, size: size),
      'theme' => MoonMorphIcon(filled: false, size: size, color: color),
      'toc' => Icon(Icons.list, color: color, size: size),
      'prevChapter' => Icon(Icons.keyboard_arrow_up_rounded, color: color, size: size + 2),
      'nextChapter' => Icon(Icons.keyboard_arrow_down_rounded, color: color, size: size + 2),
      'prev' => Icon(Icons.skip_previous_rounded, color: color, size: size + 1),
      'next' => Icon(Icons.skip_next_rounded, color: color, size: size + 1),
      'rotate' => rotationGlyph('auto', size: size, color: color),
      'display' => pageDisplayGlyph('auto', size: size, color: color),
      'trim' => Icon(Icons.fit_screen_rounded, color: color, size: size),
      'mode' => PageModeIcon(mode: 'tap', size: size, color: color),
      'direction' => DirectionArrowIcon(rightToLeft: false, size: size - 2, color: color, monochrome: true),
      'fontsize' => Icon(Icons.format_size_rounded, color: color, size: size),
      'memo' => MemoToolIcon(kind: 'memo', color: color, size: size + 2),
      'edit' => Icon(Icons.edit_note_rounded, color: color, size: size + 2),
      _ => Icon(Icons.bookmarks_outlined, color: color, size: size),
    };

/// 도구 모음 설정 목록에 보일 이름
String toolbarCatalogLabel(String id, String Function(String ko, String en, String zh, String ja) tr) => switch (id) {
      'find' => tr('단어 검색', 'Find in File', '在文件中查找', 'ファイル内検索'),
      'slideshow' => tr('슬라이드 쇼', 'Slide Show', '幻灯片放映', 'スライドショー'),
      'theme' => tr('배경 색상', 'Background Color', '背景颜色', '背景色'),
      'toc' => tr('목차', 'Contents', '目录', '目次'),
      'prevChapter' => tr('이전 챕터', 'Previous Chapter', '上一章', '前の章'),
      'nextChapter' => tr('다음 챕터', 'Next Chapter', '下一章', '次の章'),
      'prev' => tr('이전 파일로 이동', 'Previous File', '上一个文件', '前のファイル'),
      'next' => tr('다음 파일로 이동', 'Next File', '下一个文件', '次のファイル'),
      'rotate' => tr('화면 회전', 'Rotate Screen', '旋转屏幕', '画面回転'),
      'display' => tr('페이지 표시', 'Page Display', '页面显示', 'ページ表示'),
      'trim' => tr('여백 줄이기', 'Trim Margins', '缩小页边距', '余白を減らす'),
      'mode' => tr('페이지 이동', 'Page Turning', '翻页', 'ページ移動'),
      'direction' => tr('읽기 방향', 'Reading Direction', '阅读方向', '読む方向'),
      'fontsize' => tr('글자 크기', 'Font Size', '字体大小', '文字サイズ'),
      'memo' => tr('메모', 'Memo', '笔记', 'メモ'),
      'edit' => tr('편집', 'Edit', '编辑', '編集'),
      _ => tr('북마크', 'Bookmarks', '书签', 'ブックマーク'),
    };

/// 메모 도구 아이콘 (설정 목록 및 미리보기 공용)
Widget memoCatalogIcon(String id, Color color, {double size = 20, double accentAlpha = 1.0}) {
  final st = MemoTools.s;
  return switch (id) {
    'finger' => FingerDrawIcon(color: color, size: size),
    'pen' => MemoToolIcon(kind: 'pen', color: color, accent: st.colorOf('pen').withValues(alpha: accentAlpha), size: size),
    'hl' => MemoToolIcon(kind: 'hl', color: color, accent: st.colorOf('hl').withValues(alpha: accentAlpha), size: size),
    'tape' => MemoToolIcon(kind: 'tape', color: color, accent: st.colorOf('tape').withValues(alpha: accentAlpha), size: size),
    'eraser' => EraserIcon(color: color, size: size - 1),
    'hideAll' => Icon(Icons.visibility_outlined, color: color, size: size),
    'undo' => Icon(Icons.undo, color: color, size: size),
    _ => Icon(Icons.redo, color: color, size: size),
  };
}

/// 메모 도구 이름
String memoCatalogLabel(String id, String Function(String ko, String en, String zh, String ja) tr) => switch (id) {
      'finger' => tr('손으로 그리기', 'Finger Writing', '手指书写', '指で手書き'),
      'pen' => tr('펜', 'Pen', '笔', 'ペン'),
      'hl' => tr('형광펜', 'Highlighter', '荧光笔', '蛍光ペン'),
      'tape' => tr('스티커', 'Sticker', '贴纸', 'ステッカー'),
      'eraser' => tr('지우개', 'Eraser', '橡皮擦', '消しゴム'),
      'hideAll' => tr('모든 메모 숨기기', 'Hide All Memos', '隐藏所有笔记', 'すべてのメモを隠す'),
      'undo' => tr('되돌리기', 'Undo', '撤销', '元に戻す'),
      _ => tr('다시 실행', 'Redo', '重做', 'やり直し'),
    };

/// 편집 도구 글자 색 아이콘 (A + 아래 색 막대)
Widget editTextColorGlyph(Color iconColor, Color barColor, {double size = 20}) {
  final double scale = size / 22.0;
  return SizedBox(
    width: size,
    height: size,
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          'A',
          style: TextStyle(
            color: iconColor,
            fontSize: 13.5 * scale,
            fontWeight: FontWeight.w800,
            height: 1.0,
          ),
        ),
        SizedBox(height: 1.5 * scale),
        Container(
          width: 15 * scale,
          height: math.max(2.8, 3.6 * scale),
          decoration: BoxDecoration(
            color: barColor,
            borderRadius: BorderRadius.circular(2),
            border: Border.all(color: iconColor.withValues(alpha: 0.55), width: 0.7),
          ),
        ),
      ],
    ),
  );
}

/// 편집 도구 아이콘 (설정 목록 및 미리보기 공용)
Widget editCatalogIcon(String id, Color color, {double size = 20, double accentAlpha = 1.0}) => switch (id) {
      'bold' => Icon(Icons.format_bold_rounded, color: color, size: size),
      'italic' => Icon(Icons.format_italic_rounded, color: color, size: size),
      'underline' => Icon(Icons.format_underlined_rounded, color: color, size: size),
      'size' => Icon(Icons.format_size_rounded, color: color, size: size),
      'color' => editTextColorGlyph(color, const Color(0xFFE53935).withValues(alpha: accentAlpha), size: size),
      'undo' => Icon(Icons.undo, color: color, size: size),
      _ => Icon(Icons.redo, color: color, size: size),
    };

/// 편집 도구 이름
String editCatalogLabel(String id, String Function(String ko, String en, String zh, String ja) tr) => switch (id) {
      'bold' => tr('볼드체', 'Bold', '粗体', '太字'),
      'italic' => tr('기울임', 'Italic', '斜体', '斜体'),
      'underline' => tr('밑줄', 'Underline', '下划线', '下線'),
      'size' => tr('글자 크기', 'Font Size', '字号', '文字サイズ'),
      'color' => tr('글자 색', 'Text Color', '文字颜色', '文字色'),
      'undo' => tr('되돌리기', 'Undo', '撤销', '元に戻す'),
      _ => tr('다시 실행', 'Redo', '重做', 'やり直し'),
    };

/// 도구 모음 설정 창의 한 줄 (아이콘 + 이름 + 오른쪽 단추).
/// Opacity(saveLayer) 대신 직접 alpha를 적용해 스크롤 시 GPU 오프스크린 합성을 없앰.
Widget toolbarSettingsRow(BuildContext context, {required Widget icon, required String label, String? note, Widget? trailing, bool dim = false, Widget? leading}) {
  final cs = Theme.of(context).colorScheme;
  final double alpha = dim ? 0.35 : 1.0;
  return Container(
    height: 56,
    decoration: BoxDecoration(border: Border(bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5)))),
    padding: const EdgeInsets.only(right: 8),
    child: Row(
      children: [
        leading ?? const SizedBox(width: 18),
        SizedBox(width: 28, child: Center(child: icon)),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: cs.onSurface.withValues(alpha: alpha), fontSize: 15, fontWeight: FontWeight.w600)),
              if (note != null) Text(note, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: cs.onSurfaceVariant.withValues(alpha: alpha), fontSize: 11.5, height: 1.3)),
            ],
          ),
        ),
        if (trailing != null) trailing,
      ],
    ),
  );
}

/// 도구 모음 설정 창 (화면 가운데): 상단바·도구 모음·메모 도구·편집 도구 아이콘의 순서를 끌어서 바꾸고, X로 숨기고 ✓로 다시 보이게 함
/// [items]: 이 파일에서 쓸 수 있는 아이콘 (id → 항목, 미리보기에 씀). 이 파일에서 안 쓰는 아이콘도 목록에서 자리를 옮길 수 있음
/// 바꾼 배치는 창을 닫을 때 파일 화면에 한 번에 적용 (창을 쓰는 동안 뒤 화면을 다시 그리지 않아 버벅이지 않게)
Future<void> showToolbarSettingsDialog(
  BuildContext context, {
  required String Function(String ko, String en, String zh, String ja) tr,
  required Map<String, QuickToolItem> items,
  required bool progressHidden,
  required ValueChanged<bool> onProgressHidden,
  required Future<void> Function() onReset,
  bool Function()? isOtherDefault,
  Map<String, String> modeReasons = const {},
  Widget Function(StateSetter setDlg)? extra,
}) async {
  ToolbarLayout? result;
  // 다른 설정 창(화면 회전 등)과 같은 움직임·빠르기
  await showViewerDialog<void>(
    context,
    (ctx) => _ToolbarSettings(
      tr: tr,
      items: items,
      progressHidden: progressHidden,
      onProgressHidden: onProgressHidden,
      onReset: onReset,
      isOtherDefault: isOtherDefault,
      modeReasons: modeReasons,
      extra: extra,
      onChanged: (l) => result = l,
    ),
  );
  if (result != null) await ToolbarLayout.save(result!);
}

enum _ToolGroup { main, memo, edit }

class _RowEntry {
  const _RowEntry.head(this.headKey, this.title, {this.trailing})
      : group = null,
        id = null;
  const _RowEntry.item(this.group, this.id)
      : headKey = null,
        title = null,
        trailing = null;

  final String? headKey;
  final String? title;
  final String? trailing;
  final _ToolGroup? group;
  final String? id;

  bool get isHead => headKey != null;
}

class _ToolbarSettings extends StatefulWidget {
  const _ToolbarSettings({
    required this.tr,
    required this.items,
    required this.progressHidden,
    required this.onProgressHidden,
    required this.onReset,
    required this.onChanged,
    this.isOtherDefault,
    this.modeReasons = const {},
    this.extra,
  });
  final Map<String, String> modeReasons;
  final String Function(String ko, String en, String zh, String ja) tr;
  final Map<String, QuickToolItem> items;
  final bool progressHidden;
  final ValueChanged<bool> onProgressHidden;
  final Future<void> Function() onReset;
  final bool Function()? isOtherDefault;
  final ValueChanged<ToolbarLayout> onChanged;
  final Widget Function(StateSetter setDlg)? extra;

  @override
  State<_ToolbarSettings> createState() => _ToolbarSettingsState();
}

class _ToolbarSettingsState extends State<_ToolbarSettings> {
  static const String _topHead = '#top';
  static const String _barHead = '#bar';
  static const String _memoHead = '#memo';
  static const String _editHead = '#edit';

  late ToolbarLayout _l = ToolbarLayout.current.value.copy();
  late bool _progressHidden = widget.progressHidden;
  String? _warn;
  Offset _grab = Offset.zero; // 잡은 줄 안에서 누른 자리 (앱 화면 크기를 바꿨을 때도 끄는 줄이 손가락 밑에 있게)

  /// 상단바에서 숨기지 않은 아이콘 수 (이 파일에서 안 쓰는 아이콘도 셈)

  void _apply(ToolbarLayout l) {
    setState(() {
      _l = l;
      _warn = null;
    });
    widget.onChanged(l);
  }

  /// 끌어서 놓았을 때 (newIndex는 뺀 뒤 자리):
  /// - 상단바·도구 모음은 서로 이동 가능 (메모·편집 영역으로는 넘어가지 않음)
  /// - 메모 도구는 메모 도구 안에서만, 편집 도구는 편집 도구 안에서만 순서 변경
  void _onReorder(int oldIndex, int newIndex) {
    final int barHeadIdx = 1 + _l.top.length;
    final int memoHeadIdx = barHeadIdx + 1 + _l.bar.length;
    final int editHeadIdx = memoHeadIdx + 1 + _l.memo.length;

    if (oldIndex == 0 || oldIndex == barHeadIdx || oldIndex == memoHeadIdx || oldIndex == editHeadIdx) return;

    // 1) 상단바 ↔ 도구 모음
    if (oldIndex > 0 && oldIndex < memoHeadIdx) {
      final List<String> mainFlat = [_topHead, ..._l.top, _barHead, ..._l.bar];
      final String id = mainFlat.removeAt(oldIndex);
      final int target = newIndex.clamp(1, mainFlat.length);
      mainFlat.insert(target, id);
      final int split = mainFlat.indexOf(_barHead);
      final next = ToolbarLayout(
        top: mainFlat.sublist(1, split),
        bar: mainFlat.sublist(split + 1),
        hidden: Set.of(_l.hidden),
        memo: List.of(_l.memo),
        memoHidden: Set.of(_l.memoHidden),
        edit: List.of(_l.edit),
        editHidden: Set.of(_l.editHidden),
      );

      _apply(next);
      return;
    }

    // 2) 메모 도구 (메모 도구 안에서만 이동)
    if (oldIndex > memoHeadIdx && oldIndex < editHeadIdx) {
      final int localOld = oldIndex - (memoHeadIdx + 1);
      if (localOld < 0 || localOld >= _l.memo.length) return;
      final int localNew = (newIndex - (memoHeadIdx + 1)).clamp(0, _l.memo.length - 1);
      if (localOld == localNew) return;
      final List<String> nextMemo = List.of(_l.memo);
      final String id = nextMemo.removeAt(localOld);
      nextMemo.insert(localNew, id);
      final next = _l.copy();
      next.memo
        ..clear()
        ..addAll(nextMemo);
      _apply(next);
      return;
    }

    // 3) 편집 도구 (편집 도구 안에서만 이동)
    if (oldIndex > editHeadIdx) {
      final int localOld = oldIndex - (editHeadIdx + 1);
      if (localOld < 0 || localOld >= _l.edit.length) return;
      final int localNew = (newIndex - (editHeadIdx + 1)).clamp(0, _l.edit.length - 1);
      if (localOld == localNew) return;
      final List<String> nextEdit = List.of(_l.edit);
      final String id = nextEdit.removeAt(localOld);
      nextEdit.insert(localNew, id);
      final next = _l.copy();
      next.edit
        ..clear()
        ..addAll(nextEdit);
      _apply(next);
    }
  }

  void _toggleHidden(_ToolGroup group, String id) {
    final next = _l.copy();
    switch (group) {
      case _ToolGroup.main:
        if (next.hidden.contains(id)) {
          next.hidden.remove(id);
        } else {
          next.hidden.add(id);
        }
      case _ToolGroup.memo:
        if (next.memoHidden.contains(id)) {
          next.memoHidden.remove(id);
        } else {
          next.memoHidden.add(id);
        }
      case _ToolGroup.edit:
        if (next.editHidden.contains(id)) {
          next.editHidden.remove(id);
        } else {
          next.editHidden.add(id);
        }
    }
    _apply(next);
  }

  /// 보이는 아이콘은 ✓, 숨긴 아이콘은 X. 누르면 바뀜
  Widget _hideButton({required bool hidden, required VoidCallback onTap}) {
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: hidden ? widget.tr('숨김 (누르면 보이기)', 'Hidden (tap to show)', '已隐藏（点按显示）', '非表示(タップで表示)') : widget.tr('보임 (누르면 숨기기)', 'Shown (tap to hide)', '已显示（点按隐藏）', '表示中(タップで非表示)'),
      child: InkResponse(
        onTap: onTap,
        radius: 22,
        child: SizedBox(
          width: 36,
          height: 36,
          child: Icon(hidden ? Icons.close_rounded : Icons.check_rounded, size: hidden ? 20 : 22, color: hidden ? cs.onSurfaceVariant : cs.primary),
        ),
      ),
    );
  }

  Widget _buildRow(int index, _ToolGroup group, String id) {
    final cs = Theme.of(context).colorScheme;
    final bool hidden = switch (group) {
      _ToolGroup.main => _l.hidden.contains(id),
      _ToolGroup.memo => _l.memoHidden.contains(id),
      _ToolGroup.edit => _l.editHidden.contains(id),
    };
    final double alpha = hidden ? 0.35 : 1.0;
    final Color iconColor = cs.onSurface.withValues(alpha: alpha);

    final Widget icon = switch (group) {
      _ToolGroup.main => toolbarCatalogIcon(id, iconColor),
      _ToolGroup.memo => memoCatalogIcon(id, iconColor, accentAlpha: alpha),
      _ToolGroup.edit => editCatalogIcon(id, iconColor, accentAlpha: alpha),
    };
    final String label = switch (group) {
      _ToolGroup.main => toolbarCatalogLabel(id, widget.tr),
      _ToolGroup.memo => memoCatalogLabel(id, widget.tr),
      _ToolGroup.edit => editCatalogLabel(id, widget.tr),
    };
    String? note;
    if (group == _ToolGroup.main && !widget.items.containsKey(id)) {
      note = widget.modeReasons[id] != null
          ? widget.tr('현재 사용하고 있는 모드로 인해 보이지 않아요\n(${widget.modeReasons[id]})', 'Not shown in current mode\n(${widget.modeReasons[id]})', '因当前模式而隐藏\n（${widget.modeReasons[id]}）', '現在のモードにより表示されません\n（${widget.modeReasons[id]}）')
          : widget.tr('이 파일 형식에서는 보이지 않아요', 'Not shown for this file type', '此文件类型中不显示', 'このファイル形式では表示されません');
    }

    return RepaintBoundary(
      key: ValueKey('row-${group.name}-$id'),
      child: Builder(
        builder: (rowCtx) => Listener(
        // 잡은 자리를 기억 (끄는 줄이 손가락 밑에 정확히 있게)
        onPointerDown: (e) {
          final box = rowCtx.findRenderObject();
          if (box is RenderBox && box.hasSize) _grab = box.globalToLocal(e.position);
        },
        child: ReorderableDelayedDragStartListener(
          index: index,
          child: toolbarSettingsRow(
            context,
            icon: icon,
            label: label,
            note: note,
            dim: hidden,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _hideButton(hidden: hidden, onTap: () => _toggleHidden(group, id)),
                const SizedBox(width: 14),
                // 손잡이(≡): 체크 표시 오른쪽에 충분한 간격을 두고 배치 (오터치 방지)
                Listener(
                  onPointerDown: (_) => ViewerSheetPull.hold(rowCtx, true),
                  onPointerUp: (_) => ViewerSheetPull.hold(rowCtx, false),
                  onPointerCancel: (_) => ViewerSheetPull.hold(rowCtx, false),
                  child: ReorderableDragStartListener(
                    index: index,
                    child: SizedBox(width: 38, height: 56, child: Icon(Icons.drag_handle, size: 20, color: cs.onSurfaceVariant.withValues(alpha: 0.7))),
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

  Widget _head(String key, String text, {String? trailing}) {
    final cs = Theme.of(context).colorScheme;
    return RepaintBoundary(
      key: ValueKey(key),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 16, 18, 6),
        child: Row(
          children: [
            Expanded(child: Text(text, style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13, fontWeight: FontWeight.w700))),
            if (trailing != null) Text(trailing, style: TextStyle(color: cs.onSurfaceVariant.withValues(alpha: 0.8), fontSize: 12)),
          ],
        ),
      ),
    );
  }

  /// 막대 미리보기 공통: 아이콘 수에 맞춰 막대를 채우고 넘치면 가로 스크롤, 오른쪽에는 고정 버튼
  Widget _previewBar({
    required double height,
    required Color bg,
    required List<String> ids,
    required Widget Function(String id) buildIcon,
    required Widget pinned,
  }) {
    final double iconSlotW = height <= 34 ? 26.0 : 28.0;
    return Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(height / 2)),
      child: Row(
        children: [
          Expanded(
            child: LayoutBuilder(builder: (context, c) {
              if (ids.isEmpty) return const SizedBox.shrink();
              if (ids.length * iconSlotW > c.maxWidth) {
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  physics: const ClampingScrollPhysics(),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final id in ids) SizedBox(width: iconSlotW, height: height - 4, child: Center(child: buildIcon(id))),
                    ],
                  ),
                );
              }
              return Row(
                children: [
                  for (final id in ids)
                    Expanded(
                      child: SizedBox(height: height - 4, child: Center(child: buildIcon(id))),
                    ),
                ],
              );
            }),
          ),
          Container(width: 1, height: height * 0.46, color: Colors.white.withValues(alpha: 0.18)),
          pinned,
        ],
      ),
    );
  }

  /// 미리보기: 상단바 → 도구 모음 → 메모 도구 → 편집 도구 순
  Widget _preview(bool compact) {
    final tr = widget.tr;
    final double topH = compact ? 31.0 : 35.0;
    final double barH = compact ? 33.0 : 37.0;
    final double gap = compact ? 4.0 : 5.0;
    final double iconSz = compact ? 15.5 : 17.0;

    final List<String> topIds = [for (final id in _l.top) if (!_l.hidden.contains(id)) id];
    final List<String> barIds = [for (final id in _l.bar) if (!_l.hidden.contains(id)) id];
    final List<String> memoIds = [for (final id in _l.memo) if (!_l.memoHidden.contains(id)) id];
    final List<String> editIds = [for (final id in _l.edit) if (!_l.editHidden.contains(id)) id];

    Widget mainIcon(String id) => widget.items[id] != null
        ? IconTheme.merge(data: IconThemeData(color: Colors.white, size: iconSz), child: widget.items[id]!.icon)
        : toolbarCatalogIcon(id, Colors.white, size: iconSz);

    final Widget cancelSavePinned = Padding(
      padding: const EdgeInsets.only(left: 6, right: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(tr('취소', 'Cancel', '取消', 'キャンセル'), style: TextStyle(color: Colors.white70, fontSize: compact ? 10.5 : 11.5, fontWeight: FontWeight.w600)),
          const SizedBox(width: 8),
          Text(tr('저장', 'Save', '保存', '保存'), style: TextStyle(color: AppColors.signature, fontSize: compact ? 10.5 : 11.5, fontWeight: FontWeight.w700)),
        ],
      ),
    );

    return RepaintBoundary(
      child: Column(
        children: [
          // 1) 상단바
          Container(
            height: topH,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(11)),
            child: Row(
              children: [
                Icon(Icons.arrow_back, color: Colors.white, size: compact ? 14 : 15),
                const SizedBox(width: 8),
                Expanded(
                  child: Container(height: 6, margin: const EdgeInsets.only(right: 18), decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(3))),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: (compact ? 25.0 : 27.0) * ToolbarLayout.visibleTopSlots),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const ClampingScrollPhysics(),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final id in topIds) SizedBox(width: compact ? 25 : 27, height: topH - 2, child: Center(child: mainIcon(id))),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: gap),
          // 2) 도구 모음
          _previewBar(
            height: barH,
            bg: const Color(0xEE1C1C1E),
            ids: barIds,
            buildIcon: mainIcon,
            pinned: SizedBox(width: 28, child: Center(child: Icon(Icons.tune, color: Colors.white, size: compact ? 15 : 16))),
          ),
          SizedBox(height: gap),
          // 3) 메모 도구
          _previewBar(
            height: barH,
            bg: Colors.black87,
            ids: memoIds,
            buildIcon: (id) => memoCatalogIcon(id, Colors.white, size: iconSz),
            pinned: cancelSavePinned,
          ),
          SizedBox(height: gap),
          // 4) 편집 도구
          _previewBar(
            height: barH,
            bg: Colors.black87,
            ids: editIds,
            buildIcon: (id) => editCatalogIcon(id, Colors.white, size: iconSz),
            pinned: cancelSavePinned,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tr = widget.tr;
    final cs = Theme.of(context).colorScheme;
    final double uiScale = UiScale.of(context);
    final Size screen = MediaQuery.sizeOf(context);
    final bool compactPreview = screen.height < 580;

    final List<_RowEntry> entries = [
      _RowEntry.head(_topHead, tr('상단바', 'Top bar', '顶部栏', '上部バー')),
      for (final id in _l.top) _RowEntry.item(_ToolGroup.main, id),
      _RowEntry.head(_barHead, tr('뷰어 도구', 'Viewer Tools', '阅读器工具', 'ビューアーツール')),
      for (final id in _l.bar) _RowEntry.item(_ToolGroup.main, id),
      _RowEntry.head(_memoHead, tr('메모 도구', 'Memo Tools', '笔记工具', 'メモツール'), trailing: tr('메모 안에서만 이동', 'Memo only', '仅限笔记内', 'メモ内のみ')),
      for (final id in _l.memo) _RowEntry.item(_ToolGroup.memo, id),
      _RowEntry.head(_editHead, tr('편집 도구', 'Edit Tools', '编辑工具', '編集ツール'), trailing: tr('편집 안에서만 이동', 'Edit only', '仅限编辑内', '編集内のみ')),
      for (final id in _l.edit) _RowEntry.item(_ToolGroup.edit, id),
    ];

    final int itemRowCount = _l.top.length + _l.bar.length + _l.memo.length + _l.edit.length;

    // 가운데 창: 화면 회전 창과 같은 너비 / 기본 스타일: 밑에서 올라오는 창
    final bool sheet = ViewerSheetScope.of(context);
    final Widget panel = viewerPanel(
      context,
      color: cs.surfaceContainerHigh,
      elevation: 0,
      radius: 26,
      width: math.min(460.0, screen.width - 40.0),
      maxHeight: screen.height * 0.78,
      child: Padding(
        padding: EdgeInsets.fromLTRB(0, sheet ? 4 : 18, 0, 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 상단 제목·안내·미리보기 영역은 목록 스크롤 위치와 무관하게 언제든 아래로 끌어 창을 닫을 수 있음
            ViewerSheetPull.grip(
              context,
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
            // 제목 + 초기화
            Padding(
              padding: const EdgeInsets.only(left: 18, right: 14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(tr('도구 설정', 'Tool Settings', '工具设置', 'ツール設定'),
                        style: TextStyle(color: cs.onSurface, fontSize: 19, fontWeight: FontWeight.w800)),
                  ),
                  // 초기화: 아이콘 배치·숨김, 진행바 보이기, 옮긴 도구 모음·메모 도구 모음·진행바·스크롤 막대 자리 (기본값이면 비활성화)
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: cs.onSurface,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      minimumSize: const Size(0, 36),
                    ),
                    icon: const Icon(Icons.restart_alt_rounded, size: 20),
                    onPressed: (_l.isDefault && !_progressHidden && (widget.isOtherDefault?.call() ?? true))
                        ? null
                        : () async {
                            final ok = await confirmResetDialog(
                              context,
                              title: tr('설정 초기화', 'Reset Settings', '重置设置', '設定をリセット'),
                              message: tr('현재 설정을 기본값으로 되돌릴까요?', 'Reset the current settings to default?', '要将当前设置恢复为默认值吗？', '現在の設定を初期値に戻しますか？'),
                              cancelLabel: tr('취소', 'Cancel', '取消', 'キャンセル'),
                              resetLabel: tr('초기화', 'Reset', '重置', 'リセット'),
                            );
                            if (!ok || !mounted) return;
                            await widget.onReset();
                            if (!mounted) return;
                            setState(() {
                              _l = ToolbarLayout.defaults();
                              _progressHidden = false;
                              _warn = null;
                            });
                            widget.onChanged(_l);
                          },
                    label: Text(tr('초기화', 'Reset', '重置', 'リセット'), style: const TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Text(
                tr('줄을 길게 누르거나 손잡이를 끌어 순서를 바꿔요\n✓는 보이는 아이콘, X는 숨긴 아이콘이에요 (눌러서 바꿔요)',
                    'Long-press a row or drag its handle to reorder\n✓ means shown and X means hidden (tap to switch)',
                    '长按一行或拖动手柄可调整顺序\n✓ 表示显示，X 表示隐藏（点按切换）',
                    '行を長押しするかハンドルを引いて並べ替えます\n✓は表示、Xは非表示です(タップで切り替え)'),
                style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12.5, height: 1.35),
              ),
            ),
            const SizedBox(height: 10),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 14), child: _preview(compactPreview)),
            if (_warn != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
                child: Text(_warn!, style: TextStyle(color: cs.error, fontSize: 12.5, fontWeight: FontWeight.w600)),
              ),
            const SizedBox(height: 4),
                ],
              ),
            ),
            // 목록을 RepaintBoundary + ReorderableListView.builder로 분리해 고주사율(120Hz)에서도 부드럽게 스크롤
            Flexible(
              child: SizedBox(
                height: itemRowCount * 56.0 + 5 * 42.0 + 56.0 + (widget.extra != null ? 56.0 : 0.0) + 8.0,
                child: RepaintBoundary(
                  child: ReorderableListView.builder(
                    itemCount: entries.length,
                    itemBuilder: (ctx, index) {
                      final entry = entries[index];
                      if (entry.isHead) {
                        return _head(entry.headKey!, entry.title!, trailing: entry.trailing);
                      }
                      return _buildRow(index, entry.group!, entry.id!);
                    },
                    buildDefaultDragHandles: false,
                    physics: const ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                    scrollCacheExtent: const ScrollCacheExtent.pixels(640),
                    padding: EdgeInsets.zero,
                    onReorderStart: (_) {
                      ViewerSheetPull.hold(context, true);
                      HapticFeedback.selectionClick();
                    },
                    onReorderEnd: (_) => ViewerSheetPull.hold(context, false),
                    onReorderItem: (o, n) {
                      ViewerSheetPull.hold(context, false);
                      _onReorder(o, n);
                    },
                    // 끄는 줄: 손가락 밑에 정확히 (앱 화면 크기를 바꿨을 때도), 살짝 떠오름
                    proxyDecorator: (child, index, animation) => Material(
                      type: MaterialType.transparency,
                      child: AnimatedBuilder(
                        animation: animation,
                        builder: (_, c) => UiScaleDragFix(
                          scale: uiScale,
                          grab: _grab,
                          dropT: animation.status == AnimationStatus.reverse ? animation.value : null,
                          child: Material(
                            color: cs.surfaceContainerHighest,
                            elevation: 4 * animation.value,
                            borderRadius: BorderRadius.circular(10),
                            child: c!,
                          ),
                        ),
                        child: child,
                      ),
                    ),
                    footer: Column(
                      key: const ValueKey('footer'),
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _head('#etc', tr('그 밖에', 'Others', '其他', 'その他')),
                        // 진행바: 숨기기 / 다시 보이기
                        toolbarSettingsRow(
                          context,
                          icon: Icon(Icons.linear_scale, color: cs.onSurface.withValues(alpha: _progressHidden ? 0.35 : 1.0), size: 20),
                          label: tr('페이지 막대', 'Page Bar', '页面条', 'ページバー'),
                          dim: _progressHidden,
                          trailing: _hideButton(
                            hidden: _progressHidden,
                            onTap: () {
                              setState(() => _progressHidden = !_progressHidden);
                              widget.onProgressHidden(_progressHidden);
                            },
                          ),
                        ),
                        if (widget.extra != null) widget.extra!(setState),
                        const SizedBox(height: 4),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return sheet ? panel : Center(child: panel);
  }
}
