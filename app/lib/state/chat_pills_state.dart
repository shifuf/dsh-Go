import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

final chatPillsVisibleProvider = NotifierProvider(() => PillVisibility('chat_pills_visible'));
final sessionPillVisibleProvider = NotifierProvider(() => PillVisibility('session_perm_pill_visible'));

class PillVisibility extends Notifier<bool> {
  PillVisibility(this.key);
  final String key;

  @override
  bool build() {
    SharedPreferences.getInstance().then((prefs) {
      if (ref.mounted) state = prefs.getBool(key) ?? true;
    });
    return true;
  }

  Future<void> set(bool value) async {
    state = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(key, value);
  }
}
