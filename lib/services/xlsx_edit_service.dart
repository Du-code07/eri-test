import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'xlsx_formula_engine.dart';

/// 셀 하나의 메모리 표현
class XlsxCellData {
  final int row;
  final int col;
  String? formula; // 앞 '=' 제외한 수식 문자열
  XlsxVal value; // 계산된 값 또는 직접 입력값
  String? styleAttr; // 원본 XML의 s="..." 스타일 인덱스 보존
  bool edited; // 사용자가 수정했거나 재계산으로 값이 바뀐 셀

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
  final Map<String, XlsxCellData> cells; // "row:col" -> cell
  bool modified = false;

  _SheetModel({required this.name, required this.archivePath, required this.cells});
}

class _CellUndoEntry {
  final int sheetIdx;
  final int row;
  final int col;
  final XlsxCellData? before;
  final XlsxCellData? after;

  const _CellUndoEntry(this.sheetIdx, this.row, this.col, this.before, this.after);
}

/// `.xlsx` / `.xlsm` 파일의 원본 ZIP 구조(서식·차트·병합셀·이미지 등)를 보존하면서
/// 셀 값·수식을 편집하고 52개 내장 함수로 전체 시트를 재계산·저장하는 서비스
class XlsxWorkbookEditor {
  static const String _mainNs = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';

  final Uint8List originalBytes;
  final List<_SheetModel> _sheets;
  final List<_CellUndoEntry> _undo = [];
  final List<_CellUndoEntry> _redo = [];
  bool _dirty = false;

  XlsxWorkbookEditor._(this.originalBytes, this._sheets);

  bool get dirty => _dirty;
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  int get sheetCount => _sheets.length;
  List<String> get sheetNames => [for (final s in _sheets) s.name];

  static String _key(int row, int col) => '$row:$col';

  /// 파일 경로에서 워크북 열기 (암호화되었거나 손상된 경우 null)
  static Future<XlsxWorkbookEditor?> openFile(String filePath) async {
    final File f = File(filePath);
    if (!await f.exists()) return null;
    final Uint8List bytes = await f.readAsBytes();
    return openBytes(bytes);
  }

  /// 바이트에서 워크북 파싱
  static XlsxWorkbookEditor? openBytes(Uint8List bytes) {
    try {
      final Archive archive = ZipDecoder().decodeBytes(bytes);
      final ArchiveFile? wbFile = archive.findFile('xl/workbook.xml');
      if (wbFile == null) return null;

      // 관계 파일(rId -> target) 파싱
      final Map<String, String> rels = {};
      final ArchiveFile? relsFile = archive.findFile('xl/_rels/workbook.xml.rels');
      if (relsFile != null) {
        final XmlDocument relsDoc = XmlDocument.parse(utf8.decode(relsFile.content as List<int>, allowMalformed: true));
        for (final el in relsDoc.descendants.whereType<XmlElement>()) {
          if (el.name.local == 'Relationship') {
            final id = el.getAttribute('Id');
            final target = el.getAttribute('Target');
            if (id != null && target != null) {
              rels[id] = _normalizeTarget(target);
            }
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

      // 시트 목록 파싱
      final XmlDocument wbDoc = XmlDocument.parse(utf8.decode(wbFile.content as List<int>, allowMalformed: true));
      final List<_SheetModel> sheets = [];
      for (final el in wbDoc.descendants.whereType<XmlElement>()) {
        if (el.name.local != 'sheet') continue;
        final name = el.getAttribute('name') ?? 'Sheet${sheets.length + 1}';
        String? rId;
        for (final attr in el.attributes) {
          if (attr.name.local == 'id') {
            rId = attr.value;
            break;
          }
        }
        final String target = (rId != null && rels.containsKey(rId))
            ? rels[rId]!
            : 'xl/worksheets/sheet${sheets.length + 1}.xml';
        final ArchiveFile? sheetFile = archive.findFile(target);
        final Map<String, XlsxCellData> cells = {};
        if (sheetFile != null) {
          final XmlDocument sheetDoc = XmlDocument.parse(utf8.decode(sheetFile.content as List<int>, allowMalformed: true));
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
        sheets.add(_SheetModel(name: name, archivePath: target, cells: cells));
      }
      if (sheets.isEmpty) return null;
      return XlsxWorkbookEditor._(bytes, sheets);
    } catch (_) {
      return null;
    }
  }

  static String _normalizeTarget(String target) {
    String p = target.replaceAll('\\', '/');
    if (p.startsWith('/')) p = p.substring(1);
    if (!p.startsWith('xl/')) p = 'xl/$p';
    // "../" 제거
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
      if (idx != null && idx >= 0 && idx < sharedStrings.length) {
        return XlsxVal.str(sharedStrings[idx]);
      }
      return const XlsxVal.str('');
    }
    if (tAttr == 'str') return XlsxVal.str(rawV ?? '');
    if (tAttr == 'b') return XlsxVal.boolVal(rawV == '1' || rawV?.toUpperCase() == 'TRUE');
    if (tAttr == 'e') return XlsxVal.err(rawV ?? '#VALUE!');
    if (rawV == null || rawV.isEmpty) return const XlsxVal.empty();
    final d = double.tryParse(rawV);
    return d != null ? XlsxVal.num(d) : XlsxVal.str(rawV);
  }

  /// 입력줄에 표시할 원본 텍스트 (수식이면 '=SUM(...)', 일반 값이면 표시값)
  String getCellInputText(int sheetIdx, int row, int col) {
    if (sheetIdx < 0 || sheetIdx >= _sheets.length) return '';
    final cell = _sheets[sheetIdx].cells[_key(row, col)];
    if (cell == null) return '';
    if (cell.formula != null && cell.formula!.isNotEmpty) return '=${cell.formula}';
    return cell.value.toText();
  }

  /// 계산 결과 미리보기 텍스트
  String getCellDisplayValue(int sheetIdx, int row, int col) {
    if (sheetIdx < 0 || sheetIdx >= _sheets.length) return '';
    final cell = _sheets[sheetIdx].cells[_key(row, col)];
    if (cell == null) return '';
    return cell.value.toText();
  }

  /// 셀이 수식인지 여부
  bool isFormulaCell(int sheetIdx, int row, int col) {
    if (sheetIdx < 0 || sheetIdx >= _sheets.length) return false;
    final cell = _sheets[sheetIdx].cells[_key(row, col)];
    return cell?.formula != null && cell!.formula!.isNotEmpty;
  }

  /// 셀 편집 적용 (수식/숫자/불리언/문자열/비우기) + 전체 워크북 재계산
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
    _undo.add(_CellUndoEntry(sheetIdx, row, col, prev, next.copy()));
    _redo.clear();
    _dirty = true;
    _recalculateAll();
    return true;
  }

  static double? _tryParseUserNumber(String s) {
    if (s.isEmpty) return null;
    // 앞자리가 0으로 시작하는 코드(예: "0101234", "007")는 문자열로 유지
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
      final restored = entry.before!.copy()..edited = true;
      sheet.cells[k] = restored;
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

  /// 전체 워크북의 수식 셀 재계산 (순환 참조 방지 + 미지원 함수는 기존 캐시값 보존)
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
        // 미지원 함수는 원래 캐시값을 보존 (신규 입력한 경우에만 #NAME? 표시)
        final XlsxVal keep = cell.value.isEmpty ? const XlsxVal.err('#NAME?') : cell.value;
        memo[ck] = keep;
        return keep;
      }
      if (cell.value.kind != res.kind || cell.value.toText() != res.toText()) {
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

  /// 수정된 내용을 반영한 새 `.xlsx` 바이트 생성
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

    final Archive out = Archive();
    for (final file in origArchive) {
      // calcChain.xml은 수식 변경 시 제거해야 Excel이 충돌 없이 다시 생성함
      if (file.name == 'xl/calcChain.xml') continue;
      if (replacements.containsKey(file.name)) {
        final data = replacements[file.name]!;
        out.addFile(ArchiveFile(file.name, data.length, data));
      } else {
        out.addFile(file);
      }
    }
    return Uint8List.fromList(ZipEncoder().encode(out)!);
  }

  /// 원본 파일에 안전하게 저장 (임시 파일 기록 후 원자적 교체)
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

    // 편집된 셀들을 행별로 모음
    final Map<int, List<XlsxCellData>> editedByRow = {};
    for (final cell in sheet.cells.values) {
      if (!cell.edited) continue;
      editedByRow.putIfAbsent(cell.row, () => []).add(cell);
    }
    if (editedByRow.isEmpty) return;

    // 기존 <row> 인덱스 맵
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
        // 정렬된 위치에 삽입
        int insertAt = sheetData.children.length;
        for (int i = 0; i < sheetData.children.length; i++) {
          final ch = sheetData.children[i];
          if (ch is XmlElement && ch.name.local == 'row') {
            final r = int.tryParse(ch.getAttribute('r') ?? '') ?? 0;
            if (r > rowNum) {
              insertAt = i;
              break;
            }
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
              if (ref != null && ref.$2 > cell.col) {
                insertAt = i;
                break;
              }
            }
          }
          rowEl.children.insert(insertAt, newC);
        }
      }
    }

    // dimension 갱신은 생략해도 뷰어·엑셀이 used range를 자동 스캔하지만,
    // 기존 dimension이 새 셀보다 작으면 확장해 두어 모든 뷰어에서 보이게 함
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
        attrs.add(XmlAttribute(XmlName('t'), 'e'));
        children.add(XmlElement(qName('v'), [], [XmlText(cell.value.strVal)]));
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
        attrs.add(XmlAttribute(XmlName('t'), 'e'));
        children.add(XmlElement(qName('v'), [], [XmlText(cell.value.strVal)]));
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

  /// mainNs 상수 유지 (향후 네임스페이스 확장용)
  static String get mainNamespace => _mainNs;
}
