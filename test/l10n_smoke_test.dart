import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:droidshell/l10n/l10n.dart';
import 'package:droidshell/l10n/strings_en.dart';

void main() {
  test('defaults to Chinese before any delegate runs', () {
    expect(currentLocale.languageCode, 'zh');
    expect(tr('turn_off_android'), '关闭 Android');
    expect(trf('quit', ['DroidShell']), '退出 DroidShell');
  });

  test('English after an explicit switch', () async {
    const AppLocalizationsDelegate().load(const Locale('en'));
    expect(tr('turn_off_android'), 'Turn Off Android');
    expect(tr('system'), 'System');
  });

  test('an unknown key falls back to itself', () async {
    const AppLocalizationsDelegate().load(const Locale('zh'));
    expect(tr('not_a_real_key'), 'not_a_real_key');
  });

  test('every language covers the same keys', () {
    final english = enStrings.keys.toSet();
    for (final entry in catalogues.entries) {
      expect(entry.value.keys.toSet(), english, reason: entry.key);
    }
  });

  test('back to Chinese', () async {
    const AppLocalizationsDelegate().load(const Locale('zh'));
    expect(tr('turn_off_android'), '关闭 Android');
  });
}
