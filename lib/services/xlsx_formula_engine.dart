import 'dart:math' as math;

/// 엑셀 수식 계산 값 표현
class XlsxVal {
  final String kind; // 'empty' | 'num' | 'str' | 'bool' | 'err' | 'range' | 'unsupported'
  final double numVal;
  final String strVal;
  final bool boolVal;
  final List<List<XlsxVal>>? rangeVal;

  const XlsxVal._(this.kind, {this.numVal = 0, this.strVal = '', this.boolVal = false, this.rangeVal});

  const XlsxVal.empty() : this._('empty');
  const XlsxVal.num(double v) : this._('num', numVal: v);
  const XlsxVal.str(String s) : this._('str', strVal: s);
  const XlsxVal.boolVal(bool b) : this._('bool', boolVal: b);
  const XlsxVal.err(String code) : this._('err', strVal: code);
  const XlsxVal.range(List<List<XlsxVal>> grid) : this._('range', rangeVal: grid);
  const XlsxVal.unsupported(String fn) : this._('unsupported', strVal: fn);

  bool get isEmpty => kind == 'empty';
  bool get isNum => kind == 'num';
  bool get isStr => kind == 'str';
  bool get isBool => kind == 'bool';
  bool get isErr => kind == 'err';
  bool get isRange => kind == 'range';
  bool get isUnsupported => kind == 'unsupported';

  /// 숫자 변환 (실패 시 null)
  double? toNumberOrNull({bool strict = false}) {
    if (isNum) return numVal;
    if (isEmpty) return 0;
    if (isBool) return strict ? null : (boolVal ? 1 : 0);
    if (isStr) {
      final s = strVal.trim().replaceAll(',', '');
      if (s.isEmpty) return strict ? null : 0;
      if (s.endsWith('%')) {
        final v = double.tryParse(s.substring(0, s.length - 1).trim());
        return v == null ? null : v / 100.0;
      }
      return double.tryParse(s);
    }
    return null;
  }

  /// 불리언 변환 (실패 시 null)
  bool? toBoolOrNull() {
    if (isBool) return boolVal;
    if (isNum) return numVal != 0;
    if (isEmpty) return false;
    if (isStr) {
      final u = strVal.trim().toUpperCase();
      if (u == 'TRUE') return true;
      if (u == 'FALSE') return false;
    }
    return null;
  }

  /// 화면·문자열 표시용 텍스트
  String toText() {
    switch (kind) {
      case 'empty':
        return '';
      case 'num':
        return formatExcelNumber(numVal);
      case 'str':
      case 'err':
        return strVal;
      case 'bool':
        return boolVal ? 'TRUE' : 'FALSE';
      default:
        return '';
    }
  }

  static String formatExcelNumber(double v) {
    if (v.isNaN || v.isInfinite) return '#NUM!';
    if (v == 0) return '0';
    final double rounded = double.parse(v.toStringAsPrecision(12));
    if (rounded == rounded.truncateToDouble() && rounded.abs() < 1e15) {
      return rounded.toInt().toString();
    }
    String s = rounded.toString();
    if (s.contains('.') && !s.contains('e') && !s.contains('E')) {
      s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
    }
    return s;
  }
}

/// 함수 선택기(fx)에 표시할 지원 함수 카탈로그
class XlsxFuncInfo {
  final String name;
  final String syntax;
  final String categoryKo;
  final String categoryEn;
  final String descKo;
  final String descEn;

  const XlsxFuncInfo(this.name, this.syntax, this.categoryKo, this.categoryEn, this.descKo, this.descEn);
}

const List<XlsxFuncInfo> kXlsxFunctionCatalog = [
  // 합계·통계
  XlsxFuncInfo('SUM', 'SUM(A1:A10)', '합계·통계', 'Math & Stats', '범위나 숫자의 합계를 구해요', 'Sum of numbers or range'),
  XlsxFuncInfo('AVERAGE', 'AVERAGE(A1:A10)', '합계·통계', 'Math & Stats', '숫자들의 평균을 구해요', 'Average of numbers'),
  XlsxFuncInfo('COUNT', 'COUNT(A1:A10)', '합계·통계', 'Math & Stats', '숫자가 들어 있는 셀 개수를 세요', 'Count cells with numbers'),
  XlsxFuncInfo('COUNTA', 'COUNTA(A1:A10)', '합계·통계', 'Math & Stats', '비어 있지 않은 셀 개수를 세요', 'Count non-empty cells'),
  XlsxFuncInfo('COUNTBLANK', 'COUNTBLANK(A1:A10)', '합계·통계', 'Math & Stats', '빈 셀 개수를 세요', 'Count empty cells'),
  XlsxFuncInfo('MIN', 'MIN(A1:A10)', '합계·통계', 'Math & Stats', '가장 작은 값을 찾아요', 'Minimum value'),
  XlsxFuncInfo('MAX', 'MAX(A1:A10)', '합계·통계', 'Math & Stats', '가장 큰 값을 찾아요', 'Maximum value'),
  XlsxFuncInfo('MEDIAN', 'MEDIAN(A1:A10)', '합계·통계', 'Math & Stats', '가운데 값(중앙값)을 구해요', 'Median value'),
  XlsxFuncInfo('PRODUCT', 'PRODUCT(A1:A10)', '합계·통계', 'Math & Stats', '숫자들을 모두 곱해요', 'Product of numbers'),
  // 조건부 집계
  XlsxFuncInfo('SUMIF', 'SUMIF(A1:A10, ">0", B1:B10)', '조건부 집계', 'Conditional', '조건에 맞는 셀의 합계를 구해요', 'Sum cells matching a condition'),
  XlsxFuncInfo('SUMIFS', 'SUMIFS(C1:C10, A1:A10, "사과")', '조건부 집계', 'Conditional', '여러 조건에 맞는 셀의 합계를 구해요', 'Sum cells matching multiple criteria'),
  XlsxFuncInfo('COUNTIF', 'COUNTIF(A1:A10, ">0")', '조건부 집계', 'Conditional', '조건에 맞는 셀 개수를 세요', 'Count cells matching a condition'),
  XlsxFuncInfo('COUNTIFS', 'COUNTIFS(A1:A10, ">0", B1:B10, "<10")', '조건부 집계', 'Conditional', '여러 조건에 맞는 셀 개수를 세요', 'Count cells matching multiple criteria'),
  XlsxFuncInfo('AVERAGEIF', 'AVERAGEIF(A1:A10, ">0", B1:B10)', '조건부 집계', 'Conditional', '조건에 맞는 셀의 평균을 구해요', 'Average cells matching a condition'),
  // 논리·오류
  XlsxFuncInfo('IF', 'IF(A1>0, "참", "거짓")', '논리·오류', 'Logic', '조건이 참/거짓일 때 다른 값을 반환해요', 'Return value based on condition'),
  XlsxFuncInfo('IFS', 'IFS(A1>=90, "A", A1>=80, "B")', '논리·오류', 'Logic', '여러 조건을 순서대로 확인해요', 'Check multiple conditions in order'),
  XlsxFuncInfo('IFERROR', 'IFERROR(A1/B1, 0)', '논리·오류', 'Logic', '수식 오류 시 대체 값을 반환해요', 'Return fallback value on error'),
  XlsxFuncInfo('AND', 'AND(A1>0, B1>0)', '논리·오류', 'Logic', '모든 조건이 참이면 TRUE', 'TRUE if all arguments are true'),
  XlsxFuncInfo('OR', 'OR(A1>0, B1>0)', '논리·오류', 'Logic', '하나라도 참이면 TRUE', 'TRUE if any argument is true'),
  XlsxFuncInfo('NOT', 'NOT(A1>0)', '논리·오류', 'Logic', '참과 거짓을 반대로 바꿔요', 'Reverse logical value'),
  // 수학·반올림
  XlsxFuncInfo('ROUND', 'ROUND(A1, 2)', '수학·반올림', 'Rounding', '지정한 자릿수로 반올림해요', 'Round to specified digits'),
  XlsxFuncInfo('ROUNDUP', 'ROUNDUP(A1, 0)', '수학·반올림', 'Rounding', '지정한 자릿수로 올림해요', 'Round up away from zero'),
  XlsxFuncInfo('ROUNDDOWN', 'ROUNDDOWN(A1, 0)', '수학·반올림', 'Rounding', '지정한 자릿수로 내림해요', 'Round down toward zero'),
  XlsxFuncInfo('INT', 'INT(A1)', '수학·반올림', 'Rounding', '소수점을 내린 정수를 구해요', 'Round down to nearest integer'),
  XlsxFuncInfo('ABS', 'ABS(A1)', '수학·반올림', 'Rounding', '절댓값을 구해요', 'Absolute value'),
  XlsxFuncInfo('MOD', 'MOD(A1, 2)', '수학·반올림', 'Rounding', '나눈 나머지를 구해요', 'Remainder after division'),
  XlsxFuncInfo('POWER', 'POWER(A1, 2)', '수학·반올림', 'Rounding', '거듭제곱을 계산해요', 'Raise number to a power'),
  XlsxFuncInfo('SQRT', 'SQRT(A1)', '수학·반올림', 'Rounding', '제곱근을 구해요', 'Square root'),
  XlsxFuncInfo('RAND', 'RAND()', '수학·반올림', 'Rounding', '0과 1 사이의 난수를 만들어요', 'Random number between 0 and 1'),
  // 조회·참조
  XlsxFuncInfo('VLOOKUP', 'VLOOKUP(A1, B1:D10, 2, FALSE)', '조회·참조', 'Lookup', '첫 열에서 값을 찾아 지정한 열 값을 가져와요', 'Vertical lookup in table'),
  XlsxFuncInfo('HLOOKUP', 'HLOOKUP(A1, B1:F3, 2, FALSE)', '조회·참조', 'Lookup', '첫 행에서 값을 찾아 지정한 행 값을 가져와요', 'Horizontal lookup in table'),
  XlsxFuncInfo('INDEX', 'INDEX(A1:C10, 2, 3)', '조회·참조', 'Lookup', '범위에서 지정한 행·열의 값을 가져와요', 'Value at row and column in range'),
  XlsxFuncInfo('MATCH', 'MATCH(A1, B1:B10, 0)', '조회·참조', 'Lookup', '범위 안에서 값의 위치를 찾아요', 'Position of value in range'),
  XlsxFuncInfo('XLOOKUP', 'XLOOKUP(A1, B1:B10, C1:C10, "")', '조회·참조', 'Lookup', '검색 범위에서 찾아 결과 범위 값을 가져와요', 'Modern flexible lookup'),
  // 텍스트
  XlsxFuncInfo('CONCAT', 'CONCAT(A1, B1)', '텍스트', 'Text', '여러 글자나 범위를 이어 붙여요', 'Join text values or ranges'),
  XlsxFuncInfo('CONCATENATE', 'CONCATENATE(A1, " ", B1)', '텍스트', 'Text', '여러 글자를 하나로 이어 붙여요', 'Join text strings'),
  XlsxFuncInfo('LEFT', 'LEFT(A1, 3)', '텍스트', 'Text', '왼쪽부터 지정한 글자 수만큼 자릅니다', 'First N characters from left'),
  XlsxFuncInfo('RIGHT', 'RIGHT(A1, 3)', '텍스트', 'Text', '오른쪽부터 지정한 글자 수만큼 자릅니다', 'Last N characters from right'),
  XlsxFuncInfo('MID', 'MID(A1, 2, 3)', '텍스트', 'Text', '중간 위치부터 지정한 길이만큼 자릅니다', 'Substring from start position'),
  XlsxFuncInfo('LEN', 'LEN(A1)', '텍스트', 'Text', '글자 수를 구해요', 'Length of text'),
  XlsxFuncInfo('TRIM', 'TRIM(A1)', '텍스트', 'Text', '불필요한 앞뒤·중복 공백을 지워요', 'Remove extra spaces'),
  XlsxFuncInfo('UPPER', 'UPPER(A1)', '텍스트', 'Text', '영문을 모두 대문자로 바꿔요', 'Convert text to uppercase'),
  XlsxFuncInfo('LOWER', 'LOWER(A1)', '텍스트', 'Text', '영문을 모두 소문자로 바꿔요', 'Convert text to lowercase'),
  XlsxFuncInfo('SUBSTITUTE', 'SUBSTITUTE(A1, "이전", "이후")', '텍스트', 'Text', '특정 글자를 다른 글자로 바꿔요', 'Replace text occurrences'),
  XlsxFuncInfo('TEXT', 'TEXT(A1, "#,##0")', '텍스트', 'Text', '숫자나 날짜를 지정한 형식으로 바꿔요', 'Format value as text'),
  // 날짜·시간
  XlsxFuncInfo('TODAY', 'TODAY()', '날짜·시간', 'Date & Time', '오늘 날짜를 구해요', 'Current date'),
  XlsxFuncInfo('NOW', 'NOW()', '날짜·시간', 'Date & Time', '현재 날짜와 시간을 구해요', 'Current date and time'),
  XlsxFuncInfo('DATE', 'DATE(2026, 12, 5)', '날짜·시간', 'Date & Time', '연·월·일로 날짜를 만들어요', 'Create date from year, month, day'),
  XlsxFuncInfo('YEAR', 'YEAR(A1)', '날짜·시간', 'Date & Time', '날짜에서 연도를 뽑아요', 'Extract year from date'),
  XlsxFuncInfo('MONTH', 'MONTH(A1)', '날짜·시간', 'Date & Time', '날짜에서 월을 뽑아요', 'Extract month from date'),
  XlsxFuncInfo('DAY', 'DAY(A1)', '날짜·시간', 'Date & Time', '날짜에서 일을 뽑아요', 'Extract day from date'),
  XlsxFuncInfo('DATEDIF', 'DATEDIF(A1, B1, "D")', '날짜·시간', 'Date & Time', '두 날짜 사이의 일·월·년 차이를 구해요', 'Difference between two dates'),
];

typedef CellResolver = XlsxVal Function(String? sheetName, int row, int col);

/// 순수 Dart 엑셀 수식 파서 및 계산기
class XlsxFormulaEngine {
  static final math.Random _rng = math.Random();

  /// 열 문자("A".."XFD") → 1-based 열 번호
  static int colToIndex(String col) {
    int n = 0;
    for (int i = 0; i < col.length; i++) {
      final c = col.codeUnitAt(i);
      if (c >= 65 && c <= 90) {
        n = n * 26 + (c - 64);
      } else if (c >= 97 && c <= 122) {
        n = n * 26 + (c - 96);
      } else {
        return 0;
      }
    }
    return n;
  }

  /// 1-based 열 번호 → 열 문자("A".."XFD")
  static String indexToCol(int col) {
    String s = '';
    int n = col;
    while (n > 0) {
      n--;
      s = String.fromCharCode(65 + (n % 26)) + s;
      n ~/= 26;
    }
    return s;
  }

  /// "B12" 또는 "$B$12" → (row, col), 실패 시 null
  static (int, int)? parseCellRef(String ref) {
    final m = RegExp(r'^\$?([A-Za-z]{1,3})\$?(\d+)$').firstMatch(ref.trim());
    if (m == null) return null;
    final col = colToIndex(m.group(1)!);
    final row = int.tryParse(m.group(2)!) ?? 0;
    if (col <= 0 || row <= 0) return null;
    return (row, col);
  }

  /// Excel 1900 직렬 날짜 → DateTime
  static DateTime serialToDate(double serial) {
    // Excel 1900 윤년 버그 보정: 60(1900-02-29) 이후는 1899-12-30 기준
    final int days = serial.floor();
    final double frac = serial - days;
    final int adj = days > 60 ? days : days + 1;
    final DateTime base = DateTime(1899, 12, 30).add(Duration(days: adj));
    final int ms = (frac * 86400000).round();
    return base.add(Duration(milliseconds: ms));
  }

  /// DateTime → Excel 1900 직렬 날짜
  static double dateToSerial(DateTime dt, {bool includeTime = false}) {
    final DateTime midnight = DateTime(dt.year, dt.month, dt.day);
    final int days = midnight.difference(DateTime(1899, 12, 30)).inDays;
    final double d = days <= 60 ? (days - 1).toDouble() : days.toDouble();
    if (!includeTime) return d;
    final double frac = (dt.hour * 3600 + dt.minute * 60 + dt.second + dt.millisecond / 1000.0) / 86400.0;
    return d + frac;
  }

  /// 수식 문자열(앞의 '=' 유무 무관)을 계산
  static XlsxVal evaluate(String formula, CellResolver resolve) {
    String src = formula.trim();
    if (src.startsWith('=')) src = src.substring(1).trim();
    if (src.isEmpty) return const XlsxVal.empty();
    try {
      final tokens = _tokenize(src);
      final parser = _Parser(tokens, resolve);
      final XlsxVal val = parser.parseExpression();
      if (val.isRange) {
        final grid = val.rangeVal!;
        if (grid.isEmpty || grid.first.isEmpty) return const XlsxVal.empty();
        return grid.first.first;
      }
      return val;
    } on _FormulaError catch (e) {
      return XlsxVal.err(e.code);
    } on _UnsupportedFunc catch (e) {
      return XlsxVal.unsupported(e.name);
    } catch (_) {
      return const XlsxVal.err('#VALUE!');
    }
  }
}

class _FormulaError implements Exception {
  final String code;
  const _FormulaError(this.code);
}

class _UnsupportedFunc implements Exception {
  final String name;
  const _UnsupportedFunc(this.name);
}

enum _TokKind { num, str, ident, op, lparen, rparen, comma, colon, bang, eof }

class _Tok {
  final _TokKind kind;
  final String text;
  const _Tok(this.kind, this.text);
}

List<_Tok> _tokenize(String s) {
  final List<_Tok> out = [];
  int i = 0;
  final int n = s.length;
  while (i < n) {
    final int ch = s.codeUnitAt(i);
    if (ch == 32 || ch == 9 || ch == 10 || ch == 13) {
      i++;
      continue;
    }
    // 문자열 리터럴 "..."
    if (ch == 34) {
      i++;
      final buf = StringBuffer();
      while (i < n) {
        if (s.codeUnitAt(i) == 34) {
          if (i + 1 < n && s.codeUnitAt(i + 1) == 34) {
            buf.write('"');
            i += 2;
          } else {
            i++;
            break;
          }
        } else {
          buf.write(s[i]);
          i++;
        }
      }
      out.add(_Tok(_TokKind.str, buf.toString()));
      continue;
    }
    // 따옴표 시트 이름 'Sheet 1'!A1
    if (ch == 39) {
      i++;
      final buf = StringBuffer();
      while (i < n) {
        if (s.codeUnitAt(i) == 39) {
          if (i + 1 < n && s.codeUnitAt(i + 1) == 39) {
            buf.write("'");
            i += 2;
          } else {
            i++;
            break;
          }
        } else {
          buf.write(s[i]);
          i++;
        }
      }
      out.add(_Tok(_TokKind.ident, buf.toString()));
      continue;
    }
    // 숫자
    if ((ch >= 48 && ch <= 57) || (ch == 46 && i + 1 < n && s.codeUnitAt(i + 1) >= 48 && s.codeUnitAt(i + 1) <= 57)) {
      final int start = i;
      while (i < n && s.codeUnitAt(i) >= 48 && s.codeUnitAt(i) <= 57) i++;
      if (i < n && s.codeUnitAt(i) == 46) {
        i++;
        while (i < n && s.codeUnitAt(i) >= 48 && s.codeUnitAt(i) <= 57) i++;
      }
      if (i < n && (s[i] == 'e' || s[i] == 'E')) {
        int j = i + 1;
        if (j < n && (s[j] == '+' || s[j] == '-')) j++;
        if (j < n && s.codeUnitAt(j) >= 48 && s.codeUnitAt(j) <= 57) {
          i = j;
          while (i < n && s.codeUnitAt(i) >= 48 && s.codeUnitAt(i) <= 57) i++;
        }
      }
      out.add(_Tok(_TokKind.num, s.substring(start, i)));
      continue;
    }
    // 오류 리터럴 #DIV/0!, #VALUE!, #N/A 등
    if (ch == 35) {
      final int start = i;
      i++;
      while (i < n && RegExp(r'[A-Za-z0-9/!?]').hasMatch(s[i])) i++;
      out.add(_Tok(_TokKind.ident, s.substring(start, i)));
      continue;
    }
    // 2글자 연산자
    if (i + 1 < n) {
      final two = s.substring(i, i + 2);
      if (two == '<>' || two == '<=' || two == '>=') {
        out.add(_Tok(_TokKind.op, two));
        i += 2;
        continue;
      }
    }
    final c = s[i];
    if (c == '(') { out.add(const _Tok(_TokKind.lparen, '(')); i++; continue; }
    if (c == ')') { out.add(const _Tok(_TokKind.rparen, ')')); i++; continue; }
    if (c == ',') { out.add(const _Tok(_TokKind.comma, ',')); i++; continue; }
    if (c == ':') { out.add(const _Tok(_TokKind.colon, ':')); i++; continue; }
    if (c == '!') { out.add(const _Tok(_TokKind.bang, '!')); i++; continue; }
    if ('+-*/^%&=<>'.contains(c)) {
      out.add(_Tok(_TokKind.op, c));
      i++;
      continue;
    }
    // 식별자 / 셀 참조 / 시트 이름 (한글 포함)
    final int start = i;
    while (i < n && !' \t\r\n(),:!+-*/^%&=<>"\''.contains(s[i])) {
      i++;
    }
    if (i == start) {
      i++;
      continue;
    }
    out.add(_Tok(_TokKind.ident, s.substring(start, i)));
  }
  out.add(const _Tok(_TokKind.eof, ''));
  return out;
}

class _Parser {
  final List<_Tok> tokens;
  final CellResolver resolve;
  int pos = 0;

  _Parser(this.tokens, this.resolve);

  _Tok get cur => pos < tokens.length ? tokens[pos] : const _Tok(_TokKind.eof, '');
  _Tok peek(int offset) => (pos + offset) < tokens.length ? tokens[pos + offset] : const _Tok(_TokKind.eof, '');
  _Tok next() => pos < tokens.length ? tokens[pos++] : const _Tok(_TokKind.eof, '');

  XlsxVal parseExpression() => _parseCompare();

  XlsxVal _parseCompare() {
    XlsxVal left = _parseConcat();
    while (cur.kind == _TokKind.op && const {'=', '<>', '<', '<=', '>', '>='}.contains(cur.text)) {
      final op = next().text;
      final right = _parseConcat();
      left = _evalCompare(_scalar(left), _scalar(right), op);
    }
    return left;
  }

  XlsxVal _parseConcat() {
    XlsxVal left = _parseAddSub();
    while (cur.kind == _TokKind.op && cur.text == '&') {
      next();
      final right = _parseAddSub();
      final a = _scalar(left), b = _scalar(right);
      if (a.isErr) { left = a; continue; }
      if (b.isErr) { left = b; continue; }
      if (a.isUnsupported) { left = a; continue; }
      if (b.isUnsupported) { left = b; continue; }
      left = XlsxVal.str('${a.toText()}${b.toText()}');
    }
    return left;
  }

  XlsxVal _parseAddSub() {
    XlsxVal left = _parseMulDiv();
    while (cur.kind == _TokKind.op && (cur.text == '+' || cur.text == '-')) {
      final op = next().text;
      final right = _parseMulDiv();
      left = _evalArith(_scalar(left), _scalar(right), op);
    }
    return left;
  }

  XlsxVal _parseMulDiv() {
    XlsxVal left = _parsePower();
    while (cur.kind == _TokKind.op && (cur.text == '*' || cur.text == '/')) {
      final op = next().text;
      final right = _parsePower();
      left = _evalArith(_scalar(left), _scalar(right), op);
    }
    return left;
  }

  XlsxVal _parsePower() {
    XlsxVal left = _parseUnary();
    if (cur.kind == _TokKind.op && cur.text == '^') {
      next();
      final right = _parsePower();
      return _evalArith(_scalar(left), _scalar(right), '^');
    }
    return left;
  }

  XlsxVal _parseUnary() {
    if (cur.kind == _TokKind.op && (cur.text == '+' || cur.text == '-')) {
      final op = next().text;
      final v = _scalar(_parseUnary());
      if (v.isErr || v.isUnsupported) return v;
      final n = v.toNumberOrNull();
      if (n == null) return const XlsxVal.err('#VALUE!');
      return XlsxVal.num(op == '-' ? -n : n);
    }
    XlsxVal v = _parsePrimary();
    while (cur.kind == _TokKind.op && cur.text == '%') {
      next();
      final s = _scalar(v);
      if (s.isErr || s.isUnsupported) return s;
      final n = s.toNumberOrNull();
      if (n == null) return const XlsxVal.err('#VALUE!');
      v = XlsxVal.num(n / 100.0);
    }
    return v;
  }

  XlsxVal _parsePrimary() {
    final t = cur;
    if (t.kind == _TokKind.num) {
      next();
      return XlsxVal.num(double.tryParse(t.text) ?? 0);
    }
    if (t.kind == _TokKind.str) {
      next();
      return XlsxVal.str(t.text);
    }
    if (t.kind == _TokKind.lparen) {
      next();
      final inner = parseExpression();
      if (cur.kind == _TokKind.rparen) next();
      return inner;
    }
    if (t.kind == _TokKind.ident) {
      // 오류 리터럴
      if (t.text.startsWith('#')) {
        next();
        return XlsxVal.err(t.text.toUpperCase());
      }
      // 함수 호출: NAME(...)
      if (peek(1).kind == _TokKind.lparen) {
        final String fnName = next().text.toUpperCase();
        next(); // '('
        return _evalFunction(fnName);
      }
      // 시트 참조: Sheet!A1 또는 Sheet!A1:B10
      String? sheetName;
      if (peek(1).kind == _TokKind.bang) {
        sheetName = next().text;
        next(); // '!'
      }
      final String firstRef = next().text;
      if (sheetName == null) {
        final upper = firstRef.toUpperCase();
        if (upper == 'TRUE') return const XlsxVal.boolVal(true);
        if (upper == 'FALSE') return const XlsxVal.boolVal(false);
      }
      final (int, int)? a = XlsxFormulaEngine.parseCellRef(firstRef);
      if (a == null) {
        return const XlsxVal.err('#NAME?');
      }
      // 범위 참조: A1:B10
      if (cur.kind == _TokKind.colon) {
        next();
        if (peek(1).kind == _TokKind.bang) {
          next();
          next();
        }
        final String secondRef = next().text;
        final (int, int)? b = XlsxFormulaEngine.parseCellRef(secondRef);
        if (b == null) return const XlsxVal.err('#REF!');
        return _resolveRange(sheetName, a.$1, a.$2, b.$1, b.$2);
      }
      return resolve(sheetName, a.$1, a.$2);
    }
    return const XlsxVal.empty();
  }

  XlsxVal _resolveRange(String? sheet, int r1, int c1, int r2, int c2) {
    final int top = math.min(r1, r2), bottom = math.max(r1, r2);
    final int left = math.min(c1, c2), right = math.max(c1, c2);
    // 과도한 전체 열/행 참조 안전 상한 (예: A1:A1048576 → 최대 50,000셀)
    final int maxRows = math.min(bottom, top + 5000);
    final int maxCols = math.min(right, left + 200);
    final List<List<XlsxVal>> grid = [];
    for (int r = top; r <= maxRows; r++) {
      final List<XlsxVal> row = [];
      for (int c = left; c <= maxCols; c++) {
        row.add(resolve(sheet, r, c));
      }
      grid.add(row);
    }
    return XlsxVal.range(grid);
  }

  /// 인자 파싱 (괄호 닫을 때까지)
  List<XlsxVal> _parseArgs() {
    final List<XlsxVal> args = [];
    if (cur.kind == _TokKind.rparen) {
      next();
      return args;
    }
    while (cur.kind != _TokKind.eof) {
      if (cur.kind == _TokKind.comma) {
        args.add(const XlsxVal.empty());
        next();
        continue;
      }
      args.add(parseExpression());
      if (cur.kind == _TokKind.comma) {
        next();
        if (cur.kind == _TokKind.rparen) {
          args.add(const XlsxVal.empty());
          next();
          break;
        }
      } else if (cur.kind == _TokKind.rparen) {
        next();
        break;
      } else {
        break;
      }
    }
    return args;
  }

  /// 지연 평가를 위해 인자의 토큰 범위를 건너뛰기
  void _skipBalancedArg() {
    int depth = 0;
    while (cur.kind != _TokKind.eof) {
      if (cur.kind == _TokKind.lparen) {
        depth++;
        next();
      } else if (cur.kind == _TokKind.rparen) {
        if (depth == 0) return;
        depth--;
        next();
      } else if (cur.kind == _TokKind.comma && depth == 0) {
        return;
      } else {
        next();
      }
    }
  }

  void _consumeUntilRparen() {
    int depth = 0;
    while (cur.kind != _TokKind.eof) {
      if (cur.kind == _TokKind.lparen) {
        depth++;
        next();
      } else if (cur.kind == _TokKind.rparen) {
        if (depth == 0) {
          next();
          return;
        }
        depth--;
        next();
      } else {
        next();
      }
    }
  }

  XlsxVal _evalFunction(String fn) {
    // 지연 평가가 필요한 함수: IF, IFERROR, IFS
    if (fn == 'IF') {
      final cond = _scalar(parseExpression());
      if (cond.isErr || cond.isUnsupported) {
        _consumeUntilRparen();
        return cond;
      }
      final b = cond.toBoolOrNull();
      if (b == null) {
        _consumeUntilRparen();
        return const XlsxVal.err('#VALUE!');
      }
      if (cur.kind != _TokKind.comma) {
        _consumeUntilRparen();
        return XlsxVal.boolVal(b);
      }
      next(); // ','
      if (b) {
        final trueVal = cur.kind == _TokKind.comma || cur.kind == _TokKind.rparen ? const XlsxVal.num(0) : parseExpression();
        _consumeUntilRparen();
        return trueVal;
      } else {
        _skipBalancedArg();
        if (cur.kind == _TokKind.comma) {
          next();
          final falseVal = cur.kind == _TokKind.rparen ? const XlsxVal.num(0) : parseExpression();
          _consumeUntilRparen();
          return falseVal;
        }
        _consumeUntilRparen();
        return const XlsxVal.boolVal(false);
      }
    }
    if (fn == 'IFERROR') {
      final first = parseExpression();
      if (cur.kind == _TokKind.comma) {
        next();
        if (first.isErr) {
          final fallback = cur.kind == _TokKind.rparen ? const XlsxVal.empty() : parseExpression();
          _consumeUntilRparen();
          return fallback;
        }
        _consumeUntilRparen();
        return first;
      }
      _consumeUntilRparen();
      return first;
    }
    if (fn == 'IFS') {
      while (cur.kind != _TokKind.eof && cur.kind != _TokKind.rparen) {
        final cond = _scalar(parseExpression());
        if (cond.isErr || cond.isUnsupported) {
          _consumeUntilRparen();
          return cond;
        }
        if (cur.kind != _TokKind.comma) {
          _consumeUntilRparen();
          return const XlsxVal.err('#N/A');
        }
        next();
        final b = cond.toBoolOrNull();
        if (b == null) {
          _consumeUntilRparen();
          return const XlsxVal.err('#VALUE!');
        }
        if (b) {
          final res = parseExpression();
          _consumeUntilRparen();
          return res;
        }
        _skipBalancedArg();
        if (cur.kind == _TokKind.comma) next();
      }
      if (cur.kind == _TokKind.rparen) next();
      return const XlsxVal.err('#N/A');
    }

    final List<XlsxVal> args = _parseArgs();
    // 지원 불가 함수 전파
    for (final a in args) {
      if (a.isUnsupported) return a;
    }
    return _dispatchFunction(fn, args);
  }

  XlsxVal _dispatchFunction(String fn, List<XlsxVal> args) {
    // ── 합계·통계 ──
    switch (fn) {
      case 'SUM':
        return _aggNumbers(args, (nums) => nums.fold<double>(0, (a, b) => a + b), emptyValue: 0);
      case 'AVERAGE':
        return _aggNumbers(args, (nums) => nums.fold<double>(0, (a, b) => a + b) / nums.length, errOnEmpty: '#DIV/0!');
      case 'COUNT': {
        int cnt = 0;
        for (final v in _flatten(args)) {
          if (v.isNum) cnt++;
        }
        return XlsxVal.num(cnt.toDouble());
      }
      case 'COUNTA': {
        int cnt = 0;
        for (final v in _flatten(args)) {
          if (!v.isEmpty) cnt++;
        }
        return XlsxVal.num(cnt.toDouble());
      }
      case 'COUNTBLANK': {
        int cnt = 0;
        for (final v in _flatten(args)) {
          if (v.isEmpty || (v.isStr && v.strVal.isEmpty)) cnt++;
        }
        return XlsxVal.num(cnt.toDouble());
      }
      case 'MIN':
        return _aggNumbers(args, (nums) => nums.reduce(math.min), emptyValue: 0);
      case 'MAX':
        return _aggNumbers(args, (nums) => nums.reduce(math.max), emptyValue: 0);
      case 'MEDIAN':
        return _aggNumbers(args, (nums) {
          final sorted = List<double>.of(nums)..sort();
          final mid = sorted.length ~/ 2;
          return sorted.length.isOdd ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0;
        }, errOnEmpty: '#NUM!');
      case 'PRODUCT':
        return _aggNumbers(args, (nums) => nums.fold<double>(1, (a, b) => a * b), emptyValue: 0);

      // ── 조건부 집계 ──
      case 'SUMIF': {
        if (args.length < 2) return const XlsxVal.err('#VALUE!');
        final range = _asFlatList(args[0]);
        final crit = _scalar(args[1]);
        final sumRange = args.length >= 3 ? _asFlatList(args[2]) : range;
        double total = 0;
        final int len = math.min(range.length, sumRange.length);
        for (int i = 0; i < len; i++) {
          if (_matchesCriteria(range[i], crit)) {
            if (sumRange[i].isNum) total += sumRange[i].numVal;
          }
        }
        return XlsxVal.num(total);
      }
      case 'AVERAGEIF': {
        if (args.length < 2) return const XlsxVal.err('#VALUE!');
        final range = _asFlatList(args[0]);
        final crit = _scalar(args[1]);
        final avgRange = args.length >= 3 ? _asFlatList(args[2]) : range;
        double total = 0;
        int cnt = 0;
        final int len = math.min(range.length, avgRange.length);
        for (int i = 0; i < len; i++) {
          if (_matchesCriteria(range[i], crit) && avgRange[i].isNum) {
            total += avgRange[i].numVal;
            cnt++;
          }
        }
        return cnt == 0 ? const XlsxVal.err('#DIV/0!') : XlsxVal.num(total / cnt);
      }
      case 'COUNTIF': {
        if (args.length < 2) return const XlsxVal.err('#VALUE!');
        final range = _asFlatList(args[0]);
        final crit = _scalar(args[1]);
        int cnt = 0;
        for (final cell in range) {
          if (_matchesCriteria(cell, crit)) cnt++;
        }
        return XlsxVal.num(cnt.toDouble());
      }
      case 'SUMIFS': {
        if (args.length < 3 || args.length.isEven) return const XlsxVal.err('#VALUE!');
        final sumRange = _asFlatList(args[0]);
        final List<(List<XlsxVal>, XlsxVal)> pairs = [];
        for (int i = 1; i + 1 < args.length; i += 2) {
          pairs.add((_asFlatList(args[i]), _scalar(args[i + 1])));
        }
        double total = 0;
        for (int idx = 0; idx < sumRange.length; idx++) {
          bool ok = true;
          for (final (rng, cr) in pairs) {
            if (idx >= rng.length || !_matchesCriteria(rng[idx], cr)) { ok = false; break; }
          }
          if (ok && sumRange[idx].isNum) total += sumRange[idx].numVal;
        }
        return XlsxVal.num(total);
      }
      case 'COUNTIFS': {
        if (args.length < 2 || args.length.isOdd) return const XlsxVal.err('#VALUE!');
        final List<(List<XlsxVal>, XlsxVal)> pairs = [];
        int minLen = 1 << 30;
        for (int i = 0; i + 1 < args.length; i += 2) {
          final rng = _asFlatList(args[i]);
          if (rng.length < minLen) minLen = rng.length;
          pairs.add((rng, _scalar(args[i + 1])));
        }
        int cnt = 0;
        for (int idx = 0; idx < minLen; idx++) {
          bool ok = true;
          for (final (rng, cr) in pairs) {
            if (!_matchesCriteria(rng[idx], cr)) { ok = false; break; }
          }
          if (ok) cnt++;
        }
        return XlsxVal.num(cnt.toDouble());
      }

      // ── 논리 ──
      case 'AND': {
        bool any = false;
        for (final v in _flatten(args)) {
          if (v.isErr) return v;
          if (v.isEmpty) continue;
          final b = v.toBoolOrNull();
          if (b == null) continue;
          any = true;
          if (!b) return const XlsxVal.boolVal(false);
        }
        return any ? const XlsxVal.boolVal(true) : const XlsxVal.err('#VALUE!');
      }
      case 'OR': {
        bool any = false;
        for (final v in _flatten(args)) {
          if (v.isErr) return v;
          if (v.isEmpty) continue;
          final b = v.toBoolOrNull();
          if (b == null) continue;
          any = true;
          if (b) return const XlsxVal.boolVal(true);
        }
        return any ? const XlsxVal.boolVal(false) : const XlsxVal.err('#VALUE!');
      }
      case 'NOT': {
        if (args.isEmpty) return const XlsxVal.err('#VALUE!');
        final v = _scalar(args[0]);
        if (v.isErr) return v;
        final b = v.toBoolOrNull();
        return b == null ? const XlsxVal.err('#VALUE!') : XlsxVal.boolVal(!b);
      }

      // ── 수학·반올림 ──
      case 'ROUND':
      case 'ROUNDUP':
      case 'ROUNDDOWN': {
        if (args.length < 2) return const XlsxVal.err('#VALUE!');
        final a = _numArg(args[0]), d = _numArg(args[1]);
        if (a.$2 != null) return a.$2!;
        if (d.$2 != null) return d.$2!;
        final double factor = math.pow(10, d.$1.truncate()).toDouble();
        final double scaled = a.$1 * factor;
        double res;
        if (fn == 'ROUND') {
          res = scaled >= 0 ? (scaled + 0.5).floorToDouble() : (scaled - 0.5).ceilToDouble();
        } else if (fn == 'ROUNDUP') {
          res = scaled >= 0 ? scaled.ceilToDouble() : scaled.floorToDouble();
        } else {
          res = scaled.truncateToDouble();
        }
        return XlsxVal.num(res / factor);
      }
      case 'INT': {
        if (args.isEmpty) return const XlsxVal.err('#VALUE!');
        final a = _numArg(args[0]);
        return a.$2 ?? XlsxVal.num(a.$1.floorToDouble());
      }
      case 'ABS': {
        if (args.isEmpty) return const XlsxVal.err('#VALUE!');
        final a = _numArg(args[0]);
        return a.$2 ?? XlsxVal.num(a.$1.abs());
      }
      case 'MOD': {
        if (args.length < 2) return const XlsxVal.err('#VALUE!');
        final a = _numArg(args[0]), b = _numArg(args[1]);
        if (a.$2 != null) return a.$2!;
        if (b.$2 != null) return b.$2!;
        if (b.$1 == 0) return const XlsxVal.err('#DIV/0!');
        return XlsxVal.num(a.$1 - b.$1 * (a.$1 / b.$1).floor());
      }
      case 'POWER': {
        if (args.length < 2) return const XlsxVal.err('#VALUE!');
        final a = _numArg(args[0]), b = _numArg(args[1]);
        if (a.$2 != null) return a.$2!;
        if (b.$2 != null) return b.$2!;
        final r = math.pow(a.$1, b.$1).toDouble();
        return r.isNaN || r.isInfinite ? const XlsxVal.err('#NUM!') : XlsxVal.num(r);
      }
      case 'SQRT': {
        if (args.isEmpty) return const XlsxVal.err('#VALUE!');
        final a = _numArg(args[0]);
        if (a.$2 != null) return a.$2!;
        if (a.$1 < 0) return const XlsxVal.err('#NUM!');
        return XlsxVal.num(math.sqrt(a.$1));
      }
      case 'RAND':
        return XlsxVal.num(XlsxFormulaEngine._rng.nextDouble());

      // ── 조회·참조 ──
      case 'VLOOKUP': {
        if (args.length < 3) return const XlsxVal.err('#VALUE!');
        final key = _scalar(args[0]);
        if (key.isErr) return key;
        final grid = _asGrid(args[1]);
        final colIdx = _numArg(args[2]);
        if (colIdx.$2 != null) return colIdx.$2!;
        final int ci = colIdx.$1.truncate() - 1;
        if (ci < 0 || grid.isEmpty || ci >= grid.first.length) return const XlsxVal.err('#REF!');
        final bool approx = args.length < 4 ? true : (_scalar(args[3]).toBoolOrNull() ?? true);
        int found = -1;
        if (!approx) {
          for (int r = 0; r < grid.length; r++) {
            if (_valuesEqual(grid[r][0], key)) { found = r; break; }
          }
        } else {
          for (int r = 0; r < grid.length; r++) {
            final cmp = _compareValues(grid[r][0], key);
            if (cmp != null && cmp <= 0) found = r;
          }
        }
        return found < 0 ? const XlsxVal.err('#N/A') : grid[found][ci];
      }
      case 'HLOOKUP': {
        if (args.length < 3) return const XlsxVal.err('#VALUE!');
        final key = _scalar(args[0]);
        if (key.isErr) return key;
        final grid = _asGrid(args[1]);
        final rowIdx = _numArg(args[2]);
        if (rowIdx.$2 != null) return rowIdx.$2!;
        final int ri = rowIdx.$1.truncate() - 1;
        if (ri < 0 || ri >= grid.length || grid.first.isEmpty) return const XlsxVal.err('#REF!');
        final bool approx = args.length < 4 ? true : (_scalar(args[3]).toBoolOrNull() ?? true);
        int found = -1;
        final firstRow = grid[0];
        if (!approx) {
          for (int c = 0; c < firstRow.length; c++) {
            if (_valuesEqual(firstRow[c], key)) { found = c; break; }
          }
        } else {
          for (int c = 0; c < firstRow.length; c++) {
            final cmp = _compareValues(firstRow[c], key);
            if (cmp != null && cmp <= 0) found = c;
          }
        }
        return found < 0 ? const XlsxVal.err('#N/A') : grid[ri][found];
      }
      case 'INDEX': {
        if (args.length < 2) return const XlsxVal.err('#VALUE!');
        final grid = _asGrid(args[0]);
        final rArg = _numArg(args[1]);
        if (rArg.$2 != null) return rArg.$2!;
        final int ri = rArg.$1.truncate();
        int ci = 1;
        if (args.length >= 3 && !args[2].isEmpty) {
          final cArg = _numArg(args[2]);
          if (cArg.$2 != null) return cArg.$2!;
          ci = cArg.$1.truncate();
        } else if (grid.length == 1 && ri > 1) {
          // 1행 범위에서 INDEX(A1:E1, 3) 형태 허용
          return ri <= grid[0].length ? grid[0][ri - 1] : const XlsxVal.err('#REF!');
        }
        if (ri < 1 || ri > grid.length || ci < 1 || ci > grid[ri - 1].length) return const XlsxVal.err('#REF!');
        return grid[ri - 1][ci - 1];
      }
      case 'MATCH': {
        if (args.length < 2) return const XlsxVal.err('#VALUE!');
        final key = _scalar(args[0]);
        if (key.isErr) return key;
        final list = _asFlatList(args[1]);
        final int matchType = args.length >= 3 ? (_numArg(args[2]).$1.truncate()) : 1;
        if (matchType == 0) {
          for (int i = 0; i < list.length; i++) {
            if (_valuesEqual(list[i], key)) return XlsxVal.num((i + 1).toDouble());
          }
          return const XlsxVal.err('#N/A');
        } else if (matchType > 0) {
          int found = -1;
          for (int i = 0; i < list.length; i++) {
            final cmp = _compareValues(list[i], key);
            if (cmp != null && cmp <= 0) found = i;
          }
          return found < 0 ? const XlsxVal.err('#N/A') : XlsxVal.num((found + 1).toDouble());
        } else {
          int found = -1;
          for (int i = 0; i < list.length; i++) {
            final cmp = _compareValues(list[i], key);
            if (cmp != null && cmp >= 0) found = i;
          }
          return found < 0 ? const XlsxVal.err('#N/A') : XlsxVal.num((found + 1).toDouble());
        }
      }
      case 'XLOOKUP': {
        if (args.length < 3) return const XlsxVal.err('#VALUE!');
        final key = _scalar(args[0]);
        if (key.isErr) return key;
        final lookup = _asFlatList(args[1]);
        final ret = _asFlatList(args[2]);
        final fallback = args.length >= 4 && !args[3].isEmpty ? _scalar(args[3]) : const XlsxVal.err('#N/A');
        final int len = math.min(lookup.length, ret.length);
        for (int i = 0; i < len; i++) {
          if (_valuesEqual(lookup[i], key)) return ret[i];
        }
        return fallback;
      }

      // ── 텍스트 ──
      case 'CONCAT':
      case 'CONCATENATE': {
        final buf = StringBuffer();
        for (final v in _flatten(args)) {
          if (v.isErr) return v;
          buf.write(v.toText());
        }
        return XlsxVal.str(buf.toString());
      }
      case 'LEFT': {
        if (args.isEmpty) return const XlsxVal.err('#VALUE!');
        final s = _scalar(args[0]);
        if (s.isErr) return s;
        final int n = args.length >= 2 ? _numArg(args[1]).$1.truncate() : 1;
        if (n < 0) return const XlsxVal.err('#VALUE!');
        final text = s.toText();
        return XlsxVal.str(n >= text.length ? text : text.substring(0, n));
      }
      case 'RIGHT': {
        if (args.isEmpty) return const XlsxVal.err('#VALUE!');
        final s = _scalar(args[0]);
        if (s.isErr) return s;
        final int n = args.length >= 2 ? _numArg(args[1]).$1.truncate() : 1;
        if (n < 0) return const XlsxVal.err('#VALUE!');
        final text = s.toText();
        return XlsxVal.str(n >= text.length ? text : text.substring(text.length - n));
      }
      case 'MID': {
        if (args.length < 3) return const XlsxVal.err('#VALUE!');
        final s = _scalar(args[0]);
        if (s.isErr) return s;
        final int start = _numArg(args[1]).$1.truncate();
        final int count = _numArg(args[2]).$1.truncate();
        if (start < 1 || count < 0) return const XlsxVal.err('#VALUE!');
        final text = s.toText();
        if (start - 1 >= text.length) return const XlsxVal.str('');
        final int end = math.min(text.length, start - 1 + count);
        return XlsxVal.str(text.substring(start - 1, end));
      }
      case 'LEN': {
        if (args.isEmpty) return const XlsxVal.err('#VALUE!');
        final s = _scalar(args[0]);
        return s.isErr ? s : XlsxVal.num(s.toText().length.toDouble());
      }
      case 'TRIM': {
        if (args.isEmpty) return const XlsxVal.err('#VALUE!');
        final s = _scalar(args[0]);
        return s.isErr ? s : XlsxVal.str(s.toText().trim().replaceAll(RegExp(r' {2,}'), ' '));
      }
      case 'UPPER': {
        if (args.isEmpty) return const XlsxVal.err('#VALUE!');
        final s = _scalar(args[0]);
        return s.isErr ? s : XlsxVal.str(s.toText().toUpperCase());
      }
      case 'LOWER': {
        if (args.isEmpty) return const XlsxVal.err('#VALUE!');
        final s = _scalar(args[0]);
        return s.isErr ? s : XlsxVal.str(s.toText().toLowerCase());
      }
      case 'SUBSTITUTE': {
        if (args.length < 3) return const XlsxVal.err('#VALUE!');
        final text = _scalar(args[0]), oldS = _scalar(args[1]), newS = _scalar(args[2]);
        if (text.isErr) return text;
        final String src = text.toText(), o = oldS.toText(), nw = newS.toText();
        if (o.isEmpty) return XlsxVal.str(src);
        if (args.length >= 4) {
          final int nth = _numArg(args[3]).$1.truncate();
          if (nth < 1) return const XlsxVal.err('#VALUE!');
          int pos = 0, count = 0;
          while (true) {
            final idx = src.indexOf(o, pos);
            if (idx < 0) return XlsxVal.str(src);
            count++;
            if (count == nth) return XlsxVal.str(src.substring(0, idx) + nw + src.substring(idx + o.length));
            pos = idx + o.length;
          }
        }
        return XlsxVal.str(src.replaceAll(o, nw));
      }
      case 'TEXT': {
        if (args.length < 2) return const XlsxVal.err('#VALUE!');
        final v = _scalar(args[0]);
        if (v.isErr) return v;
        final fmt = _scalar(args[1]).toText();
        return XlsxVal.str(_formatTextFunction(v, fmt));
      }

      // ── 날짜·시간 ──
      case 'TODAY':
        return XlsxVal.num(XlsxFormulaEngine.dateToSerial(DateTime.now(), includeTime: false));
      case 'NOW':
        return XlsxVal.num(XlsxFormulaEngine.dateToSerial(DateTime.now(), includeTime: true));
      case 'DATE': {
        if (args.length < 3) return const XlsxVal.err('#VALUE!');
        final y = _numArg(args[0]), m = _numArg(args[1]), d = _numArg(args[2]);
        if (y.$2 != null) return y.$2!;
        if (m.$2 != null) return m.$2!;
        if (d.$2 != null) return d.$2!;
        int yr = y.$1.truncate();
        if (yr >= 0 && yr < 1900) yr += 1900;
        final dt = DateTime(yr, m.$1.truncate(), d.$1.truncate());
        return XlsxVal.num(XlsxFormulaEngine.dateToSerial(dt));
      }
      case 'YEAR':
      case 'MONTH':
      case 'DAY': {
        if (args.isEmpty) return const XlsxVal.err('#VALUE!');
        final dt = _toDate(args[0]);
        if (dt == null) return const XlsxVal.err('#VALUE!');
        return XlsxVal.num((fn == 'YEAR' ? dt.year : fn == 'MONTH' ? dt.month : dt.day).toDouble());
      }
      case 'DATEDIF': {
        if (args.length < 3) return const XlsxVal.err('#VALUE!');
        final start = _toDate(args[0]), end = _toDate(args[1]);
        if (start == null || end == null) return const XlsxVal.err('#VALUE!');
        if (start.isAfter(end)) return const XlsxVal.err('#NUM!');
        final unit = _scalar(args[2]).toText().trim().toUpperCase();
        if (unit == 'D') return XlsxVal.num(end.difference(start).inDays.toDouble());
        int years = end.year - start.year;
        int months = end.month - start.month;
        int days = end.day - start.day;
        if (days < 0) months--;
        if (months < 0) { years--; months += 12; }
        if (unit == 'Y') return XlsxVal.num(years.toDouble());
        if (unit == 'M') return XlsxVal.num((years * 12 + months).toDouble());
        if (unit == 'YM') return XlsxVal.num(months.toDouble());
        if (unit == 'MD') {
          if (days >= 0) return XlsxVal.num(days.toDouble());
          final prevMonthEnd = DateTime(end.year, end.month, 0).day;
          return XlsxVal.num((prevMonthEnd - start.day + end.day).toDouble());
        }
        if (unit == 'YD') {
          final anniv = DateTime(end.year, start.month, start.day);
          final base = anniv.isAfter(end) ? DateTime(end.year - 1, start.month, start.day) : anniv;
          return XlsxVal.num(end.difference(base).inDays.toDouble());
        }
        return const XlsxVal.err('#NUM!');
      }
    }
    throw _UnsupportedFunc(fn);
  }

  XlsxVal _scalar(XlsxVal v) {
    if (!v.isRange) return v;
    final grid = v.rangeVal!;
    if (grid.isEmpty || grid.first.isEmpty) return const XlsxVal.empty();
    return grid.first.first;
  }

  List<XlsxVal> _flatten(List<XlsxVal> args) {
    final List<XlsxVal> out = [];
    for (final a in args) {
      if (a.isRange) {
        for (final row in a.rangeVal!) {
          out.addAll(row);
        }
      } else {
        out.add(a);
      }
    }
    return out;
  }

  List<XlsxVal> _asFlatList(XlsxVal v) => _flatten([v]);

  List<List<XlsxVal>> _asGrid(XlsxVal v) => v.isRange ? v.rangeVal! : [[v]];

  (double, XlsxVal?) _numArg(XlsxVal v) {
    final s = _scalar(v);
    if (s.isErr || s.isUnsupported) return (0, s);
    final n = s.toNumberOrNull();
    if (n == null) return (0, const XlsxVal.err('#VALUE!'));
    return (n, null);
  }

  XlsxVal _aggNumbers(List<XlsxVal> args, double Function(List<double>) op, {double? emptyValue, String? errOnEmpty}) {
    final List<double> nums = [];
    for (final a in args) {
      if (a.isRange) {
        for (final row in a.rangeVal!) {
          for (final cell in row) {
            if (cell.isErr || cell.isUnsupported) return cell;
            if (cell.isNum) nums.add(cell.numVal);
          }
        }
      } else {
        if (a.isErr || a.isUnsupported) return a;
        if (a.isEmpty) continue;
        final n = a.toNumberOrNull();
        if (n == null) return const XlsxVal.err('#VALUE!');
        nums.add(n);
      }
    }
    if (nums.isEmpty) {
      if (errOnEmpty != null) return XlsxVal.err(errOnEmpty);
      return XlsxVal.num(emptyValue ?? 0);
    }
    return XlsxVal.num(op(nums));
  }

  XlsxVal _evalArith(XlsxVal a, XlsxVal b, String op) {
    if (a.isErr || a.isUnsupported) return a;
    if (b.isErr || b.isUnsupported) return b;
    final na = a.toNumberOrNull(), nb = b.toNumberOrNull();
    if (na == null || nb == null) return const XlsxVal.err('#VALUE!');
    switch (op) {
      case '+': return XlsxVal.num(na + nb);
      case '-': return XlsxVal.num(na - nb);
      case '*': return XlsxVal.num(na * nb);
      case '/': return nb == 0 ? const XlsxVal.err('#DIV/0!') : XlsxVal.num(na / nb);
      case '^': {
        final r = math.pow(na, nb).toDouble();
        return r.isNaN || r.isInfinite ? const XlsxVal.err('#NUM!') : XlsxVal.num(r);
      }
      default: return const XlsxVal.err('#VALUE!');
    }
  }

  XlsxVal _evalCompare(XlsxVal a, XlsxVal b, String op) {
    if (a.isErr || a.isUnsupported) return a;
    if (b.isErr || b.isUnsupported) return b;
    final cmp = _compareValues(a, b) ?? 0;
    final bool res = switch (op) {
      '=' => cmp == 0,
      '<>' => cmp != 0,
      '<' => cmp < 0,
      '<=' => cmp <= 0,
      '>' => cmp > 0,
      '>=' => cmp >= 0,
      _ => false,
    };
    return XlsxVal.boolVal(res);
  }

  int? _compareValues(XlsxVal a, XlsxVal b) {
    if (a.isEmpty && b.isEmpty) return 0;
    if (a.isNum && b.isNum) return a.numVal.compareTo(b.numVal);
    if (a.isNum && b.isEmpty) return a.numVal.compareTo(0);
    if (a.isEmpty && b.isNum) return 0.0.compareTo(b.numVal);
    if (a.isBool && b.isBool) return (a.boolVal ? 1 : 0).compareTo(b.boolVal ? 1 : 0);
    if ((a.isStr || a.isEmpty) && (b.isStr || b.isEmpty)) {
      return a.toText().toLowerCase().compareTo(b.toText().toLowerCase());
    }
    // Excel 타입 순서: 숫자 < 문자열 < 불리언
    int rank(XlsxVal v) => v.isNum ? 0 : v.isStr ? 1 : v.isBool ? 2 : -1;
    return rank(a).compareTo(rank(b));
  }

  bool _valuesEqual(XlsxVal a, XlsxVal b) {
    if (a.isStr && b.isStr) return a.strVal.toLowerCase() == b.strVal.toLowerCase();
    if (a.isNum && b.isNum) return (a.numVal - b.numVal).abs() < 1e-12;
    if (a.isBool && b.isBool) return a.boolVal == b.boolVal;
    if (a.isEmpty && b.isEmpty) return true;
    return false;
  }

  bool _matchesCriteria(XlsxVal cell, XlsxVal crit) {
    if (crit.isNum) {
      final n = cell.toNumberOrNull(strict: true);
      return n != null && (n - crit.numVal).abs() < 1e-12;
    }
    if (crit.isBool) return cell.isBool && cell.boolVal == crit.boolVal;
    final String s = crit.toText();
    final m = RegExp(r'^(<>|<=|>=|<|>|=)(.*)$').firstMatch(s);
    if (m != null) {
      final op = m.group(1)!;
      final rhsStr = m.group(2)!.trim();
      final rhsNum = double.tryParse(rhsStr);
      final XlsxVal rhs = rhsNum != null ? XlsxVal.num(rhsNum) : XlsxVal.str(rhsStr);
      if (rhsNum != null && !cell.isNum) {
        return op == '<>';
      }
      final cmp = _compareValues(cell, rhs);
      if (cmp == null) return false;
      return switch (op) {
        '=' => cmp == 0,
        '<>' => cmp != 0,
        '<' => cmp < 0,
        '<=' => cmp <= 0,
        '>' => cmp > 0,
        '>=' => cmp >= 0,
        _ => false,
      };
    }
    // 와일드카드 (*, ?) 지원
    if (s.contains('*') || s.contains('?')) {
      final escaped = RegExp.escape(s).replaceAll(r'\*', '.*').replaceAll(r'\?', '.');
      return RegExp('^$escaped\$', caseSensitive: false).hasMatch(cell.toText());
    }
    final numCrit = double.tryParse(s);
    if (numCrit != null && cell.isNum) return (cell.numVal - numCrit).abs() < 1e-12;
    return cell.toText().toLowerCase() == s.toLowerCase();
  }

  DateTime? _toDate(XlsxVal v) {
    final s = _scalar(v);
    if (s.isNum) return XlsxFormulaEngine.serialToDate(s.numVal);
    if (s.isStr) {
      final parsed = DateTime.tryParse(s.strVal.trim().replaceAll('/', '-'));
      if (parsed != null) return parsed;
    }
    return null;
  }

  String _formatTextFunction(XlsxVal v, String fmt) {
    final String lower = fmt.toLowerCase();
    // 날짜 형식
    if (lower.contains('yyyy') || lower.contains('mm') || lower.contains('dd')) {
      final dt = _toDate(v);
      if (dt != null) {
        String out = fmt;
        out = out.replaceAll('yyyy', dt.year.toString().padLeft(4, '0'));
        out = out.replaceAll('YYYY', dt.year.toString().padLeft(4, '0'));
        out = out.replaceAll('yy', (dt.year % 100).toString().padLeft(2, '0'));
        out = out.replaceAll('mm', dt.month.toString().padLeft(2, '0'));
        out = out.replaceAll('MM', dt.month.toString().padLeft(2, '0'));
        out = out.replaceAll('dd', dt.day.toString().padLeft(2, '0'));
        out = out.replaceAll('DD', dt.day.toString().padLeft(2, '0'));
        return out;
      }
    }
    final n = v.toNumberOrNull();
    if (n == null) return v.toText();
    final bool pct = fmt.contains('%');
    final double val = pct ? n * 100 : n;
    final int dot = fmt.indexOf('.');
    int decimals = 0;
    if (dot >= 0) {
      for (int i = dot + 1; i < fmt.length; i++) {
        if (fmt[i] == '0' || fmt[i] == '#') decimals++;
      }
    }
    String numStr = val.toStringAsFixed(decimals);
    if (fmt.contains(',')) {
      final parts = numStr.split('.');
      final neg = parts[0].startsWith('-');
      final digits = neg ? parts[0].substring(1) : parts[0];
      final grouped = digits.replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
      numStr = '${neg ? '-' : ''}$grouped${parts.length > 1 ? '.${parts[1]}' : ''}';
    }
    return pct ? '$numStr%' : numStr;
  }
}
