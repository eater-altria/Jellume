import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'catalog.dart';

/// UI languages use stable identifiers independent of translated labels.
const _languages = {
  'zh-Hans': (
    '简体中文',
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
  ),
  'zh-Hant': (
    '繁體中文',
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
  ),
  'ja': ('日本語', Locale('ja')),
  'en': ('English', Locale('en')),
};
final appLanguageValues = List.unmodifiable(['system', ..._languages.keys])
    .cast<String>();
final appLanguageNames = ['跟随系统', ..._languages.values.map((v) => v.$1)];
final appSupportedLocales = List<Locale>.unmodifiable(
  _languages.values.map((v) => v.$2),
);
Locale? appLocale(String preference) => _languages[preference]?.$2;

/// Explicit scripts take priority; region-only Chinese uses traditional in
/// Taiwan, Hong Kong and Macao. Try each system preference before English.
Locale resolveAppLocale(List<Locale>? preferred, Iterable<Locale> supported) {
  for (final locale in preferred ?? const <Locale>[]) {
    switch (locale.languageCode.toLowerCase()) {
      case 'en':
        return const Locale('en');
      case 'ja':
        return const Locale('ja');
      case 'zh':
        final script = locale.scriptCode?.toLowerCase();
        final traditional =
            script == 'hant' ||
            (script != 'hans' &&
                ['TW', 'HK', 'MO'].contains(locale.countryCode?.toUpperCase()));
        return _languages[traditional ? 'zh-Hant' : 'zh-Hans']!.$2;
    }
  }
  return const Locale('en');
}

class AppMessage {
  final String key;
  final List<Object?> arguments;
  const AppMessage(this.key, [this.arguments = const []]);
  String resolve(AppStrings strings) => strings.text(key, arguments);
}

class AppStrings {
  final Locale locale;
  const AppStrings(this.locale);
  static const delegate = _AppStringsDelegate();
  // Standalone widgets/core callers retain their original source language.
  // The application always installs the delegate and resolves a supported locale.
  static const source = AppStrings(
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
  );
  static AppStrings of(BuildContext context) =>
      Localizations.of<AppStrings>(context, AppStrings) ?? source;

  static final _placeholder = RegExp(r'\{(\d+)\}');

  String text(String key, [List<Object?> arguments = const []]) {
    final column = switch (locale.languageCode) {
      'zh' =>
        resolveAppLocale([locale], appSupportedLocales).scriptCode == 'Hant'
            ? 1
            : -1,
      'ja' => 2,
      _ => 0,
    };
    final translations = messageCatalog[key];
    final template = column < 0 || translations == null
        ? key
        : translations[column];
    // One pass prevents braces or placeholder-like text in user/server values
    // from being interpreted as another message substitution.
    if (arguments.isEmpty) return template;
    return template.replaceAllMapped(_placeholder, (match) {
      final index = int.parse(match[1]!);
      return index < arguments.length ? '${arguments[index]}' : match[0]!;
    });
  }
}

class _AppStringsDelegate extends LocalizationsDelegate<AppStrings> {
  const _AppStringsDelegate();
  @override
  bool isSupported(Locale locale) =>
      ['en', 'zh', 'ja'].contains(locale.languageCode);
  @override
  Future<AppStrings> load(Locale locale) =>
      SynchronousFuture(AppStrings(locale));
  @override
  bool shouldReload(_AppStringsDelegate old) => false;
}

extension AppTranslations on BuildContext {
  AppStrings get strings => AppStrings.of(this);
  String tr(String key, [List<Object?> arguments = const []]) =>
      strings.text(key, arguments);
}
