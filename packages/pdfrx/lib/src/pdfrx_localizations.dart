import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Text supplied by the pdfrx viewer, with English defaults.
///
/// Extend this class to translate individual messages. For example:
///
/// ```dart
/// class GermanPdfStrings extends PdfrxLocalizations {
///   const GermanPdfStrings();
///
///   @override
///   String pageLabel(int pageNumber) => 'Seite $pageNumber';
/// }
/// ```
///
/// Add the following entry to the app's `localizationsDelegates` and include
/// German in its `supportedLocales`:
///
/// ```dart
/// PdfrxLocalizations.delegate((locale) => switch (locale.languageCode) {
///   'de' => const GermanPdfStrings(),
///   _ => const PdfrxLocalizations(),
/// })
/// ```
class PdfrxLocalizations {
  /// Creates the default English messages.
  const PdfrxLocalizations();

  /// Returns the nearest translations, or the English defaults if none were registered.
  static PdfrxLocalizations of(BuildContext context) =>
      Localizations.of<PdfrxLocalizations>(context, PdfrxLocalizations) ?? const PdfrxLocalizations();

  /// Creates a delegate that selects messages for the app's resolved locale.
  static LocalizationsDelegate<PdfrxLocalizations> delegate(PdfrxLocalizations Function(Locale locale) resolve) =>
      _PdfrxLocalizationsDelegate(resolve);

  /// The screen reader label for a page, given its one-based [pageNumber].
  String pageLabel(int pageNumber) => 'Page $pageNumber';
}

class _PdfrxLocalizationsDelegate extends LocalizationsDelegate<PdfrxLocalizations> {
  const _PdfrxLocalizationsDelegate(this.resolve);

  final PdfrxLocalizations Function(Locale locale) resolve;

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<PdfrxLocalizations> load(Locale locale) => SynchronousFuture(resolve(locale));

  @override
  bool shouldReload(_PdfrxLocalizationsDelegate old) => old.resolve != resolve;
}
