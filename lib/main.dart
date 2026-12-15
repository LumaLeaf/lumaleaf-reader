import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import 'platform/printing/print_contract.dart';
import 'platform/printing/windows_print_service.dart';
import 'platform/windows_open_queue.dart';
import 'reader/launch_arguments.dart';
import 'reader/file_operations.dart';
import 'reader/reader_screen.dart';
import 'reader/window_geometry.dart';

Future<WindowPlan> _windowPlan() async {
  const defaultSize = Size(1280, 820);
  const minimumSize = Size(900, 600);
  WindowGeometry? saved;
  Rect? primaryArea;
  final areas = <Rect>[];
  try {
    saved = await WindowGeometryStore.load();
    final primary = await screenRetriever.getPrimaryDisplay();
    primaryArea = _visibleDisplayArea(primary);
    if (primaryArea != null) {
      for (final display in await screenRetriever.getAllDisplays()) {
        final area = _visibleDisplayArea(display);
        if (area != null) areas.add(area);
      }
    }
  } catch (_) {
    // Missing window plugins in a test or a managed desktop fall back to the
    // original centered default window.
  }
  if (primaryArea == null) {
    return WindowPlan(
      bounds: const Rect.fromLTWH(0, 0, 1280, 820),
      maximized: false,
      center: true,
      minimumSize: minimumSize,
    );
  }
  return planWindowStart(
    saved: saved,
    displayAreas: areas,
    primaryArea: primaryArea,
    defaultSize: defaultSize,
    minimumSize: minimumSize,
  );
}

Rect? _visibleDisplayArea(Display display) {
  final size = display.visibleSize ?? display.size;
  if (size.width <= 0 || size.height <= 0) return null;
  final position = display.visiblePosition ?? Offset.zero;
  return Rect.fromLTWH(position.dx, position.dy, size.width, size.height);
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    await windowManager.ensureInitialized();
    final plan = await _windowPlan();
    final options = WindowOptions(
      size: plan.bounds.size,
      minimumSize: plan.minimumSize,
      center: plan.center,
      titleBarStyle: TitleBarStyle.hidden,
    );
    await windowManager.waitUntilReadyToShow(options, () async {
      if (!plan.center) {
        try {
          await windowManager.setBounds(plan.bounds);
        } catch (_) {}
      }
      await windowManager.show();
      if (plan.maximized) {
        try {
          await windowManager.maximize();
        } catch (_) {}
      }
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
      printService: Platform.isWindows ? WindowsPrintService() : null,
      windowOpenQueue: Platform.isWindows ? WindowsOpenQueueService() : null,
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
    this.windowOpenQueue,
    this.fileService = const LocalDocumentFileService(),
    this.pickPdfFile,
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
  final WindowOpenQueueService? windowOpenQueue;
  final DocumentFileService fileService;
  final Future<String?> Function()? pickPdfFile;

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
        windowOpenQueue: windowOpenQueue,
        fileService: fileService,
        pickPdfFile: pickPdfFile,
      ),
    );
  }
}
