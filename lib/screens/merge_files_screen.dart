import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import '../widgets/app_colors.dart';
import '../widgets/file_type_icon.dart';
import '../widgets/pop_dialog.dart';

typedef MergeTr = String Function(String ko, String en, String zh, String ja);

enum MergeKind { pdf, image }

class MergeFilesResult {
  const MergeFilesResult({required this.files, required this.outputName});
  final List<File> files;
  final String outputName;
}

/// PDF 합치기 / 이미지 합치기(CBZ) 전용 전체 화면
/// - 파일 목록 순서 드래그 변경(손잡이), 개별 삭제, 점선 추가 버튼, 생성될 파일 미리보기, 하단 합치기 버튼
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
  final List<File> _files = [];
  final Map<String, int> _sizes = {};
  late String _outputName = widget.defaultOutputName;
  bool _picking = false;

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
    final existing = _files.map((f) => f.path).toSet();
    final added = <File>[];
    for (final f in incoming) {
      if (existing.add(f.path)) {
        added.add(f);
      }
    }
    if (added.isEmpty) return;
    setState(() => _files.addAll(added));
    for (final f in added) {
      try {
        final len = await f.length();
        if (mounted) setState(() => _sizes[f.path] = len);
      } catch (_) {}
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

  int get _totalBytes => _files.fold<int>(0, (sum, f) => sum + (_sizes[f.path] ?? 0));

  Widget _fileItemCard(int index, File file) {
    final cs = Theme.of(context).colorScheme;
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    final Color sig = AppColors.of(context);
    final String name = file.path.split(Platform.pathSeparator).last;
    final String sizeText = _fmtBytes(_sizes[file.path] ?? 0);
    final String ext = name.contains('.') ? name.split('.').last.toLowerCase() : _ext;

    return Padding(
      key: ValueKey('merge-item-${file.path}'),
      padding: const EdgeInsets.only(bottom: 8),
      child: ReorderableDelayedDragStartListener(
        index: index,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: dark ? cs.surfaceContainerHigh : cs.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: dark ? 0.24 : 0.08),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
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
                  onPressed: () => setState(() {
                    _files.removeAt(index);
                  }),
                ),
                // 순서 변경 손잡이
                ReorderableDragStartListener(
                  index: index,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                    child: Icon(Icons.drag_handle_rounded, size: 21, color: cs.onSurfaceVariant.withValues(alpha: 0.8)),
                  ),
                ),
              ],
            ),
          ),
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
    final int count = _files.length;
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
    final int count = _files.length;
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
          Padding(
            padding: const EdgeInsets.only(right: 14),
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
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
              child: Text(
                listLabel,
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant),
              ),
            ),
            Expanded(
              child: _files.isEmpty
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
                      itemCount: _files.length,
                      onReorderStart: (_) => HapticFeedback.selectionClick(),
                      onReorderItem: (oldIndex, newIndex) {
                        setState(() {
                          final item = _files.removeAt(oldIndex);
                          _files.insert(newIndex, item);
                        });
                      },
                      footer: Padding(
                        padding: const EdgeInsets.only(top: 2, bottom: 8),
                        child: _dashedAddButton(),
                      ),
                      itemBuilder: (ctx, i) => _fileItemCard(i, _files[i]),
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
                  SizedBox(
                    height: 52,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: sig,
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: cs.surfaceContainerHighest,
                        disabledForegroundColor: cs.onSurfaceVariant.withValues(alpha: 0.55),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      onPressed: canMerge
                          ? () => Navigator.pop(
                                context,
                                MergeFilesResult(files: List<File>.of(_files), outputName: _outputName),
                              )
                          : null,
                      child: Text(
                        ctaLabel,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          shadows: canMerge ? AppColors.whiteTextShadows : null,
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
