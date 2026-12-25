/// Minimal offline test harness (no package:test dependency).
///
/// Mirrors test/expect naming so suites port mechanically when
/// package:test is available in CI. Every assertion is counted;
/// failures are collected with the test name and reported at the end.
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
      _fail(
        'expected <$expected> but got <$actual>'
        '${reason == null ? '' : ' ($reason)'}',
      );
    }
  }

  void expectNotEq(Object? actual, Object? unexpected, [String? reason]) {
    _assertions++;
    if (actual == unexpected) {
      _fail(
        'expected value != <$unexpected>'
        '${reason == null ? '' : ' ($reason)'}',
      );
    }
  }

  void expectTrue(bool value, [String? reason]) {
    _assertions++;
    if (!value) _fail('expected true${reason == null ? '' : ' ($reason)'}');
  }

  void expectFalse(bool value, [String? reason]) {
    _assertions++;
    if (value) _fail('expected false${reason == null ? '' : ' ($reason)'}');
  }

  void expectClose(
    double actual,
    double expected, [
    double epsilon = 1e-9,
    String? reason,
  ]) {
    _assertions++;
    if ((actual - expected).abs() > epsilon) {
      _fail(
        'expected <$expected> +/- $epsilon but got <$actual>'
        '${reason == null ? '' : ' ($reason)'}',
      );
    }
  }

  void expectListEq<T>(List<T> actual, List<T> expected, [String? reason]) {
    _assertions++;
    if (actual.length != expected.length) {
      _fail(
        'expected list $expected but got $actual'
        '${reason == null ? '' : ' ($reason)'}',
      );
    }
    for (var i = 0; i < actual.length; i++) {
      if (actual[i] != expected[i]) {
        _fail('list differs at $i: expected $expected but got $actual');
      }
    }
  }

  /// Asserts [body] throws a [T] (optionally with [messageContains]
  /// in its string form).
  void expectThrows<T>(void Function() body, [String? messageContains]) {
    _assertions++;
    try {
      body();
    } catch (error) {
      if (error is! T) {
        _fail('expected $T but got ${error.runtimeType}: $error');
      }
      if (messageContains != null &&
          !error.toString().contains(messageContains)) {
        _fail('error "$error" does not contain "$messageContains"');
      }
      return;
    }
    _fail('expected $T but nothing was thrown');
  }

  /// Prints the exact tally; returns process exit code.
  int report() {
    for (final failure in _failures) {
      print(failure);
    }
    print('');
    print(
      'Tests:      ${_passed + _failed} '
      '($_passed passed, $_failed failed)',
    );
    print('Assertions: $_assertions');
    print(_failed == 0 ? 'RESULT: PASS' : 'RESULT: FAIL');
    return _failed == 0 ? 0 : 1;
  }
}

/// Shorthand duration in seconds (fractional allowed).
Duration sec(double seconds) =>
    Duration(microseconds: (seconds * 1000000).round());

/// Shorthand duration in milliseconds.
Duration ms(int milliseconds) => Duration(milliseconds: milliseconds);
