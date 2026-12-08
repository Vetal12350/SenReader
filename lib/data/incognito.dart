import 'package:flutter/foundation.dart';

/// «Режим инкогнито»: reading writes no history, position or automatic read
/// markers. Session-only on purpose: a switch forgotten across restarts would
/// silently stop saving progress for days. Explicit eye toggles still work.
class Incognito {
  Incognito._();
  static final ValueNotifier<bool> enabled = ValueNotifier<bool>(false);
  static bool get on => enabled.value;
}
