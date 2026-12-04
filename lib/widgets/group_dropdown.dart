import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/storage_service.dart';
import 'app_colors.dart';
import 'group_stack_icon.dart';
import 'pop_dialog.dart';
import 'ui_scale.dart';
import 'viewer_dialogs.dart' show showViewerDialog, viewerPanel;

/// 그룹 목록에서 [즐겨찾기]를 고르면 돌려주는 값
const String kFavoritesGroupKey = '__favorites__';

/// [☰ 그룹] 목록 창 (컴팩트: 밑에서 위로, 와이드: 화면 가운데 팝업 패널)
/// - 맨 위 [전체] (· 컴팩트는 [즐겨찾기])는 고정
/// - 사용자 그룹은 최대 8개 높이까지만 보여 주며 9개 이상은 스크롤, 오른쪽 손잡이(≡)로 순서 변경
/// - 그룹 메뉴(⋯)는 파일 메뉴와 동일한 타일 시트/가운데 카드로 표시
/// - 맨 아래 [+ 그룹 추가]
class GroupDropdownRoute extends PopupRoute<String> {
  GroupDropdownRoute({
    required this.anchor,
    required this.groups,
    required this.selected,
    required this.labelOf,
    required this.leadingOf,
    required this.allLeading,
    this.title = '',
    required this.allLabel,
    required this.favLabel,
    required this.addLabel,
    required this.renameLabel,
    required this.deleteLabel,
    required this.onReorder,
    required this.onRename,
    required this.onDelete,
    required this.onAdd,
    this.barrierLabel,
    this.fromBottom = false,
    this.beside = false,
    this.showFav = true,
  });

  final bool showFav;
  final bool fromBottom;
  final bool beside;
  final Rect anchor;
  final List<String> groups;
  final String selected;
  final String Function(String group) labelOf;
  final Widget Function(String group) leadingOf;
  final Widget allLeading;
  final String title, allLabel, favLabel, addLabel, renameLabel, deleteLabel;
  final void Function(List<String> order) onReorder;
  final Future<String?> Function(String group) onRename;
  final Future<bool> Function(String group) onDelete;
  final Future<String?> Function() onAdd;

  @override
  final String? barrierLabel;

  @override
  Color? get barrierColor => Colors.black.withValues(alpha: fromBottom ? 0.32 : 0.18);

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => Anim.ms(300);

  @override
  Duration get reverseTransitionDuration => Anim.ms(200);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) {
    final panel = GroupDropdownPanel(
      groups: groups,
      selected: selected,
      labelOf: labelOf,
      leadingOf: leadingOf,
      allLeading: allLeading,
      title: title,
      allLabel: allLabel,
      favLabel: favLabel,
      addLabel: addLabel,
      renameLabel: renameLabel,
      deleteLabel: deleteLabel,
      onReorder: onReorder,
      onRename: onRename,
      onDelete: onDelete,
      onAdd: onAdd,
      showFav: showFav,
      fromBottom: fromBottom,
    );
    if (fromBottom) return BottomRise(animation: animation, gripBelow: 10, maxHeightFactor: 2 / 3, child: panel);
    final Size screen = MediaQuery.sizeOf(context);
    final EdgeInsets pad = MediaQuery.paddingOf(context);
    final bool fromRightEdge = beside && anchor.center.dx > screen.width / 2;
    final double left = beside ? anchor.right + 6 : math.max(8.0, anchor.left);
    final double right = screen.width - anchor.left + 6;
    final double top = beside ? math.max(pad.top + 8, anchor.top) : anchor.bottom + 6;
    final double maxH = math.max(160.0, screen.height - pad.bottom - 12 - top);
    final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutBack, reverseCurve: Curves.easeInCubic);
    final fade = CurvedAnimation(parent: animation, curve: const Interval(0, 0.5), reverseCurve: const Interval(0.4, 1));
    final Offset origin = fromRightEdge
        ? Offset(anchor.center.dx - (screen.width - right), anchor.center.dy - top)
        : Offset(anchor.center.dx - left, anchor.center.dy - top);
    return Stack(children: [
      Positioned(
        left: fromRightEdge ? null : left,
        right: fromRightEdge ? right : null,
        top: top,
        child: AnimatedBuilder(
          animation: animation,
          builder: (context, child) => Opacity(
            opacity: fade.value.clamp(0.0, 1.0),
            child: Transform.scale(
              scale: 0.12 + 0.88 * curved.value,
              alignment: fromRightEdge ? Alignment.topRight : Alignment.topLeft,
              origin: origin,
              child: child,
            ),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: maxH,
              minWidth: math.min(200.0, (fromRightEdge ? (anchor.left - 14) : (screen.width - left - 8)).clamp(160.0, 280.0).toDouble()),
              maxWidth: (fromRightEdge ? (anchor.left - 14) : (screen.width - left - 8)).clamp(160.0, 280.0).toDouble(),
            ),
            child: panel,
          ),
        ),
      ),
    ]);
  }
}

/// 컴팩트(하단 시트)와 와이드(가운데 창)가 함께 쓰는 그룹 목록 패널
class GroupDropdownPanel extends StatefulWidget {
  const GroupDropdownPanel({
    super.key,
    required this.groups,
    required this.selected,
    required this.labelOf,
    required this.leadingOf,
    required this.allLeading,
    this.title = '',
    required this.allLabel,
    required this.favLabel,
    required this.addLabel,
    required this.renameLabel,
    required this.deleteLabel,
    required this.onReorder,
    required this.onRename,
    required this.onDelete,
    required this.onAdd,
    this.showFav = true,
    this.fromBottom = false,
  });

  final List<String> groups;
  final String selected;
  final String Function(String group) labelOf;
  final Widget Function(String group) leadingOf;
  final Widget allLeading;
  final String title, allLabel, favLabel, addLabel, renameLabel, deleteLabel;
  final void Function(List<String> order) onReorder;
  final Future<String?> Function(String group) onRename;
  final Future<bool> Function(String group) onDelete;
  final Future<String?> Function() onAdd;
  final bool showFav;
  final bool fromBottom;

  @override
  State<GroupDropdownPanel> createState() => _GroupDropdownPanelState();
}

class _GroupDropdownPanelState extends State<GroupDropdownPanel> {
  static const int _maxVisibleGroups = 8;
  static const double _rowExtent = 48.0;

  late List<String> _groups = List.of(widget.groups);
  Offset _grab = Offset.zero;

  GroupDropdownPanel get r => widget;

  Widget _row({
    required Key key,
    required String value,
    required Widget leading,
    required String label,
    VoidCallback? onMore,
    int? dragIndex,
  }) {
    final cs = Theme.of(context).colorScheme;
    final bool sel = value == r.selected;
    final Color mark = AppColors.mark(context);
    return Padding(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => Navigator.of(context).pop(value),
          child: SizedBox(
            height: 46,
            child: Row(children: [
              const SizedBox(width: 10),
              AnimatedContainer(
                duration: Anim.ms(160),
                width: 4,
                height: sel ? 22 : 0,
                decoration: BoxDecoration(color: mark, borderRadius: BorderRadius.circular(2)),
              ),
              const SizedBox(width: 12),
              SizedBox(width: 24, child: Center(child: leading)),
              const SizedBox(width: 12),
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: (Theme.of(context).textTheme.labelLarge ?? const TextStyle()).copyWith(color: cs.onSurface, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              if (onMore != null) ...[
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.more_horiz, size: 20, color: cs.onSurfaceVariant),
                  onPressed: onMore,
                ),
                if (dragIndex != null) ...[
                  const SizedBox(width: 6),
                  Listener(
                    onPointerDown: (_) => BottomRise.holdPull(context, true),
                    onPointerUp: (_) => BottomRise.holdPull(context, false),
                    onPointerCancel: (_) => BottomRise.holdPull(context, false),
                    child: ReorderableDragStartListener(
                      index: dragIndex,
                      child: SizedBox(
                        width: 36,
                        height: 46,
                        child: Icon(Icons.drag_handle, size: 20, color: cs.onSurfaceVariant.withValues(alpha: 0.7)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
              ] else
                const SizedBox(width: 14),
            ]),
          ),
        ),
      ),
    );
  }

  /// 그룹 메뉴: 파일 메뉴(_showFileMenu)와 동일하게 컴팩트는 밑에서 위로(SheetGrip), 와이드는 화면 가운데 카드로 표시
  Future<void> _groupMenu(String g) async {
    HapticFeedback.selectionClick();
    final bool wide = StorageService.simpleStyle;
    final String displayTitle = r.labelOf(g);

    Widget content(BuildContext ctx) {
      final cs = Theme.of(ctx).colorScheme;
      Widget tile(String id, IconData icon, String label, Color? tint) {
        final Color fg = tint ?? cs.onSurface;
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
                    Icon(icon, size: 26, color: fg),
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: fg),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }

      return Padding(
        padding: EdgeInsets.fromLTRB(16, wide ? 18 : 6, 16, wide ? 20 : 18 + MediaQuery.paddingOf(ctx).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!wide) const SheetGrip(below: 12),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
              child: Row(
                children: [
                  SizedBox(width: 22, child: Center(child: r.leadingOf(g))),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: cs.onSurface),
                    ),
                  ),
                ],
              ),
            ),
            Row(
              children: [
                tile('rename', Icons.edit_outlined, r.renameLabel, null),
                const SizedBox(width: 10),
                tile('delete', Icons.delete_outline, r.deleteLabel, Colors.redAccent),
              ],
            ),
          ],
        ),
      );
    }

    String? action;
    if (wide) {
      action = await showViewerDialog<String>(
        context,
        (ctx) => Center(
          child: viewerPanel(
            ctx,
            color: Theme.of(ctx).colorScheme.surfaceContainerLow,
            elevation: 0,
            width: math.min(380, MediaQuery.sizeOf(ctx).width - 40),
            child: content(ctx),
          ),
        ),
      );
    } else {
      action = await showModalBottomSheet<String>(
        context: context,
        sheetAnimationStyle: Anim.off.value ? AnimationStyle.noAnimation : null,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
        constraints: BoxConstraints(maxWidth: math.min(640.0, MediaQuery.sizeOf(context).width - 16)),
        builder: (ctx) => content(ctx),
      );
    }

    if (!mounted || action == null) return;
    if (action == 'rename') {
      final name = await r.onRename(g);
      if (name != null && mounted) {
        setState(() {
          final i = _groups.indexOf(g);
          if (i >= 0) _groups[i] = name;
        });
      }
    } else if (action == 'delete') {
      final ok = await r.onDelete(g);
      if (!mounted || !ok) return;
      if (g == r.selected) {
        Navigator.of(context).pop('전체');
        return;
      }
      setState(() => _groups.remove(g));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final double uiScale = UiScale.of(context);
    final Widget reorderList = ReorderableListView.builder(
        shrinkWrap: true,
        buildDefaultDragHandles: false,
        physics: const ClampingScrollPhysics(),
        padding: EdgeInsets.zero,
        itemCount: _groups.length,
        onReorderStart: (_) {
          HapticFeedback.selectionClick();
          BottomRise.holdPull(context, true);
        },
        onReorderEnd: (_) => BottomRise.holdPull(context, false),
        // ignore: deprecated_member_use
        onReorder: (oldIndex, newIndex) {
          if (newIndex > oldIndex) newIndex -= 1;
          if (newIndex == oldIndex) return;
          setState(() => _groups.insert(newIndex, _groups.removeAt(oldIndex)));
          r.onReorder(List.of(_groups));
        },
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
        itemBuilder: (context, index) {
          final g = _groups[index];
          return Builder(
            key: ValueKey('dd:$g'),
            builder: (rowCtx) => Listener(
              onPointerDown: (e) {
                final box = rowCtx.findRenderObject();
                if (box is RenderBox && box.hasSize) _grab = box.globalToLocal(e.position);
              },
              child: ReorderableDelayedDragStartListener(
                index: index,
                child: _row(
                  key: ValueKey('ddrow:$g'),
                  value: g,
                  leading: r.leadingOf(g),
                  label: r.labelOf(g),
                  onMore: () => _groupMenu(g),
                  dragIndex: index,
                ),
              ),
            ),
          );
        },
      );
    final Widget list = r.fromBottom
        ? reorderList
        : ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: _maxVisibleGroups * _rowExtent),
            child: reorderList,
          );
    return Material(
      color: cs.surfaceContainerHigh,
      elevation: 0,
      borderRadius: r.fromBottom ? BorderRadius.zero : BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: EdgeInsets.only(top: r.fromBottom ? 0 : 8, bottom: 6 + (r.fromBottom ? MediaQuery.paddingOf(context).bottom : 0)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (r.title.isNotEmpty)
              Padding(
                padding: EdgeInsets.fromLTRB(20, r.fromBottom ? 4 : 10, 20, 8),
                child: Text(
                  r.title,
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: cs.onSurface),
                ),
              ),
            _row(key: const ValueKey('dd:all'), value: '전체', leading: r.allLeading, label: r.allLabel),
            if (r.showFav)
              _row(
                key: const ValueKey('dd:fav'),
                value: kFavoritesGroupKey,
                leading: const FavoritesIcon(size: 20),
                label: r.favLabel,
              ),
            if (_groups.isNotEmpty) Divider(height: 9, indent: 12, endIndent: 12, color: cs.outlineVariant),
            Flexible(child: list),
            Divider(height: 9, indent: 12, endIndent: 12, color: cs.outlineVariant),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () async {
                  final name = await r.onAdd();
                  if (name != null && mounted && !_groups.contains(name)) setState(() => _groups.add(name));
                },
                child: SizedBox(
                  height: 44,
                  child: Row(children: [
                    const SizedBox(width: 26),
                    SizedBox(width: 24, child: Icon(Icons.add, size: 20, color: cs.onSurfaceVariant)),
                    const SizedBox(width: 12),
                    Text(r.addLabel, style: TextStyle(fontSize: 15, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
                  ]),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
