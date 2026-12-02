import 'package:flutter/material.dart';

/// 선으로 그린 아이콘의 안쪽을 이 색으로 채움 (시그니쳐 색 칸 안에서도 아이콘 안쪽이 초록으로 물들지 않게)
class IconInnerFill extends InheritedWidget {
  const IconInnerFill({super.key, required this.color, required super.child});

  final Color color;

  static Color? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<IconInnerFill>()?.color;

  @override
  bool updateShouldNotify(IconInnerFill old) => old.color != color;
}

/// 그룹 폴더 아이콘 (선). [IconInnerFill] 안에서는 안쪽을 채움
class GroupFolderIcon extends StatelessWidget {
  const GroupFolderIcon({super.key, this.size = 20, this.color});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final fill = IconInnerFill.of(context);
    final icon = Icon(Icons.folder_outlined, size: size, color: color);
    if (fill == null) return icon;
    return SizedBox.square(dimension: size, child: Stack(alignment: Alignment.center, children: [Icon(Icons.folder, size: size, color: fill), icon]));
  }
}

/// 서재에서 파일 이름 앞에 보이는 형식 아이콘.
/// 워드·엑셀·파워포인트·PDF·한글은 종이 모양 안에 글자(W·X·P·P·ㅎ)를 넣고 형식별 색으로 보여 준다.
class FileTypeIcon extends StatelessWidget {
  const FileTypeIcon({super.key, required this.ext, this.size = 24, this.fallbackColor = Colors.indigo, this.epubColor, this.color});

  /// 정해진 형식 색 대신 쓸 색 (설정 화면의 한 가지 색 아이콘 등)
  final Color? color;

  final String ext;
  final double size;
  final Color fallbackColor;

  /// EPUB 책 색 (없으면 기본 갈색)
  final Color? epubColor;

  /// 글자 아이콘을 쓰는 형식: (글자, 색)
  static (String, Color)? lettered(String ext) {
    switch (ext.toLowerCase()) {
      case 'pdf':
        return ('P', const Color(0xFFE53935)); // 빨강
      case 'doc':
      case 'docx':
        return ('W', const Color(0xFF1E6FD9)); // 파랑
      case 'xls':
      case 'xlsx':
      case 'xlsm':
        return ('X', const Color(0xFF1E8E3E)); // 초록
      case 'ppt':
      case 'pptx':
        return ('P', const Color(0xFFF57C00)); // 주황
      case 'hwp':
      case 'hwpx':
        return ('ㅎ', const Color(0xFF29B6F6)); // 한글: 하늘색
      case 'cbz':
        return ('C', const Color(0xFFFBC02D)); // 만화(CBZ): 노랑
    }
    return null;
  }

  static const Color epubBrown = Color(0xFF795548); // EPUB: 갈색

  @override
  Widget build(BuildContext context) {
    final mark = lettered(ext);
    if (mark == null) {
      switch (ext.toLowerCase()) {
        case 'epub':
          return _EpubIcon(size: size, color: this.color ?? epubColor ?? epubBrown, bookmarkColor: this.color, fill: IconInnerFill.of(context));
        case 'txt':
          // 다른 형식처럼 끝이 접힌 종이 + 안에 줄 2개, 검은색 (어두운 화면에서는 밝게)
          return _TxtIcon(size: size, color: Theme.of(context).brightness == Brightness.dark ? Colors.white70 : Colors.black87);
      }
      // 그 밖의 형식: 빈 종이
      final fill = IconInnerFill.of(context);
      final Color c = this.color ?? fallbackColor;
      return SizedBox.square(
        dimension: size,
        child: Stack(alignment: Alignment.center, children: [
          if (fill != null) Icon(Icons.insert_drive_file, size: size, color: fill),
          Icon(Icons.insert_drive_file_outlined, size: size, color: c),
        ]),
      );
    }
    final (letter, typeColor) = mark;
    final Color color = this.color ?? typeColor;
    // 한글 자모(ㅎ)는 글자 상자 안에서 작게 그려지므로 조금 크게
    final bool jamo = letter == 'ㅎ';
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (IconInnerFill.of(context) != null) Icon(Icons.insert_drive_file, size: size, color: IconInnerFill.of(context)),
          Icon(Icons.insert_drive_file_outlined, size: size, color: color),
          // 종이 모양 안쪽(접힌 귀 아래) 가운데에 글자
          Positioned(
            left: 0,
            right: 0,
            top: size * (jamo ? 0.27 : 0.33),
            child: Text(
              letter,
              textAlign: TextAlign.center,
              textScaler: TextScaler.noScaling,
              style: TextStyle(
                color: color,
                fontSize: size * (jamo ? 0.56 : 0.42),
                height: 1.0,
                fontWeight: FontWeight.w900,
                letterSpacing: 0,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// TXT: 접힌 종이 안에 가로줄 2개
class _TxtIcon extends StatelessWidget {
  const _TxtIcon({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final double line = (size * 0.075).clamp(1.2, 3.0).toDouble();
    Widget bar(double width) => Container(width: size * width, height: line, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(line)));
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (IconInnerFill.of(context) != null) Icon(Icons.insert_drive_file, size: size, color: IconInnerFill.of(context)),
          Icon(Icons.insert_drive_file_outlined, size: size, color: color),
          Positioned(
            top: size * 0.48,
            left: size * 0.30,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                bar(0.40),
                SizedBox(height: size * 0.09),
                bar(0.30),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// EPUB: 갈색 직사각형(책) 안에 줄 3개 + 오른쪽 끝에 노란 책갈피
class _EpubIcon extends StatelessWidget {
  const _EpubIcon({required this.size, required this.color, this.bookmarkColor, this.fill});

  final Color? fill;

  final double size;
  final Color color;

  /// 책갈피 색 (없으면 노랑). 한 가지 색 아이콘(설정 화면 등)은 아이콘 색과 같게
  final Color? bookmarkColor;

  @override
  Widget build(BuildContext context) =>
      SizedBox.square(dimension: size, child: CustomPaint(painter: _EpubIconPainter(color, bookmarkColor ?? const Color(0xFFFFC107), fill)));
}

class _EpubIconPainter extends CustomPainter {
  _EpubIconPainter(this.color, this.bookmarkColor, [this.fill]);

  final Color color;
  final Color? fill;
  final Color bookmarkColor;

  @override
  void paint(Canvas canvas, Size size) {
    final double u = size.width / 24.0;
    canvas.save();
    canvas.scale(u);
    // 직사각형 (다른 파일 아이콘의 종이와 같은 크기)
    if (fill != null) {
      canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTRB(5.0, 3.0, 19.0, 21.0), const Radius.circular(1.6)), Paint()..color = fill!);
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTRB(5.0, 3.0, 19.0, 21.0), const Radius.circular(1.6)),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
    );
    // 안의 줄 3개 (첫 줄은 책갈피 왼쪽까지만)
    final bar = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(const Offset(8.2, 9.2), const Offset(11.6, 9.2), bar);
    canvas.drawLine(const Offset(8.2, 13.4), const Offset(15.8, 13.4), bar);
    canvas.drawLine(const Offset(8.2, 17.4), const Offset(15.8, 17.4), bar);
    canvas.restore();
    // 오른쪽 끝 노란 책갈피 (윗변에 걸려 아래로)
    canvas.save();
    canvas.translate(13.6 * u, 3.0 * u);
    _BookmarkPainter(bookmarkColor).paint(canvas, Size(3.6 * u, 8.0 * u));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_EpubIconPainter old) => old.color != color || old.bookmarkColor != bookmarkColor || old.fill != fill;
}

class _BookmarkPainter extends CustomPainter {
  _BookmarkPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width, h = size.height;
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(w, 0)
      ..lineTo(w, h)
      ..lineTo(w / 2, h - w * 0.55)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_BookmarkPainter old) => old.color != color;
}


/// 한글(ㅎ)과 워드(W) 아이콘을 겹친 모양 (설정의 '한글·워드 글꼴')
class DocPairIcon extends StatelessWidget {
  const DocPairIcon({super.key, this.size = 24, this.color});
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.onSurface;
    final double s = size * 0.78;
    final double offset = size - s;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        children: [
          // 뒤 장(ㅎ)에서 앞 장(W)이 겹치는 영역만 투명하게(ClipPath) 파내어 어떤 AppBar/스크롤 배경 위에서도 색 차이가 없게 함
          Positioned(
            left: 0,
            top: 0,
            child: ClipPath(
              clipper: _DocPairBackClipper(cutRect: Rect.fromLTWH(offset - 0.6, offset - 0.6, s + 1.2, s + 1.2), radius: s * 0.14),
              child: FileTypeIcon(ext: 'hwp', size: s, color: c),
            ),
          ),
          Positioned(
            right: 0,
            bottom: 0,
            child: FileTypeIcon(ext: 'docx', size: s, color: c),
          ),
        ],
      ),
    );
  }
}

class _DocPairBackClipper extends CustomClipper<Path> {
  const _DocPairBackClipper({required this.cutRect, required this.radius});
  final Rect cutRect;
  final double radius;

  @override
  Path getClip(Size size) {
    final Path full = Path()..addRect(Offset.zero & size);
    final Path cut = Path()..addRRect(RRect.fromRectAndRadius(cutRect, Radius.circular(radius)));
    return Path.combine(PathOperation.difference, full, cut);
  }

  @override
  bool shouldReclip(covariant _DocPairBackClipper old) => old.cutRect != cutRect || old.radius != radius;
}

/// 언어 아이콘: 한글 'ㄱ'과 영문 'A'를 겹쳐 한 글자처럼
class LanguageGlyphIcon extends StatelessWidget {
  const LanguageGlyphIcon({super.key, this.size = 24, this.color, this.shadows});
  final double size;
  final Color? color;
  final List<Shadow>? shadows;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.onSurface;
    TextStyle st(double f) => TextStyle(color: c, fontSize: f, height: 1.0, fontWeight: FontWeight.w800, letterSpacing: 0, shadows: shadows);
    return SizedBox.square(
      dimension: size,
      child: Stack(
        children: [
          Positioned(left: size * 0.02, top: size * 0.02, child: Text('ㄱ', textScaler: TextScaler.noScaling, style: st(size * 0.62))),
          Positioned(right: size * 0.0, bottom: size * 0.0, child: Text('A', textScaler: TextScaler.noScaling, style: st(size * 0.60))),
        ],
      ),
    );
  }
}
