import 'package:flutter_test/flutter_test.dart';
import 'package:sanctum/ui/sheet_formula.dart';

void main() {
  final v = {'Constitution': '10', 'Body': '9', 'Movement': '13', 'Reflexes': '10', 'Body Points': '4', 'Luck': ''};
  test('arithmetic', () {
    expect(evaluateFormula('Constitution * 2', v), '20');
    expect(evaluateFormula('(Body + Constitution) / 2', v), '9.5');
    expect(evaluateFormula('round((Body + Constitution) / 2)', v), '10');
    expect(evaluateFormula('floor(Body / 2)', v), '4');
    expect(evaluateFormula('max(Body, Reflexes) - 1', v), '9');
    expect(evaluateFormula('-Body + 10', v), '1');
  });
  test('case-insensitive, longest name wins', () {
    expect(evaluateFormula('constitution', v), '10');
    expect(evaluateFormula('Body Points * 10', v), '40');
  });
  test('templates', () {
    expect(evaluateFormula('{Movement * 2}m', v), '26m');
    expect(evaluateFormula('1d10+{Reflexes}', v), '1d10+10');
  });
  test('errors', () {
    expect(() => evaluateFormula('Luck * 2', v), throwsA(isA<FormulaError>()));
    expect(() => evaluateFormula('Strength', v), throwsA(isA<FormulaError>()));
    expect(() => evaluateFormula('Body *', v), throwsA(isA<FormulaError>()));
    expect(() => evaluateFormula('Body / 0', v), throwsA(isA<FormulaError>()));
    expect(() => evaluateFormula('(Body', v), throwsA(isA<FormulaError>()));
  });
}
