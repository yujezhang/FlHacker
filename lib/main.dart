import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'reader.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  runApp(HackerApp(prefs: prefs));
}

class HackerApp extends StatefulWidget {
  const HackerApp({super.key, required this.prefs});
  final SharedPreferences prefs;
  @override
  State<HackerApp> createState() => _HackerAppState();
}

class _HackerAppState extends State<HackerApp> {
  p.ThemeMode mode = p.ThemeMode.system;

  @override
  void initState() {
    super.initState();
    mode = p.ThemeMode.values.firstWhere(
      (m) => m.name == widget.prefs.getString('theme'),
      orElse: () => p.ThemeMode.system,
    );
  }

  void changeMode(p.ThemeMode value) {
    setState(() => mode = value);
    unawaited(widget.prefs.setString('theme', value.name));
  }

  @override
  Widget build(BuildContext context) => p.PrismApp(
    title: 'FlHacker',
    themeMode: mode,
    theme: p.ThemeData(
      colorScheme: p.ColorScheme.fromSeed(
        seedColor: const Color(0xFFFF6600),
        brightness: Brightness.light,
        style: p.ColorStyle.soft,
      ),
    ),
    darkTheme: p.ThemeData(
      colorScheme: p.ColorScheme.fromSeed(
        seedColor: const Color(0xFFFF6600),
        brightness: Brightness.dark,
        style: p.ColorStyle.soft,
      ),
    ),
    localizationsDelegates: const [LabelsDelegate()],
    supportedLocales: const [Locale('en'), Locale('zh')],
    builder: (context, child) {
      final size = MediaQuery.sizeOf(context);
      return p.ViewScope(size: size, isMobile: size.width < 600, child: child!);
    },
    home: Reader(
      prefs: widget.prefs,
      themeMode: mode,
      onModeChanged: changeMode,
    ),
  );
}

class Labels extends p.UiLocalizations {
  @override String get back => 'Back';
  @override String get cancel => 'Cancel';
  @override String get clearSearch => 'Clear search';
  @override String get close => 'Close';
  @override String get copy => 'Copy';
  @override String get cut => 'Cut';
  @override String get dialog => 'Dialog';
  @override String get hidePassword => 'Hide password';
  @override String get more => 'More';
  @override String get noSearchResults => 'No results';
  @override String get paste => 'Paste';
  @override String get reset => 'Reset';
  @override String get select => 'Select';
  @override String get search => 'Search';
  @override String get selectAll => 'Select all';
  @override String get showLess => 'Show less';
  @override String get showMore => 'Show more';
  @override String get showPassword => 'Show password';
  @override String get sort => 'Sort';
  @override String get submit => 'Submit';
}
class LabelsDelegate extends LocalizationsDelegate<p.UiLocalizations> {
  const LabelsDelegate();
  @override bool isSupported(Locale locale) => true;
  @override Future<p.UiLocalizations> load(Locale locale) =>
      SynchronousFuture<p.UiLocalizations>(Labels());
  @override bool shouldReload(LabelsDelegate old) => false;
}
