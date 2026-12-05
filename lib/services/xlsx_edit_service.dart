import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'xlsx_formula_engine.dart';

/// 병합된 셀 범위
class XlsxMergeRange {
  final int top;
  final int left;
  final int bottom;
  final int right;

  const XlsxMergeRange(this.top, this.left, this.bottom, this.right);

  bool contains(int row, int col) => row >= top && row <= bottom && col >= left && col <= right;

  String get topLeftAddr => '${XlsxFormulaEngine.indexToCol(left)}$top';
  String get rangeAddr => '$topLeftAddr:${XlsxFormulaEngine.indexToCol(right)}$bottom';
}

/// 셀 서식 요약 (편집 도구 막대 표시용)
class XlsxCellFormat {
  final bool bold;
  final bool italic;
  final bool underline;
  final int fontSizePt;
  final String? textColorHex; // '#RRGGBB'
  final String? bgColorHex; // '#RRGGBB'
  final String align; // 'left' | 'center' | 'right' | ''
  final int numFmtId;

  const XlsxCellFormat({
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.fontSizePt = 11,
    this.textColorHex,
    this.bgColorHex,
    this.align = '',
    this.numFmtId = 0,
  });
}

/// 셀 하나의 메모리 표현
class XlsxCellData {
  final int row;
  final int col;
  String? formula;
  XlsxVal value;
  String? styleAttr;
  bool edited;

  XlsxCellData({
    required this.row,
    required this.col,
    this.formula,
    this.value = const XlsxVal.empty(),
    this.styleAttr,
    this.edited = false,
  });

  XlsxCellData copy() => XlsxCellData(
        row: row,
        col: col,
        formula: formula,
        value: value,
        styleAttr: styleAttr,
        edited: edited,
      );
}

class _SheetModel {
  final String name;
  final String archivePath;
  final Map<String, XlsxCellData> cells;
  final List<XlsxMergeRange> merges;
  bool modified = false;

  _SheetModel({
    required this.name,
    required this.archivePath,
    required this.cells,
    required this.merges,
  });
}

class _CellUndoEntry {
  final int sheetIdx;
  final int row;
  final int col;
  final XlsxCellData? before;
  final XlsxCellData? after;

  const _CellUndoEntry(this.sheetIdx, this.row, this.col, this.before, this.after);
}

/// `.xlsx` / `.xlsm` 워크북 편집·서식(styles.xml)·병합 셀·52개 함수 계산·저장 서비스
class XlsxWorkbookEditor {
  final Uint8List originalBytes;
  final List<_SheetModel> _sheets;
  final XmlDocument _stylesDoc;
  bool _stylesModified = false;
  final List<_CellUndoEntry> _undo = [];
  final List<_CellUndoEntry> _redo = [];
  bool _dirty = false;

  XlsxWorkbookEditor._(this.originalBytes, this._sheets, this._stylesDoc);

  bool get dirty => _dirty;
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  int get sheetCount => _sheets.length;
  List<String> get sheetNames => [for (final s in _sheets) s.name];

  static String _key(int row, int col) => '$row:$col';

  static const String _minimalStylesXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
      '<fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>'
      '<fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>'
      '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>'
      '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
      '<cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/></cellXfs>'
      '</styleSheet>';

  static Future<XlsxWorkbookEditor?> openFile(String filePath) async {
    final File f = File(filePath);
    if (!await f.exists()) return null;
    final Uint8List bytes = await f.readAsBytes();
    return openBytes(bytes);
  }

  static XlsxWorkbookEditor? openBytes(Uint8List bytes) {
    try {
      final Archive archive = ZipDecoder().decodeBytes(bytes);
      final ArchiveFile? wbFile = archive.findFile('xl/workbook.xml');
      if (wbFile == null) return null;

      // styles.xml 파싱 (없으면 최소 기본 styles.xml 생성)
      XmlDocument stylesDoc;
      final ArchiveFile? stylesFile = archive.findFile('xl/styles.xml');
      if (stylesFile != null) {
        stylesDoc = XmlDocument.parse(utf8.decode(stylesFile.content as List<int>, allowMalformed: true));
      } else {
        stylesDoc = XmlDocument.parse(_minimalStylesXml);
      }

      // 관계 파일 파싱
      final Map<String, String> rels = {};
      final ArchiveFile? relsFile = archive.findFile('xl/_rels/workbook.xml.rels');
      if (relsFile != null) {
        final XmlDocument relsDoc = XmlDocument.parse(utf8.decode(relsFile.content as List<int>, allowMalformed: true));
        for (final el in relsDoc.descendants.whereType<XmlElement>()) {
          if (el.name.local == 'Relationship') {
            final id = el.getAttribute('Id');
            final target = el.getAttribute('Target');
            if (id != null && target != null) rels[id] = _normalizeTarget(target);
          }
        }
      }

      // sharedStrings.xml 파싱
      final List<String> sharedStrings = [];
      final ArchiveFile? ssFile = archive.findFile('xl/sharedStrings.xml');
      if (ssFile != null) {
        final XmlDocument ssDoc = XmlDocument.parse(utf8.decode(ssFile.content as List<int>, allowMalformed: true));
        for (final si in ssDoc.descendants.whereType<XmlElement>()) {
          if (si.name.local == 'si') {
            final buf = StringBuffer();
            for (final t in si.descendants.whereType<XmlElement>()) {
              if (t.name.local == 't') buf.write(t.innerText);
            }
            sharedStrings.add(buf.toString());
          }
        }
      }

      // 시트 및 병합 셀 파싱
      final XmlDocument wbDoc = XmlDocument.parse(utf8.decode(wbFile.content as List<int>, allowMalformed: true));
      final List<_SheetModel> sheets = [];
      for (final el in wbDoc.descendants.whereType<XmlElement>()) {
        if (el.name.local != 'sheet') continue;
        final name = el.getAttribute('name') ?? 'Sheet${sheets.length + 1}';
        String? rId;
        for (final attr in el.attributes) {
          if (attr.name.local == 'id') { rId = attr.value; break; }
        }
        final String target = (rId != null && rels.containsKey(rId))
            ? rels[rId]!
            : 'xl/worksheets/sheet${sheets.length + 1}.xml';
        final ArchiveFile? sheetFile = archive.findFile(target);
        final Map<String, XlsxCellData> cells = {};
        final List<XlsxMergeRange> merges = [];
        if (sheetFile != null) {
          final XmlDocument sheetDoc = XmlDocument.parse(utf8.decode(sheetFile.content as List<int>, allowMalformed: true));
          for (final mc in sheetDoc.descendants.whereType<XmlElement>()) {
            if (mc.name.local == 'mergeCell') {
              final ref = mc.getAttribute('ref');
              if (ref != null && ref.contains(':')) {
                final parts = ref.split(':');
                final a = XlsxFormulaEngine.parseCellRef(parts[0]);
                final b = XlsxFormulaEngine.parseCellRef(parts[1]);
                if (a != null && b != null) {
                  merges.add(XlsxMergeRange(
                    a.$1 < b.$1 ? a.$1 : b.$1,
                    a.$2 < b.$2 ? a.$2 : b.$2,
                    a.$1 > b.$1 ? a.$1 : b.$1,
                    a.$2 > b.$2 ? a.$2 : b.$2,
                  ));
                }
              }
            }
          }
          for (final c in sheetDoc.descendants.whereType<XmlElement>()) {
            if (c.name.local != 'c') continue;
            final ref = c.getAttribute('r');
            if (ref == null) continue;
            final parsed = XlsxFormulaEngine.parseCellRef(ref);
            if (parsed == null) continue;
            final String? tAttr = c.getAttribute('t');
            final String? sAttr = c.getAttribute('s');
            String? formula;
            String? rawV;
            String? inlineStr;
            for (final child in c.childElements) {
              final loc = child.name.local;
              if (loc == 'f') {
                final ft = child.innerText.trim();
                if (ft.isNotEmpty) formula = ft;
              } else if (loc == 'v') {
                rawV = child.innerText;
              } else if (loc == 'is') {
                final buf = StringBuffer();
                for (final t in child.descendants.whereType<XmlElement>()) {
                  if (t.name.local == 't') buf.write(t.innerText);
                }
                inlineStr = buf.toString();
              }
            }
            final XlsxVal val = _decodeCellVal(tAttr, rawV, inlineStr, sharedStrings);
            cells[_key(parsed.$1, parsed.$2)] = XlsxCellData(
              row: parsed.$1,
              col: parsed.$2,
              formula: formula,
              value: val,
              styleAttr: sAttr,
            );
          }
        }
        sheets.add(_SheetModel(name: name, archivePath: target, cells: cells, merges: merges));
      }
      if (sheets.isEmpty) return null;
      return XlsxWorkbookEditor._(bytes, sheets, stylesDoc);
    } catch (_) {
      return null;
    }
  }

  static String _normalizeTarget(String target) {
    String p = target.replaceAll('\\', '/');
    if (p.startsWith('/')) p = p.substring(1);
    if (!p.startsWith('xl/')) p = 'xl/$p';
    final List<String> parts = [];
    for (final seg in p.split('/')) {
      if (seg == '..' && parts.isNotEmpty) {
        parts.removeLast();
      } else if (seg.isNotEmpty && seg != '.') {
        parts.add(seg);
      }
    }
    return parts.join('/');
  }

  static XlsxVal _decodeCellVal(String? tAttr, String? rawV, String? inlineStr, List<String> sharedStrings) {
    if (tAttr == 'inlineStr') return XlsxVal.str(inlineStr ?? '');
    if (tAttr == 's') {
      final idx = int.tryParse(rawV ?? '');
      if (idx != null && idx >= 0 && idx < sharedStrings.length) return XlsxVal.str(sharedStrings[idx]);
      return const XlsxVal.str('');
    }
    if (tAttr == 'str') return XlsxVal.str(rawV ?? '');
    if (tAttr == 'b') return XlsxVal.boolVal(rawV == '1' || rawV?.toUpperCase() == 'TRUE');
    if (tAttr == 'e') return XlsxVal.err(rawV ?? '#VALUE!');
    if (rawV == null || rawV.isEmpty) return const XlsxVal.empty();
    final d = double.tryParse(rawV);
    return d != null ? XlsxVal.num(d) : XlsxVal.str(rawV);
  }

  /// 병합 셀에 속하면 (anchorRow, anchorCol, displayLabel, selectionRange) 반환
  (int, int, String, String) resolveSelection(int sheetIdx, int row, int col) {
    if (sheetIdx >= 0 && sheetIdx < _sheets.length) {
      for (final m in _sheets[sheetIdx].merges) {
        if (m.contains(row, col)) {
          return (m.top, m.left, m.topLeftAddr, m.rangeAddr);
        }
      }
    }
    final addr = '${XlsxFormulaEngine.indexToCol(col)}$row';
    return (row, col, addr, addr);
  }

  String getCellInputText(int sheetIdx, int row, int col) {
    if (sheetIdx < 0 || sheetIdx >= _sheets.length) return '';
    final cell = _sheets[sheetIdx].cells[_key(row, col)];
    if (cell == null) return '';
    if (cell.formula != null && cell.formula!.isNotEmpty) return '=${cell.formula}';
    return cell.value.toText();
  }

  String getCellDisplayValue(int sheetIdx, int row, int col) {
    if (sheetIdx < 0 || sheetIdx >= _sheets.length) return '';
    final cell = _sheets[sheetIdx].cells[_key(row, col)];
    if (cell == null) return '';
    if (cell.value.isNum && !cell.value.isDate) {
      final fmt = getCellFormat(sheetIdx, row, col);
      if (_isDateNumFmt(fmt.numFmtId)) {
        return XlsxVal.formatExcelDate(cell.value.numVal, includeTime: fmt.numFmtId == 22);
      }
    }
    return cell.value.toText();
  }

  bool isFormulaCell(int sheetIdx, int row, int col) {
    if (sheetIdx < 0 || sheetIdx >= _sheets.length) return false;
    final cell = _sheets[sheetIdx].cells[_key(row, col)];
    return cell?.formula != null && cell!.formula!.isNotEmpty;
  }

  static bool _isDateNumFmt(int id) => (id >= 14 && id <= 22) || (id >= 45 && id <= 47);

  // ── xl/styles.xml 서식 읽기·수정 ──
  XmlElement? _styleSection(String localName) {
    final root = _stylesDoc.rootElement;
    for (final ch in root.childElements) {
      if (ch.name.local == localName) return ch;
    }
    return null;
  }

  XmlElement _ensureStyleSection(String localName) {
    final existing = _styleSection(localName);
    if (existing != null) return existing;
    final root = _stylesDoc.rootElement;
    final String? pfx = root.name.prefix;
    final el = XmlElement(pfx == null || pfx.isEmpty ? XmlName(localName) : XmlName(localName, pfx));
    root.children.add(el);
    return el;
  }

  XmlName _sName(String local) {
    final pfx = _stylesDoc.rootElement.name.prefix;
    return pfx == null || pfx.isEmpty ? XmlName(local) : XmlName(local, pfx);
  }

  XlsxCellFormat getCellFormat(int sheetIdx, int row, int col) {
    if (sheetIdx < 0 || sheetIdx >= _sheets.length) return const XlsxCellFormat();
    final cell = _sheets[sheetIdx].cells[_key(row, col)];
    final int xfIdx = int.tryParse(cell?.styleAttr ?? '0') ?? 0;
    final xfsEl = _styleSection('cellXfs');
    if (xfsEl == null) return const XlsxCellFormat();
    final xfs = xfsEl.childElements.where((e) => e.name.local == 'xf').toList();
    if (xfIdx < 0 || xfIdx >= xfs.length) return const XlsxCellFormat();
    final xf = xfs[xfIdx];
    final int numFmtId = int.tryParse(xf.getAttribute('numFmtId') ?? '0') ?? 0;
    final int fontId = int.tryParse(xf.getAttribute('fontId') ?? '0') ?? 0;
    final int fillId = int.tryParse(xf.getAttribute('fillId') ?? '0') ?? 0;

    String align = '';
    for (final ch in xf.childElements) {
      if (ch.name.local == 'alignment') {
        align = ch.getAttribute('horizontal') ?? '';
        break;
      }
    }

    bool bold = false, italic = false, underline = false;
    int fontSize = 11;
    String? textColorHex;
    final fontsEl = _styleSection('fonts');
    if (fontsEl != null) {
      final fonts = fontsEl.childElements.where((e) => e.name.local == 'font').toList();
      if (fontId >= 0 && fontId < fonts.length) {
        for (final ch in fonts[fontId].childElements) {
          final loc = ch.name.local;
          if (loc == 'b') bold = ch.getAttribute('val') != '0' && ch.getAttribute('val') != 'false';
          if (loc == 'i') italic = ch.getAttribute('val') != '0' && ch.getAttribute('val') != 'false';
          if (loc == 'u') underline = ch.getAttribute('val') != 'none';
          if (loc == 'sz') {
            final v = double.tryParse(ch.getAttribute('val') ?? '');
            if (v != null && v > 0) fontSize = v.round();
          }
          if (loc == 'color') {
            final rgb = ch.getAttribute('rgb');
            if (rgb != null && rgb.length >= 6) {
              textColorHex = '#${rgb.substring(rgb.length - 6).toUpperCase()}';
            }
          }
        }
      }
    }

    String? bgColorHex;
    final fillsEl = _styleSection('fills');
    if (fillsEl != null) {
      final fills = fillsEl.childElements.where((e) => e.name.local == 'fill').toList();
      if (fillId >= 0 && fillId < fills.length) {
        for (final ch in fills[fillId].childElements) {
          if (ch.name.local == 'patternFill' && ch.getAttribute('patternType') == 'solid') {
            for (final fg in ch.childElements) {
              if (fg.name.local == 'fgColor') {
                final rgb = fg.getAttribute('rgb');
                if (rgb != null && rgb.length >= 6) {
                  bgColorHex = '#${rgb.substring(rgb.length - 6).toUpperCase()}';
                }
              }
            }
          }
        }
      }
    }

    return XlsxCellFormat(
      bold: bold,
      italic: italic,
      underline: underline,
      fontSizePt: fontSize,
      textColorHex: textColorHex,
      bgColorHex: bgColorHex,
      align: align,
      numFmtId: numFmtId,
    );
  }

  /// 셀 서식 변경 (styles.xml 복제·추가 + Undo 지원)
  bool setCellFormat(
    int sheetIdx,
    int row,
    int col, {
    bool? bold,
    bool? italic,
    bool? underline,
    int? fontSizePt,
    String? textColorHex,
    String? bgColorHex,
    bool clearBg = false,
    String? align,
    int? numFmtId,
    bool recordUndo = true,
  }) {
    if (sheetIdx < 0 || sheetIdx >= _sheets.length || row < 1 || col < 1) return false;
    final sheet = _sheets[sheetIdx];
    final k = _key(row, col);
    final XlsxCellData? prev = sheet.cells[k]?.copy();
    final XlsxCellData cell = sheet.cells[k] ?? XlsxCellData(row: row, col: col);

    final int newStyleIdx = _cloneAndModifyStyle(
      int.tryParse(cell.styleAttr ?? '0') ?? 0,
      bold: bold,
      italic: italic,
      underline: underline,
      fontSizePt: fontSizePt,
      textColorHex: textColorHex,
      bgColorHex: bgColorHex,
      clearBg: clearBg,
      align: align,
      numFmtId: numFmtId,
    );
    cell.styleAttr = '$newStyleIdx';
    cell.edited = true;
    sheet.cells[k] = cell;
    sheet.modified = true;
    _stylesModified = true;
    if (recordUndo) {
      _undo.add(_CellUndoEntry(sheetIdx, row, col, prev, cell.copy()));
      _redo.clear();
      _dirty = true;
    }
    return true;
  }

  int _cloneAndModifyStyle(
    int baseXfIdx, {
    bool? bold,
    bool? italic,
    bool? underline,
    int? fontSizePt,
    String? textColorHex,
    String? bgColorHex,
    bool clearBg = false,
    String? align,
    int? numFmtId,
  }) {
    final xfsEl = _ensureStyleSection('cellXfs');
    final xfs = xfsEl.childElements.where((e) => e.name.local == 'xf').toList();
    final XmlElement baseXf = (baseXfIdx >= 0 && baseXfIdx < xfs.length)
        ? xfs[baseXfIdx].copy()
        : XmlElement(_sName('xf'), [
            XmlAttribute(XmlName('numFmtId'), '0'),
            XmlAttribute(XmlName('fontId'), '0'),
            XmlAttribute(XmlName('fillId'), '0'),
            XmlAttribute(XmlName('borderId'), '0'),
            XmlAttribute(XmlName('xfId'), '0'),
          ]);

    // 1. Font 변경
    if (bold != null || italic != null || underline != null || fontSizePt != null || textColorHex != null) {
      final fontsEl = _ensureStyleSection('fonts');
      final fonts = fontsEl.childElements.where((e) => e.name.local == 'font').toList();
      final int baseFontId = int.tryParse(baseXf.getAttribute('fontId') ?? '0') ?? 0;
      final XmlElement newFont = (baseFontId >= 0 && baseFontId < fonts.length)
          ? fonts[baseFontId].copy()
          : XmlElement(_sName('font'), [], [
              XmlElement(_sName('sz'), [XmlAttribute(XmlName('val'), '11')]),
              XmlElement(_sName('name'), [XmlAttribute(XmlName('val'), 'Calibri')]),
            ]);

      void setFlag(String tag, bool on) {
        newFont.children.removeWhere((n) => n is XmlElement && n.name.local == tag);
        if (on) newFont.children.insert(0, XmlElement(_sName(tag)));
      }

      if (bold != null) setFlag('b', bold);
      if (italic != null) setFlag('i', italic);
      if (underline != null) setFlag('u', underline);
      if (fontSizePt != null) {
        newFont.children.removeWhere((n) => n is XmlElement && n.name.local == 'sz');
        newFont.children.add(XmlElement(_sName('sz'), [XmlAttribute(XmlName('val'), '$fontSizePt')]));
      }
      if (textColorHex != null) {
        final hex = textColorHex.replaceAll('#', '').toUpperCase();
        newFont.children.removeWhere((n) => n is XmlElement && n.name.local == 'color');
        newFont.children.add(XmlElement(_sName('color'), [XmlAttribute(XmlName('rgb'), 'FF$hex')]));
      }
      final int newFontIdx = fonts.length;
      fontsEl.children.add(newFont);
      fontsEl.setAttribute('count', '${newFontIdx + 1}');
      baseXf.setAttribute('fontId', '$newFontIdx');
      baseXf.setAttribute('applyFont', '1');
    }

    // 2. Fill(배경색) 변경
    if (bgColorHex != null || clearBg) {
      final fillsEl = _ensureStyleSection('fills');
      final fills = fillsEl.childElements.where((e) => e.name.local == 'fill').toList();
      if (clearBg) {
        baseXf.setAttribute('fillId', '0');
        baseXf.setAttribute('applyFill', '1');
      } else if (bgColorHex != null) {
        final hex = bgColorHex.replaceAll('#', '').toUpperCase();
        final newFill = XmlElement(_sName('fill'), [], [
          XmlElement(_sName('patternFill'), [XmlAttribute(XmlName('patternType'), 'solid')], [
            XmlElement(_sName('fgColor'), [XmlAttribute(XmlName('rgb'), 'FF$hex')]),
            XmlElement(_sName('bgColor'), [XmlAttribute(XmlName('indexed'), '64')]),
          ]),
        ]);
        final int newFillIdx = fills.length;
        fillsEl.children.add(newFill);
        fillsEl.setAttribute('count', '${newFillIdx + 1}');
        baseXf.setAttribute('fillId', '$newFillIdx');
        baseXf.setAttribute('applyFill', '1');
      }
    }

    // 3. 정렬 변경
    if (align != null) {
      XmlElement? alignEl;
      for (final ch in baseXf.childElements) {
        if (ch.name.local == 'alignment') { alignEl = ch; break; }
      }
      if (alignEl == null) {
        alignEl = XmlElement(_sName('alignment'));
        baseXf.children.add(alignEl);
      }
      if (align.isEmpty) {
        alignEl.removeAttribute('horizontal');
      } else {
        alignEl.setAttribute('horizontal', align);
      }
      baseXf.setAttribute('applyAlignment', '1');
    }

    // 4. 숫자/날짜 표시 형식 변경 (예: TODAY() → numFmtId 14)
    if (numFmtId != null) {
      baseXf.setAttribute('numFmtId', '$numFmtId');
      baseXf.setAttribute('applyNumberFormat', '1');
    }

    final int newXfIdx = xfs.length;
    xfsEl.children.add(baseXf);
    xfsEl.setAttribute('count', '${newXfIdx + 1}');
    return newXfIdx;
  }

  /// 셀 값·수식 편집 적용 + 전체 워크북 재계산 (날짜 수식은 날짜 표시 형식 자동 적용)
  bool setCellInput(int sheetIdx, int row, int col, String input) {
    if (sheetIdx < 0 || sheetIdx >= _sheets.length || row < 1 || col < 1) return false;
    final _SheetModel sheet = _sheets[sheetIdx];
    final String k = _key(row, col);
    final XlsxCellData? prev = sheet.cells[k]?.copy();
    final String prevInput = getCellInputText(sheetIdx, row, col);
    if (prevInput == input) return false;

    final XlsxCellData next = XlsxCellData(
      row: row,
      col: col,
      styleAttr: prev?.styleAttr,
      edited: true,
    );

    final String trimmed = input.trim();
    if (input.isEmpty) {
      next.formula = null;
      next.value = const XlsxVal.empty();
    } else if (trimmed.startsWith('=') && trimmed.length > 1) {
      next.formula = trimmed.substring(1).trim();
      next.value = const XlsxVal.empty();
    } else if (trimmed.toUpperCase() == 'TRUE' || trimmed.toUpperCase() == 'FALSE') {
      next.formula = null;
      next.value = XlsxVal.boolVal(trimmed.toUpperCase() == 'TRUE');
    } else {
      final numParsed = _tryParseUserNumber(trimmed);
      if (numParsed != null) {
        next.formula = null;
        next.value = XlsxVal.num(numParsed);
      } else {
        next.formula = null;
        next.value = XlsxVal.str(input);
      }
    }

    sheet.cells[k] = next;
    sheet.modified = true;
    _recalculateAll();

    // 날짜를 반환하는 수식(=TODAY(), =NOW(), =DATE(...))에 일반 서식이면 자동으로 날짜 서식 부여
    final updated = sheet.cells[k]!;
    if (updated.value.isDate) {
      final curFmt = getCellFormat(sheetIdx, row, col);
      if (curFmt.numFmtId == 0) {
        setCellFormat(sheetIdx, row, col, numFmtId: updated.value.isDateTime ? 22 : 14, recordUndo: false);
      }
    }

    _undo.add(_CellUndoEntry(sheetIdx, row, col, prev, sheet.cells[k]!.copy()));
    _redo.clear();
    _dirty = true;
    return true;
  }

  static double? _tryParseUserNumber(String s) {
    if (s.isEmpty) return null;
    if (RegExp(r'^0\d+$').hasMatch(s)) return null;
    final clean = s.replaceAll(',', '');
    if (clean.endsWith('%')) {
      final v = double.tryParse(clean.substring(0, clean.length - 1).trim());
      return v == null ? null : v / 100.0;
    }
    return double.tryParse(clean);
  }

  bool undo() {
    if (_undo.isEmpty) return false;
    final entry = _undo.removeLast();
    _redo.add(entry);
    final sheet = _sheets[entry.sheetIdx];
    final k = _key(entry.row, entry.col);
    if (entry.before == null) {
      sheet.cells[k] = XlsxCellData(row: entry.row, col: entry.col, value: const XlsxVal.empty(), edited: true);
    } else {
      sheet.cells[k] = entry.before!.copy()..edited = true;
    }
    sheet.modified = true;
    _dirty = _undo.isNotEmpty;
    _recalculateAll();
    return true;
  }

  bool redo() {
    if (_redo.isEmpty) return false;
    final entry = _redo.removeLast();
    _undo.add(entry);
    final sheet = _sheets[entry.sheetIdx];
    final k = _key(entry.row, entry.col);
    if (entry.after != null) {
      sheet.cells[k] = entry.after!.copy()..edited = true;
    }
    sheet.modified = true;
    _dirty = true;
    _recalculateAll();
    return true;
  }

  void _recalculateAll() {
    final Map<String, XlsxVal> memo = {};
    final Set<String> visiting = {};

    int findSheet(String? name, int currentIdx) {
      if (name == null || name.isEmpty) return currentIdx;
      for (int i = 0; i < _sheets.length; i++) {
        if (_sheets[i].name.toLowerCase() == name.toLowerCase()) return i;
      }
      return -1;
    }

    XlsxVal evalCell(int sIdx, int row, int col) {
      if (sIdx < 0 || sIdx >= _sheets.length) return const XlsxVal.err('#REF!');
      final String ck = '$sIdx:$row:$col';
      if (memo.containsKey(ck)) return memo[ck]!;
      final cell = _sheets[sIdx].cells[_key(row, col)];
      if (cell == null) return const XlsxVal.empty();
      if (cell.formula == null || cell.formula!.isEmpty) {
        memo[ck] = cell.value;
        return cell.value;
      }
      if (visiting.contains(ck)) return const XlsxVal.err('#REF!');
      visiting.add(ck);
      final XlsxVal res = XlsxFormulaEngine.evaluate(cell.formula!, (refSheet, r, c) {
        final int targetIdx = findSheet(refSheet, sIdx);
        return evalCell(targetIdx, r, c);
      });
      visiting.remove(ck);
      if (res.isUnsupported) {
        final XlsxVal keep = cell.value.isEmpty ? const XlsxVal.err('#NAME?') : cell.value;
        memo[ck] = keep;
        return keep;
      }
      if (cell.value.kind != res.kind || cell.value.toText() != res.toText() || cell.value.isDate != res.isDate) {
        cell.value = res;
        cell.edited = true;
        _sheets[sIdx].modified = true;
      }
      memo[ck] = res;
      return res;
    }

    for (int si = 0; si < _sheets.length; si++) {
      final keys = _sheets[si].cells.keys.toList();
      for (final k in keys) {
        final cell = _sheets[si].cells[k];
        if (cell != null && cell.formula != null && cell.formula!.isNotEmpty) {
          evalCell(si, cell.row, cell.col);
        }
      }
    }
  }

  Uint8List exportBytes() {
    final Archive origArchive = ZipDecoder().decodeBytes(originalBytes);
    final Map<String, List<int>> replacements = {};

    for (final sheet in _sheets) {
      if (!sheet.modified) continue;
      final ArchiveFile? entry = origArchive.findFile(sheet.archivePath);
      if (entry == null) continue;
      final String xmlText = utf8.decode(entry.content as List<int>, allowMalformed: true);
      final XmlDocument doc = XmlDocument.parse(xmlText);
      _applySheetEdits(doc, sheet);
      replacements[sheet.archivePath] = utf8.encode(doc.toXmlString());
    }

    if (_stylesModified) {
      replacements['xl/styles.xml'] = utf8.encode(_stylesDoc.toXmlString());
    }

    final Archive out = Archive();
    bool wroteStyles = false;
    for (final file in origArchive) {
      if (file.name == 'xl/calcChain.xml') continue;
      if (replacements.containsKey(file.name)) {
        final data = replacements[file.name]!;
        out.addFile(ArchiveFile(file.name, data.length, data));
        if (file.name == 'xl/styles.xml') wroteStyles = true;
      } else {
        out.addFile(file);
      }
    }
    if (_stylesModified && !wroteStyles) {
      final data = replacements['xl/styles.xml']!;
      out.addFile(ArchiveFile('xl/styles.xml', data.length, data));
    }
    return Uint8List.fromList(ZipEncoder().encode(out)!);
  }

  Future<bool> saveToFile(String filePath) async {
    final Uint8List bytes = exportBytes();
    final File tmp = File('$filePath.eri_tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(filePath);
    _dirty = false;
    return true;
  }

  void _applySheetEdits(XmlDocument doc, _SheetModel sheet) {
    final XmlElement? sheetData = doc.descendants.whereType<XmlElement>().cast<XmlElement?>().firstWhere(
          (e) => e!.name.local == 'sheetData',
          orElse: () => null,
        );
    if (sheetData == null) return;

    final String nsPrefix = sheetData.name.prefix ?? '';
    XmlName qName(String local) => nsPrefix.isEmpty ? XmlName(local) : XmlName(local, nsPrefix);

    final Map<int, List<XlsxCellData>> editedByRow = {};
    for (final cell in sheet.cells.values) {
      if (!cell.edited) continue;
      editedByRow.putIfAbsent(cell.row, () => []).add(cell);
    }
    if (editedByRow.isEmpty) return;

    final Map<int, XmlElement> rowEls = {};
    for (final child in sheetData.childElements) {
      if (child.name.local == 'row') {
        final r = int.tryParse(child.getAttribute('r') ?? '');
        if (r != null) rowEls[r] = child;
      }
    }

    final sortedRows = editedByRow.keys.toList()..sort();
    for (final int rowNum in sortedRows) {
      XmlElement? rowEl = rowEls[rowNum];
      if (rowEl == null) {
        rowEl = XmlElement(qName('row'), [XmlAttribute(XmlName('r'), '$rowNum')]);
        int insertAt = sheetData.children.length;
        for (int i = 0; i < sheetData.children.length; i++) {
          final ch = sheetData.children[i];
          if (ch is XmlElement && ch.name.local == 'row') {
            final r = int.tryParse(ch.getAttribute('r') ?? '') ?? 0;
            if (r > rowNum) { insertAt = i; break; }
          }
        }
        sheetData.children.insert(insertAt, rowEl);
        rowEls[rowNum] = rowEl;
      }

      final rowCells = editedByRow[rowNum]!..sort((a, b) => a.col.compareTo(b.col));
      for (final cell in rowCells) {
        final String addr = '${XlsxFormulaEngine.indexToCol(cell.col)}${cell.row}';
        XmlElement? cEl;
        for (final ch in rowEl.childElements) {
          if (ch.name.local == 'c' && ch.getAttribute('r')?.toUpperCase() == addr) {
            cEl = ch;
            break;
          }
        }
        final XmlElement newC = _buildCellElement(qName, addr, cell, existing: cEl);
        if (cEl != null) {
          final int idx = rowEl.children.indexOf(cEl);
          rowEl.children[idx] = newC;
        } else {
          int insertAt = rowEl.children.length;
          for (int i = 0; i < rowEl.children.length; i++) {
            final ch = rowEl.children[i];
            if (ch is XmlElement && ch.name.local == 'c') {
              final ref = XlsxFormulaEngine.parseCellRef(ch.getAttribute('r') ?? '');
              if (ref != null && ref.$2 > cell.col) { insertAt = i; break; }
            }
          }
          rowEl.children.insert(insertAt, newC);
        }
      }
    }

    final XmlElement? dimEl = doc.descendants.whereType<XmlElement>().cast<XmlElement?>().firstWhere(
          (e) => e!.name.local == 'dimension',
          orElse: () => null,
        );
    if (dimEl != null) {
      int maxR = 1, maxC = 1;
      for (final cell in sheet.cells.values) {
        if (!cell.value.isEmpty || (cell.formula != null && cell.formula!.isNotEmpty)) {
          if (cell.row > maxR) maxR = cell.row;
          if (cell.col > maxC) maxC = cell.col;
        }
      }
      final ref = dimEl.getAttribute('ref') ?? 'A1';
      final parts = ref.split(':');
      final end = XlsxFormulaEngine.parseCellRef(parts.last);
      if (end != null) {
        maxR = maxR > end.$1 ? maxR : end.$1;
        maxC = maxC > end.$2 ? maxC : end.$2;
      }
      dimEl.setAttribute('ref', 'A1:${XlsxFormulaEngine.indexToCol(maxC)}$maxR');
    }
  }

  XmlElement _buildCellElement(XmlName Function(String) qName, String addr, XlsxCellData cell, {XmlElement? existing}) {
    final List<XmlAttribute> attrs = [XmlAttribute(XmlName('r'), addr)];
    final String? style = cell.styleAttr ?? existing?.getAttribute('s');
    if (style != null && style.isNotEmpty) {
      attrs.add(XmlAttribute(XmlName('s'), style));
    }
    final List<XmlNode> children = [];

    if (cell.formula != null && cell.formula!.isNotEmpty) {
      children.add(XmlElement(qName('f'), [], [XmlText(cell.formula!)]));
      if (cell.value.isNum) {
        children.add(XmlElement(qName('v'), [], [XmlText(XlsxVal.formatExcelNumber(cell.value.numVal))]));
      } else if (cell.value.isBool) {
        attrs.add(XmlAttribute(XmlName('t'), 'b'));
        children.add(XmlElement(qName('v'), [], [XmlText(cell.value.boolVal ? '1' : '0')]));
      } else if (cell.value.isErr) {
        const validErrs = {'#NULL!', '#DIV/0!', '#VALUE!', '#REF!', '#NAME?', '#NUM!', '#N/A'};
        final errCode = validErrs.contains(cell.value.strVal) ? cell.value.strVal : '#VALUE!';
        attrs.add(XmlAttribute(XmlName('t'), 'e'));
        children.add(XmlElement(qName('v'), [], [XmlText(errCode)]));
      } else if (cell.value.isStr) {
        attrs.add(XmlAttribute(XmlName('t'), 'str'));
        children.add(XmlElement(qName('v'), [], [XmlText(cell.value.strVal)]));
      }
    } else {
      if (cell.value.isNum) {
        children.add(XmlElement(qName('v'), [], [XmlText(XlsxVal.formatExcelNumber(cell.value.numVal))]));
      } else if (cell.value.isBool) {
        attrs.add(XmlAttribute(XmlName('t'), 'b'));
        children.add(XmlElement(qName('v'), [], [XmlText(cell.value.boolVal ? '1' : '0')]));
      } else if (cell.value.isErr) {
        const validErrs = {'#NULL!', '#DIV/0!', '#VALUE!', '#REF!', '#NAME?', '#NUM!', '#N/A'};
        final errCode = validErrs.contains(cell.value.strVal) ? cell.value.strVal : '#VALUE!';
        attrs.add(XmlAttribute(XmlName('t'), 'e'));
        children.add(XmlElement(qName('v'), [], [XmlText(errCode)]));
      } else if (cell.value.isStr && cell.value.strVal.isNotEmpty) {
        attrs.add(XmlAttribute(XmlName('t'), 'inlineStr'));
        final List<XmlAttribute> tAttrs = cell.value.strVal.startsWith(' ') || cell.value.strVal.endsWith(' ')
            ? [XmlAttribute(XmlName('space', 'xml'), 'preserve')]
            : [];
        children.add(XmlElement(qName('is'), [], [
          XmlElement(qName('t'), tAttrs, [XmlText(cell.value.strVal)]),
        ]));
      }
    }
    return XmlElement(qName('c'), attrs, children);
  }
}
