/// Strict JSON field readers shared by every model's `fromJson`.
///
/// Every failure is a [FormatException] naming the field, so a corrupt or
/// hand-edited media JSON fails loudly instead of loading half a
/// project. Not exported from the package.
library;

Map<String, Object?> asMap(Object? value, String field) {
  if (value is Map) {
    return value.map((k, v) => MapEntry(k.toString(), v));
  }
  throw FormatException('Field "$field" must be an object, got: $value');
}

List<Object?> asList(Object? value, String field) {
  if (value is List) return value.cast<Object?>();
  throw FormatException('Field "$field" must be a list, got: $value');
}

String asString(Object? value, String field) {
  if (value is String) return value;
  throw FormatException('Field "$field" must be a string, got: $value');
}

String? asNullableString(Object? value, String field) =>
    value == null ? null : asString(value, field);

bool asBool(Object? value, String field, {bool? fallback}) {
  if (value is bool) return value;
  if (value == null && fallback != null) return fallback;
  throw FormatException('Field "$field" must be a bool, got: $value');
}

int asInt(Object? value, String field, {int? fallback}) {
  if (value is int) return value;
  if (value is double && value == value.roundToDouble()) {
    return value.toInt();
  }
  if (value == null && fallback != null) return fallback;
  throw FormatException('Field "$field" must be an integer, got: $value');
}

int? asNullableInt(Object? value, String field) =>
    value == null ? null : asInt(value, field);

double asDouble(Object? value, String field, {double? fallback}) {
  if (value is num) return value.toDouble();
  if (value == null && fallback != null) return fallback;
  throw FormatException('Field "$field" must be a number, got: $value');
}

/// Durations are stored as integer microseconds in media JSON.
Duration asDuration(Object? value, String field) =>
    Duration(microseconds: asInt(value, field));

Duration? asNullableDuration(Object? value, String field) =>
    value == null ? null : asDuration(value, field);

DateTime asDateTime(Object? value, String field) {
  final text = asString(value, field);
  final parsed = DateTime.tryParse(text);
  if (parsed == null) {
    throw FormatException('Field "$field" is not an ISO-8601 date: $text');
  }
  return parsed.toUtc();
}

/// Resolves an enum by its `name`, failing with the allowed values listed.
T asEnum<T extends Enum>(List<T> values, Object? value, String field) {
  final name = asString(value, field);
  for (final candidate in values) {
    if (candidate.name == name) return candidate;
  }
  throw FormatException(
    'Field "$field" has unknown value "$name"; '
    'expected one of: ${values.map((v) => v.name).join(', ')}',
  );
}

double? asNullableDouble(Object? value, String field) =>
    value == null ? null : asDouble(value, field);

DateTime? asNullableDateTime(Object? value, String field) =>
    value == null ? null : asDateTime(value, field);
