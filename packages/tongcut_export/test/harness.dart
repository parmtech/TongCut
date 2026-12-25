/// Minimal offline test harness (no package:test dependency).
/// Every assertion is counted; failures are collected with the test name.
library;

// ignore_for_file: avoid_print

class Harness {
  int _passed = 0;
  int _failed = 0;
  int _assertions = 0;
  final List<String> _failures = [];
  String _currentTest = '';

  int get passed => _passed;
  int get failed => _failed;
  int get assertions => _assertions;
  List<String> get failures => List.unmodifiable(_failures);

  void test(String name, void Function() body) {
    _currentTest = name;
    try {
      body();
      _passed++;
    } catch (error) {
      _failed++;
      _failures.add('FAIL: $name\n      $error');
    }
  }

  Never _fail(String message) => throw StateError('[$_currentTest] $message');

  void expectEq(Object? actual, Object? expected, [String? reason]) {
    _assertions++;
    if (actual != expected) {
      _fail('expected <$expected> but got <$actual>'
          '${reason == null ? '' : ' ($reason)'}');
    }
  }

  void expectTrue(bool actual, [String? reason]) =>
      expectEq(actual, true, reason);

  void expectFalse(bool actual, [String? reason]) =>
      expectEq(actual, false, reason);

  void expectClose(double actual, double expected, double tolerance,
      [String? reason]) {
    _assertions++;
    if ((actual - expected).abs() > tolerance) {
      _fail('expected <$expected> +/- $tolerance but got <$actual>'
          '${reason == null ? '' : ' ($reason)'}');
    }
  }

  void expectContains(String actual, String needle, [String? reason]) {
    _assertions++;
    if (!actual.contains(needle)) {
      _fail('expected <$actual> to contain <$needle>'
          '${reason == null ? '' : ' ($reason)'}');
    }
  }

  void expectListContains(List<String> actual, String needle) {
    _assertions++;
    if (!actual.contains(needle)) {
      _fail('expected $actual to contain <$needle>');
    }
  }

  /// The pair (flag, value) appears consecutively in [args].
  void expectArgPair(List<String> args, String flag, String value) {
    _assertions++;
    for (var i = 0; i + 1 < args.length; i++) {
      if (args[i] == flag && args[i + 1] == value) return;
    }
    _fail('expected args to contain [$flag $value] consecutively: $args');
  }

  void expectThrows<T>(void Function() body, [String? reason]) {
    _assertions++;
    try {
      body();
    } catch (error) {
      if (error is T) return;
      _fail('expected $T but threw ${error.runtimeType}: $error');
    }
    _fail('expected $T but nothing was thrown'
        '${reason == null ? '' : ' ($reason)'}');
  }

  /// Print the exact tally and return a process exit code.
  int report() {
    for (final failure in _failures) {
      print(failure);
    }
    print('tests: ${_passed + _failed}, passed: $_passed, '
        'failed: $_failed, assertions: $_assertions');
    return _failed == 0 ? 0 : 1;
  }
}
