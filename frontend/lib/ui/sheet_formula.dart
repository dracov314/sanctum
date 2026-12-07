// Derived-stat formulas for the system-agnostic character sheet.
//
// A formula is either a bare expression ("Constitution * 2") or text with
// {expression} parts ("{Movement * 2}m", "1d10+{Reflexes}") — the braces form
// lets a result carry units or dice notation. Expressions support numbers,
// characteristic names (case-insensitive, spaces allowed), + - * / ( ) and
// round / floor / ceil / min / max. A plain arithmetic parser — nothing is
// ever executed as code.

class FormulaError implements Exception {
  final String message;
  const FormulaError(this.message);
  @override
  String toString() => message;
}

/// Evaluates [formula] against [values] (characteristic name → its value as
/// typed on the sheet). Throws [FormulaError] on bad syntax, an unknown name,
/// or a characteristic that has no numeric value yet.
String evaluateFormula(String formula, Map<String, String> values) {
  final f = formula.trim();
  if (!f.contains('{')) return formatNumber(_Parser(f, values).parse());
  return f.replaceAllMapped(RegExp(r'\{([^{}]*)\}'),
      (m) => formatNumber(_Parser(m.group(1)!, values).parse()));
}

/// Whole numbers print without a decimal; anything else to one place.
String formatNumber(num n) =>
    n == n.roundToDouble() ? n.round().toString() : n.toStringAsFixed(1);

class _Parser {
  final String src;
  final Map<String, String> values;
  // Longest names first so "Body Points" wins over "Body".
  late final List<String> _names = values.keys.toList()..sort((a, b) => b.length.compareTo(a.length));
  int _pos = 0;

  _Parser(this.src, this.values);

  num parse() {
    if (src.trim().isEmpty) throw const FormulaError('Empty formula');
    final v = _expr();
    _skip();
    if (_pos < src.length) throw FormulaError('Unexpected "${src[_pos]}"');
    return v;
  }

  void _skip() {
    while (_pos < src.length && src[_pos] == ' ') {
      _pos++;
    }
  }

  bool _eat(String c) {
    _skip();
    if (_pos < src.length && src[_pos] == c) {
      _pos++;
      return true;
    }
    return false;
  }

  num _expr() {
    var v = _term();
    while (true) {
      if (_eat('+')) {
        v += _term();
      } else if (_eat('-')) {
        v -= _term();
      } else {
        return v;
      }
    }
  }

  num _term() {
    var v = _factor();
    while (true) {
      if (_eat('*')) {
        v *= _factor();
      } else if (_eat('/')) {
        final d = _factor();
        if (d == 0) throw const FormulaError('Division by zero');
        v /= d;
      } else {
        return v;
      }
    }
  }

  num _factor() {
    if (_eat('-')) return -_factor();
    if (_eat('(')) {
      final v = _expr();
      if (!_eat(')')) throw const FormulaError('Missing ")"');
      return v;
    }
    _skip();
    if (_pos >= src.length) throw const FormulaError('Formula ends too early');

    final number = RegExp(r'\d+(\.\d+)?').matchAsPrefix(src, _pos);
    if (number != null) {
      _pos = number.end;
      return double.parse(number.group(0)!);
    }

    final lower = src.toLowerCase();
    for (final n in _names) {
      final end = _pos + n.length;
      if (lower.startsWith(n.toLowerCase(), _pos) &&
          (end >= src.length || !RegExp(r'[A-Za-z0-9_]').hasMatch(src[end]))) {
        _pos = end;
        final raw = values[n]!.trim();
        final parsed = double.tryParse(raw);
        if (parsed == null) {
          throw FormulaError(raw.isEmpty ? '$n has no value yet' : '$n isn\'t a number ("$raw")');
        }
        return parsed;
      }
    }

    final ident = RegExp(r'[A-Za-z_]+').matchAsPrefix(src, _pos);
    if (ident != null) {
      final name = ident.group(0)!.toLowerCase();
      const fns = {'round', 'floor', 'ceil', 'min', 'max'};
      if (fns.contains(name)) {
        _pos = ident.end;
        if (!_eat('(')) throw FormulaError('$name needs "("');
        final args = <num>[_expr()];
        while (_eat(',')) {
          args.add(_expr());
        }
        if (!_eat(')')) throw const FormulaError('Missing ")"');
        return switch (name) {
          'round' => args.first.round(),
          'floor' => args.first.floor(),
          'ceil' => args.first.ceil(),
          'min' => args.reduce((a, b) => a < b ? a : b),
          _ => args.reduce((a, b) => a > b ? a : b),
        };
      }
      throw FormulaError('Unknown name "${ident.group(0)}"');
    }
    throw FormulaError('Unexpected "${src[_pos]}"');
  }
}
