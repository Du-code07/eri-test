import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import '../services/library_nav.dart';
import '../widgets/app_colors.dart';
import '../widgets/file_type_icon.dart';
import '../widgets/morph_icons.dart';
import '../widgets/pop_dialog.dart';
import '../widgets/ui_scale.dart';

typedef MergeTr = String Function(String ko, String en, String zh, String ja);

enum MergeKind { pdf, image }

class MergeFilesResult {
  const MergeFilesResult({required this.files, required this.outputName});
  final List<File> files;
  final String outputName;
}

class _MergeEntry {
  const _MergeEntry({required this.id, required this.file});
  final int id;
  final File file;
}

/// PDF 합치기 / 이미지 합치기(CBZ) 전용 전체 화면
/// - 모두 삭제(휴지통), 오름차순/내림차순 정렬, 도구 설정과 동일한 손잡이 드래그 순서 변경,
///   점선 추가 버튼, 생성될 파일 미리보기, 하단 합치기 버튼
class MergeFilesScreen extends StatefulWidget {
  const MergeFilesScreen({
    super.key,
    required this.kind,
    required this.tr,
    required this.onPickFiles,
    required this.defaultOutputName,
    this.initialFiles = const [],
  });

  final MergeKind kind;
  final MergeTr tr;
  final Future<List<File>> Function() onPickFiles;
  final String defaultOutputName;
  final List<File> initialFiles;

  @override
  State<MergeFilesScreen> createState() => _MergeFilesScreenState();
}

class _MergeFilesScreenState extends State<MergeFilesScreen> {
  final List<_MergeEntry> _entries = [];
  final Map<String, int> _sizes = {};
  late String _outputName = widget.defaultOutputName;
  bool _picking = false;
  String? _sortOrder; // 'asc' | 'desc' | null
  int _nextId = 1;
  Offset _grab = Offset.zero;

  bool get _isPdf => widget.kind == MergeKind.pdf;
  String get _ext => _isPdf ? 'pdf' : 'cbz';
  MergeTr get _tr => widget.tr;

  @override
  void initState() {
    super.initState();
    if (widget.initialFiles.isNotEmpty) {
      _addFiles(widget.initialFiles);
    }
  }

  Future<void> _addFiles(List<File> incoming) async {
    final existing = _entries.map((e) => e.file.path).toSet();
    final added = <File>[];
    for (final f in incoming) {
      if (existing.add(f.path)) {
        added.add(f);
      }
    }
    if (added.isEmpty) return;
    setState(() {
      for (final f in added) {
        _entries.add(_MergeEntry(id: _nextId++, file: f));
      }
      if (_sortOrder != null) _applySort(_sortOrder!);
    });
    for (final f in added) {
      try {
        final len = await f.length();
        if (mounted) setState(() => _sizes[f.path] = len);
      } catch (_) {}
    }
  }

  void _applySort(String order) {
    _entries.sort((a, b) {
      final na = a.file.path.split(Platform.pathSeparator).last;
      final nb = b.file.path.split(Platform.pathSeparator).last;
      final cmp = LibraryNav.naturalCompare(na, nb);
      return order == 'desc' ? -cmp : cmp;
    });
  }

  void _setSort(String order) {
    setState(() {
      _sortOrder = order;
      _applySort(order);
    });
  }

  Future<void> _clearAll() async {
    if (_entries.isEmpty) return;
    final ok = await showPopDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        title: Text(_tr('모두 삭제', 'Delete All', '全部删除', 'すべて削除')),
        content: Text(
          _tr(
            '목록의 모든 파일을 삭제할까요?',
            'Remove all files from the list?',
            '确定从列表中删除所有文件吗？',
            'リストのすべてのファイルを削除しますか？',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dCtx, false), child: Text(_tr('취소', 'Cancel', '取消', 'キャンセル'))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(dCtx, true),
            child: Text(_tr('삭제', 'Delete', '删除', '削除')),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      setState(() {
        _entries.clear();
        _sortOrder = null;
      });
    }
  }

  Future<void> _pickMore() async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final picked = await widget.onPickFiles();
      if (mounted && picked.isNotEmpty) {
        await _addFiles(picked);
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _editOutputName() async {
    final ctrl = TextEditingController(text: _outputName);
    final res = await showPopDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_tr('파일 이름', 'File Name', '文件名称', 'ファイル名')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            suffixText: '.$_ext',
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(_tr('취소', 'Cancel', '取消', 'キャンセル'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(_tr('확인', 'OK', '确定', 'OK')),
          ),
        ],
      ),
    );
    if (res != null && res.isNotEmpty && mounted) {
      final clean = res.replaceAll(RegExp(r'\.(pdf|cbz)$', caseSensitive: false), '').trim();
      if (clean.isNotEmpty) setState(() => _outputName = clean);
    }
  }

  String _fmtBytes(int b) {
    if (b <= 0) return '';
    if (b < 1024) return '${b}B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  int get _totalBytes => _entries.fold<int>(0, (sum, e) => sum + (_sizes[e.file.path] ?? 0));

  Widget _fileItemRow(int index, _MergeEntry entry) {
    final cs = Theme.of(context).colorScheme;
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    final Color sig = AppColors.of(context);
    final File file = entry.file;
    final String name = file.path.split(Platform.pathSeparator).last;
    final String sizeText = _fmtBytes(_sizes[file.path] ?? 0);
    final String ext = name.contains('.') ? name.split('.').last.toLowerCase() : _ext;

    return RepaintBoundary(
      key: ValueKey('merge-item-${entry.id}'),
      child: Builder(
        builder: (rowCtx) => Listener(
          onPointerDown: (e) {
            final box = rowCtx.findRenderObject();
            if (box is RenderBox && box.hasSize) _grab = box.globalToLocal(e.position);
          },
          child: ReorderableDelayedDragStartListener(
            index: index,
            child: Container(
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(
                color: dark ? cs.surfaceContainerHigh : cs.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
              ),
              padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
              child: Row(
                children: [
                  // 순서 번호 배지
                  Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: sig.withValues(alpha: dark ? 0.28 : 0.16),
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '${index + 1}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: dark ? Colors.white : Color.lerp(sig, Colors.black, 0.35),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  // 파일 아이콘 (PDF는 PDF 아이콘, 이미지는 파일 모양 썸네일)
                  if (_isPdf)
                    FileTypeIcon(ext: 'pdf', size: 28)
                  else
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Container(
                        width: 28,
                        height: 34,
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerHighest,
                          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.5), width: 0.8),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Image.file(
                          file,
                          width: 28,
                          height: 34,
                          fit: BoxFit.cover,
                          cacheWidth: 96,
                          errorBuilder: (_, __, ___) => FileTypeIcon(ext: ext, size: 24),
                        ),
                      ),
                    ),
                  const SizedBox(width: 11),
                  // 파일 이름 + 용량
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: cs.onSurface),
                        ),
                        if (sizeText.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              sizeText,
                              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                            ),
                          ),
                      ],
                    ),
                  ),
                  // 개별 삭제 버튼
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close_rounded, size: 18, color: cs.onSurfaceVariant),
                    tooltip: _tr('제외', 'Remove', '移除', '削除'),
                    onPressed: () => setState(() => _entries.removeAt(index)),
                  ),
                  const SizedBox(width: 10),
                  // 순서 변경 손잡이 (도구 설정과 동일한 방식)
                  ReorderableDragStartListener(
                    index: index,
                    child: SizedBox(
                      width: 36,
                      height: 40,
                      child: Icon(Icons.drag_handle, size: 20, color: cs.onSurfaceVariant.withValues(alpha: 0.7)),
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

  Widget _sortChip(String order, String label) {
    final cs = Theme.of(context).colorScheme;
    final Color sig = AppColors.of(context);
    final bool selected = _sortOrder == order;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: _entries.isEmpty ? null : () => _setSort(order),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 15,
              height: 15,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? sig : cs.onSurfaceVariant.withValues(alpha: _entries.isEmpty ? 0.35 : 0.7),
                  width: 1.7,
                ),
              ),
              alignment: Alignment.center,
              child: selected
                  ? Container(
                      width: 7.5,
                      height: 7.5,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: sig),
                    )
                  : null,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                color: _entries.isEmpty
                    ? cs.onSurfaceVariant.withValues(alpha: 0.45)
                    : (selected ? cs.onSurface : cs.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dashedAddButton() {
    final cs = Theme.of(context).colorScheme;
    final String label = _isPdf
        ? _tr('+ PDF 추가', '+ Add PDF', '+ 添加 PDF', '+ PDFを追加')
        : _tr('+ 이미지 추가', '+ Add Images', '+ 添加图片', '+ 画像を追加');
    return CustomPaint(
      painter: _DashedRRectPainter(
        color: cs.outlineVariant.withValues(alpha: 0.85),
        radius: 14,
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: _picking ? null : _pickMore,
          child: SizedBox(
            height: 50,
            child: Center(
              child: _picking
                  ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: cs.onSurfaceVariant))
                  : Text(
                      label,
                      style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _previewCard() {
    final cs = Theme.of(context).colorScheme;
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    final Color sig = AppColors.of(context);
    final int count = _entries.length;
    final String totalSize = _fmtBytes(_totalBytes);

    final String caption = _isPdf
        ? _tr('생성될 PDF 파일', 'Output PDF File', '生成的 PDF 文件', '作成されるPDFファイル')
        : _tr('생성될 CBZ 파일', 'Output CBZ File', '生成的 CBZ 文件', '作成されるCBZファイル');

    final String summary = count == 0
        ? (_isPdf
            ? _tr('PDF 파일을 추가해 주세요', 'Please add PDF files', '请添加 PDF 文件', 'PDFファイルを追加してください')
            : _tr('이미지를 추가해 주세요', 'Please add images', '请添加图片', '画像を追加してください'))
        : (_isPdf
            ? _tr(
                'PDF · $count개 파일${totalSize.isEmpty ? '' : ' · $totalSize'}',
                'PDF · $count file(s)${totalSize.isEmpty ? '' : ' · $totalSize'}',
                'PDF · $count 个文件${totalSize.isEmpty ? '' : ' · $totalSize'}',
                'PDF · $count 個のファイル${totalSize.isEmpty ? '' : ' · $totalSize'}',
              )
            : _tr(
                'CBZ · 이미지 $count장${totalSize.isEmpty ? '' : ' · $totalSize'}',
                'CBZ · $count image(s)${totalSize.isEmpty ? '' : ' · $totalSize'}',
                'CBZ · $count 张图片${totalSize.isEmpty ? '' : ' · $totalSize'}',
                'CBZ · 画像 $count 枚${totalSize.isEmpty ? '' : ' · $totalSize'}',
              ));

    return Material(
      color: dark ? cs.surfaceContainerHigh : cs.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: sig.withValues(alpha: count > 0 ? 0.65 : 0.25), width: 1.4),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _editOutputName,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
          child: Row(
            children: [
              FileTypeIcon(ext: _ext, size: 34),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(caption, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: cs.onSurfaceVariant)),
                    const SizedBox(height: 2),
                    Text(
                      '$_outputName.$_ext',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, color: cs.onSurface),
                    ),
                    const SizedBox(height: 2),
                    Text(summary, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                  ],
                ),
              ),
              Icon(Icons.edit_outlined, size: 18, color: cs.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    final Color sig = AppColors.of(context);
    final double uiScale = UiScale.of(context);
    final int count = _entries.length;
    final bool canMerge = count > 0;

    final String title = _isPdf
        ? _tr('PDF 합치기', 'Merge PDFs', '合并 PDF', 'PDF結合')
        : _tr('이미지 합치기', 'Merge Images', '合并图片', '画像結合');
    final String listLabel = _isPdf
        ? _tr('묶을 PDF 목록', 'PDFs to Merge', '要合并的 PDF 列表', '結合するPDF一覧')
        : _tr('묶을 이미지 목록', 'Images to Merge', '要合并的图片列表', '結合する画像一覧');
    final String actionHint = _isPdf
        ? _tr('하나의 PDF로 저장', 'Save as a single PDF', '保存为一个 PDF', '1つのPDFとして保存')
        : _tr('CBZ 파일로 압축 저장', 'Compress and save as CBZ', '压缩保存为 CBZ 文件', 'CBZファイルに圧縮保存');
    final String ctaLabel = _isPdf
        ? _tr('PDF로 합치기', 'Merge into PDF', '合并为 PDF', 'PDFに結合')
        : _tr('CBZ로 합치기', 'Merge into CBZ', '合并为 CBZ', 'CBZに結合');

    return Scaffold(
      appBar: AppBar(
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
        actions: [
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: _tr('모두 삭제', 'Delete All', '全部删除', 'すべて削除'),
            icon: TrashLidIcon(
              open: false,
              size: 20,
              color: count > 0 ? cs.onSurface : cs.onSurfaceVariant.withValues(alpha: 0.38),
            ),
            onPressed: count > 0 ? _clearAll : null,
          ),
          Padding(
            padding: const EdgeInsets.only(right: 14, left: 2),
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                decoration: BoxDecoration(
                  color: sig.withValues(alpha: dark ? 0.28 : 0.16),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  _tr('$count개 선택', '$count selected', '已选 $count 个', '$count個選択'),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: dark ? Colors.white : Color.lerp(sig, Colors.black, 0.35),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 14, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      listLabel,
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant),
                    ),
                  ),
                  _sortChip('asc', _tr('오름차순', 'Ascending', '升序', '昇順')),
                  const SizedBox(width: 2),
                  _sortChip('desc', _tr('내림차순', 'Descending', '降序', '降順')),
                ],
              ),
            ),
            Expanded(
              child: _entries.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _dashedAddButton(),
                        ],
                      ),
                    )
                  : ReorderableListView.builder(
                      padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                      buildDefaultDragHandles: false,
                      physics: const ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                      itemCount: _entries.length,
                      onReorderStart: (_) => HapticFeedback.selectionClick(),
                      onReorderItem: (oldIndex, newIndex) {
                        setState(() {
                          final item = _entries.removeAt(oldIndex);
                          _entries.insert(newIndex.clamp(0, _entries.length), item);
                          _sortOrder = null;
                        });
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
                              borderRadius: BorderRadius.circular(14),
                              child: c!,
                            ),
                          ),
                          child: child,
                        ),
                      ),
                      footer: Padding(
                        padding: const EdgeInsets.only(top: 2, bottom: 8),
                        child: _dashedAddButton(),
                      ),
                      itemBuilder: (ctx, i) => _fileItemRow(i, _entries[i]),
                    ),
            ),
            // 하단 고정 영역: 화살표 안내 + 생성될 파일 미리보기 + 합치기 버튼
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 6, 18, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          color: sig.withValues(alpha: dark ? 0.28 : 0.16),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.arrow_downward_rounded,
                          size: 14,
                          color: dark ? Colors.white : Color.lerp(sig, Colors.black, 0.35),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        actionHint,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _previewCard(),
                  const SizedBox(height: 14),
                  // 비활성화 시 음영/번짐 없이 파일 탐색 타일처럼 선명하게 흐림(Opacity 0.45) 처리
                  Opacity(
                    opacity: canMerge ? 1.0 : 0.45,
                    child: Material(
                      color: canMerge ? sig : cs.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(14),
                      elevation: 0,
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: canMerge
                            ? () => Navigator.pop(
                                  context,
                                  MergeFilesResult(
                                    files: [for (final e in _entries) e.file],
                                    outputName: _outputName,
                                  ),
                                )
                            : null,
                        child: SizedBox(
                          height: 52,
                          child: Center(
                            child: Text(
                              ctaLabel,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: canMerge ? Colors.white : cs.onSurface,
                                shadows: canMerge ? AppColors.whiteTextShadows : null,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DashedRRectPainter extends CustomPainter {
  const _DashedRRectPainter({required this.color, required this.radius});
  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3;
    final RRect rrect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0.65, 0.65, size.width - 1.3, size.height - 1.3),
      Radius.circular(radius),
    );
    final Path path = Path()..addRRect(rrect);
    const double dashW = 6.0;
    const double dashGap = 4.5;
    for (final metric in path.computeMetrics()) {
      double dist = 0.0;
      while (dist < metric.length) {
        final double next = (dist + dashW).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(dist, next), paint);
        dist += dashW + dashGap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRRectPainter old) => old.color != color || old.radius != radius;
}
