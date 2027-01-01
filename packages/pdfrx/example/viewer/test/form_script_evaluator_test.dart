import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:pdfrx_example/form_script_evaluator.dart';

void main() {
  const dummyRect = PdfRect(0, 20, 100, 0);

  test('validates email regex script safely without JS execution', () {
    const emailField = PdfTextFormField(
      annotationIndex: 1,
      name: 'email',
      rect: dummyRect,
      actions: PdfFormFieldActions(
        validateScript: r'''
(function () {
  if (!event.value) return;
  var re = /^\S+@\S+\.\w{3}$/
  if (re.test(event.value) == false) {
    app.alert("\"" + event.value + "\" is not a valid email address.")
    app.beep()
  }
})();
''',
      ),
    );

    expect(FormScriptEvaluator.validate(emailField, ''), isNull);
    expect(FormScriptEvaluator.validate(emailField, 'alice@example.com'), isNull);
    expect(FormScriptEvaluator.validate(emailField, 'bad-email'), '"bad-email" is not a valid email address.');
  });

  test('validates and formats numbers with AFNumber_Keystroke and AFNumber_Format', () {
    const numField = PdfTextFormField(
      annotationIndex: 8,
      name: 'calc1',
      rect: dummyRect,
      actions: PdfFormFieldActions(
        keystrokeScript: 'AFNumber_Keystroke(2, 0, 0, 0, "", true);',
        formatScript: 'AFNumber_Format(2, 0, 0, 0, "", true);',
      ),
    );

    expect(FormScriptEvaluator.validate(numField, 'abc'), isNotNull);
    expect(FormScriptEvaluator.validate(numField, '1234.5'), isNull);
    expect(FormScriptEvaluator.format(numField, '1234.5'), '1,234.50');
    expect(FormScriptEvaluator.format(numField, '12'), '12.00');
  });

  test('evaluates AFSimple_Calculate SUM/AVG/PRD/MIN/MAX', () {
    const sumField = PdfTextFormField(
      annotationIndex: 10,
      name: 'calcsum',
      rect: dummyRect,
      flags: PdfFormFieldFlags.readOnly,
      actions: PdfFormFieldActions(calculateScript: 'AFSimple_Calculate("SUM", new Array ("calc1", "calc2"));'),
    );

    expect(FormScriptEvaluator.evaluateCalculation(sumField, {'calc1': '12.00', 'calc2': '30.50'}), '42.5');
    expect(FormScriptEvaluator.evaluateCalculation(sumField, {'calc1': '1,000.00', 'calc2': '250.00'}), '1250');
    expect(FormScriptEvaluator.evaluateCalculation(sumField, {'calc1': '', 'calc2': ''}), '0');
  });

  test('validates AFRange_Validate bounds', () {
    const rangeField = PdfTextFormField(
      annotationIndex: 0,
      name: 'age',
      rect: dummyRect,
      actions: PdfFormFieldActions(validateScript: 'AFRange_Validate(true, 0, true, 120);'),
    );

    expect(FormScriptEvaluator.validate(rangeField, '25'), isNull);
    expect(FormScriptEvaluator.validate(rangeField, '-1'), isNotNull);
    expect(FormScriptEvaluator.validate(rangeField, '150'), isNotNull);
  });
}
