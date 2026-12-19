import 'package:flutter_riverpod/flutter_riverpod.dart';

/// An independent, in-memory value that resets with its provider's lifecycle.
NotifierProvider<SessionValue<T>, T> sessionValueProvider<T>(T initialValue) =>
    NotifierProvider<SessionValue<T>, T>(() => SessionValue(initialValue));

class SessionValue<T>(final T initialValue) extends Notifier<T> {
  @override
  T build() => initialValue;

  void set(T value) => state = value;

  /// False once the provider is disposed, as when its container closes,
  /// after which [set] throws.
  bool get mounted => ref.mounted;

  void reset() => state = initialValue;
}
