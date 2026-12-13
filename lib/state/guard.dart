/// Role check used by every write path (not only by the UI that hides buttons).
/// Bound once by AppState; admin always passes, an empty list means "admin only".
class Guard {
  static bool Function(List<String> roles)? _can;
  static String Function()? _username;

  static void bind({
    required bool Function(List<String> roles) can,
    required String Function() username,
  }) {
    _can = can;
    _username = username;
  }

  /// Throws StateError('forbidden') when the signed-in user may not do this.
  static void require(List<String> roles) {
    final c = _can;
    if (c == null || !c(roles)) throw StateError('forbidden');
  }

  static bool get isAdmin => _can?.call(const <String>[]) ?? false;
  static String get username => _username?.call() ?? '';
}
