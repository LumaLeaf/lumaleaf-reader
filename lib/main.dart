import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:window_manager/window_manager.dart';

import 'platform/printing/print_contract.dart';
import 'reader/launch_arguments.dart';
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

  final launch = LaunchArguments.parse(args);

  runApp(
    ReaderApp(
      initialPaths: launch.paths,
      initialTab: launch.tab,
      initialQuery: launch.query,
      initialDark: launch.dark,
      initialZen: launch.zen,
      initialRotate: launch.rotate,
      initialSingle: launch.single,
      initialPaper: launch.paper,
      initialPage: launch.page,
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
    this.printService,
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
  final PrintService? printService;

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
        printService: printService,
      ),
    );
  }
}
