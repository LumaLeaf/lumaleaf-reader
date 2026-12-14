import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:window_manager/window_manager.dart';

import 'reader/reader_screen.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    await windowManager.ensureInitialized();
    const options = WindowOptions(
      size: Size(1280, 820),
      minimumSize: Size(900, 600),
      center: true,
      titleBarStyle: TitleBarStyle.hidden,
    );
    await windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.show();
      await windowManager.focus();
    });
  }

  final paths = <String>[];
  int? tab;
  String? query;
  var dark = false;
  var rotate = false;
  var single = false;
  var paper = false;
  var page = 0;
  var zen = false;
  for (final arg in args) {
    if (arg.startsWith('--tab=')) {
      tab = int.tryParse(arg.substring('--tab='.length));
    } else if (arg.startsWith('--search=')) {
      query = arg.substring('--search='.length);
    } else if (arg == '--paper') {
      paper = true;
    } else if (arg == '--single') {
      single = true;
    } else if (arg == '--rotate') {
      rotate = true;
    } else if (arg.startsWith('--page=')) {
      page = int.tryParse(arg.substring('--page='.length)) ?? 0;
    } else if (arg == '--dark') {
      dark = true;
    } else if (arg == '--zen') {
      zen = true;
    } else if (File(arg).existsSync()) {
      paths.add(arg);
    }
  }

  runApp(
    ReaderApp(
      initialPaths: paths,
      initialTab: tab,
      initialQuery: query,
      initialDark: dark,
      initialZen: zen,
      initialRotate: rotate,
      initialSingle: single,
      initialPaper: paper,
      initialPage: page,
    ),
  );
}

class ReaderApp extends StatelessWidget {
  const ReaderApp({
    super.key,
    this.initialPaths = const [],
    this.initialTab,
    this.initialQuery,
    this.initialDark = false,
    this.initialZen = false,
    this.initialRotate = false,
    this.initialSingle = false,
    this.initialPaper = false,
    this.initialPage = 0,
  });

  final List<String> initialPaths;
  final int? initialTab;
  final String? initialQuery;
  final bool initialDark;
  final bool initialZen;
  final bool initialRotate;
  final bool initialSingle;
  final bool initialPaper;
  final int initialPage;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'LumaLeaf Reader',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'Segoe UI',
        fontFamilyFallback: const ['Deng'],
        scaffoldBackgroundColor: InkColors.light.canvas,
      ),
      home: ReaderScreen(
        initialPaths: initialPaths,
        initialTab: initialTab,
        initialQuery: initialQuery,
        initialDark: initialDark,
        initialZen: initialZen,
        initialRotate: initialRotate,
        initialSingle: initialSingle,
        initialPaper: initialPaper,
        initialPage: initialPage,
      ),
    );
  }
}
