// 国际化。
//
// 代码里只传符号化的 key（例如 `turn_off_android`），由各语言的词表把它映射成
// 实际文案（strings_en.dart、strings_zh.dart）。新增一种语言 = 加一份 map，
// 调用点一行都不用改。
//
// 两个入口：组件从 context 拿到 `t` 函数（同时订阅语言变化）；
// core 层（busy / notice 文案、托盘菜单）用全局 `tr`/`trf`，
// 它们读取 delegate 最近一次装载的词表。

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'package:droidshell/l10n/strings_en.dart';
import 'package:droidshell/l10n/strings_zh.dart';

const List<Locale> supportedLocales = <Locale>[Locale('en'), Locale('zh')];

/// 每种语言一份 map。新增语言的做法：加 strings_xx.dart、加进这里，
/// 再把它的 locale 加到 [supportedLocales]。
const Map<String, Map<String, String>> catalogues = <String, Map<String, String>>{
  'en': enStrings,
  'zh': zhStrings,
};

Map<String, String> _catalog = zhStrings;
Locale _locale = const Locale('zh');

/// 语言切换后回调，用来重建组件树之外的文本（托盘菜单）。
VoidCallback? onLocaleChanged;

/// 当前运行的语言。
Locale get currentLocale => _locale;

/// 按 key 查文案：先当前语言，再英文，最后退回 key 本身
/// （漏翻的条目会直接显示成 key，一眼就能发现）。
String tr(String key) => _catalog[key] ?? enStrings[key] ?? key;

/// 查文案并填充占位符：`%@` 按顺序，`%1$@`、`%2$@` 按序号。
String trf(String key, List<Object> arguments) {
  final text = tr(key);
  var next = 0;
  return text.replaceAllMapped(RegExp(r'%(\d+)\$[@ds]|%[@ds]'), (match) {
    final position = match.group(1);
    final int index;
    if (position == null) {
      index = next++;
    } else {
      index = int.parse(position) - 1;
    }
    if (index < 0 || index >= arguments.length) return match.group(0)!;
    return '${arguments[index]}';
  });
}

/// 组件树里拿到的实例，调用即查表。
class AppLocalizations {
  const AppLocalizations(this.locale);

  final Locale locale;

  String call(String key) => tr(key);

  String format(String key, List<Object> arguments) => trf(key, arguments);

  static AppLocalizations of(BuildContext context) =>
      Localizations.of<AppLocalizations>(context, AppLocalizations) ?? const AppLocalizations(Locale('en'));
}

class AppLocalizationsDelegate extends LocalizationsDelegate<AppLocalizations> {
  const AppLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => supportedLocales.any((entry) => entry.languageCode == locale.languageCode);

  @override
  Future<AppLocalizations> load(Locale locale) {
    // delegate 装载时顺带把全局词表切过去，这样 tr() 立刻能用新语言。
    _locale = locale;
    _catalog = catalogues[locale.languageCode] ?? enStrings;
    onLocaleChanged?.call();
    return SynchronousFuture<AppLocalizations>(AppLocalizations(locale));
  }

  @override
  bool shouldReload(AppLocalizationsDelegate old) => false;
}
