import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart' hide DocumentSession;

import '../../platform/printing/print_contract.dart';
import '../document_contract.dart';
import '../document_session.dart';
import 'page_range.dart';
import 'print_layout.dart';

enum _PrintRangeMode { all, current, custom }

enum _PrintPhase { editing, submitting, submitted, canceled, failed }

/// Preview and confirmation for one opened document snapshot. The dialog owns
/// [session]'s lease: it releases it when the dialog is disposed, including
/// after cancel, failure and preview-only use. It never opens the original
/// path again.
class PrintPreviewDialog extends StatefulWidget {
  const PrintPreviewDialog({
    super.key,
    required this.service,
    required this.session,
    required this.currentPage,
    required this.colors,
    this.initialScaleMode = PrintScaleMode.fit,
    this.layoutEngine = const PrintLayoutEngine(),
    this.releaseSessionOnClose = true,
  });

  final PrintService service;
  final DocumentSession session;
  final int currentPage;
  final InkColors colors;
  final PrintScaleMode initialScaleMode;
  final PrintLayoutEngine layoutEngine;
  final bool releaseSessionOnClose;

  @override
  State<PrintPreviewDialog> createState() => _PrintPreviewDialogState();
}

class _PrintPreviewDialogState extends State<PrintPreviewDialog> {
  static const previewMaxPixels = 600000;

  final _customController = TextEditingController();

  List<PrinterInfo> _printers = const [];
  String? _printerId;
  PrinterCapabilities? _caps;
  bool _loadingPrinters = true;
  bool _queryingCaps = false;
  String? _deviceError;
  int _capToken = 0;

  bool _landscape = false;
  bool _duplex = false;
  bool _color = false;
  String? _paperId;
  PrintScaleMode _scaleMode = PrintScaleMode.fit;
  int _copies = 1;
  _PrintRangeMode _rangeMode = _PrintRangeMode.all;
  List<int> _selectedPages = const [];
  String? _rangeError;

  int _previewPage = 0;
  bool _previewLoading = false;
  String? _previewError;
  ui.Image? _previewImage;
  PrintPageLayout? _previewLayout;
  PageGeometry? _previewInfo;
  int _previewToken = 0;
  RenderOperation? _previewOperation;
  RenderOperation? _outputOperation;
  bool _previewComplete = false;
  bool get _restricted =>
      widget.session.printPermission == PrintPermission.reducedQuality;
  int get _rasterDpi => _restricted ? restrictedPrintDpi : standardPrintDpi;

  _PrintPhase _phase = _PrintPhase.editing;
  PrintJob? _job;
  StreamSubscription<PrintEvent>? _jobSub;
  bool _cancelRequested = false;
  bool _disposed = false;
  int _acceptedCount = 0;
  int _totalPages = 0;
  String _message = '';
  String? _lastFailure;

  int get _pageCount => widget.session.pageCount;
  bool get _locked => _phase != _PrintPhase.editing;
  bool get _submitting => _phase == _PrintPhase.submitting;

  @override
  void initState() {
    super.initState();
    _scaleMode = widget.initialScaleMode;
    _previewPage = widget.currentPage.clamp(0, math.max(0, _pageCount - 1));
    _updateSelection();
    unawaited(_loadPrinters());
  }

  @override
  void dispose() {
    _disposed = true;
    _previewOperation?.cancel();
    _outputOperation?.cancel();
    _capToken++;
    _previewToken++;
    _jobSub?.cancel();
    _jobSub = null;
    final job = _job;
    _job = null;
    if (job != null) {
      unawaited(job.cancel());
      unawaited(job.dispose());
    }
    _previewImage?.dispose();
    _previewImage = null;
    _customController.dispose();
    if (widget.releaseSessionOnClose) {
      unawaited(widget.session.release());
    }
    super.dispose();
  }

  String _errorText(Object error, [String fallback = '操作失败']) {
    if (error is PrintException) return error.message;
    return fallback;
  }

  void _dropPreview() {
    _previewToken++;
    _previewOperation?.cancel();
    _previewComplete = false;
    _previewImage?.dispose();
    _previewImage = null;
    _previewLayout = null;
    _previewInfo = null;
    _previewLoading = false;
    _previewError = null;
  }

  Future<void> _loadPrinters() async {
    final token = ++_capToken;
    setState(() {
      _loadingPrinters = true;
      _deviceError = null;
      _caps = null;
      _printers = const [];
      _printerId = null;
      _dropPreview();
    });
    try {
      final printers = await widget.service.listPrinters();
      if (!mounted || _disposed || token != _capToken) return;
      if (printers.isEmpty) {
        setState(() {
          _loadingPrinters = false;
          _printers = const [];
          _printerId = null;
        });
        return;
      }
      final selected = printers.firstWhere(
        (printer) => printer.isDefault,
        orElse: () => printers.first,
      );
      setState(() {
        _printers = List.unmodifiable(printers);
        _printerId = selected.id;
        _loadingPrinters = false;
        _paperId = null;
        _landscape = false;
        _duplex = false;
        _color = false;
      });
      await _queryCapabilities(
        paperId: null,
        landscape: false,
        duplex: false,
        color: false,
      );
    } catch (error) {
      if (!mounted || _disposed || token != _capToken) return;
      setState(() {
        _loadingPrinters = false;
        _deviceError = _errorText(error, '无法读取打印机列表');
        _dropPreview();
      });
    }
  }

  Future<void> _queryCapabilities({
    required String? paperId,
    required bool landscape,
    required bool duplex,
    required bool color,
  }) async {
    final printerId = _printerId;
    if (printerId == null) return;
    final token = ++_capToken;
    setState(() {
      _queryingCaps = true;
      _deviceError = null;
      _caps = null;
      _paperId = paperId;
      _landscape = landscape;
      _duplex = duplex;
      _color = color;
      _dropPreview();
    });
    try {
      final caps = await widget.service.queryCapabilities(
        printerId,
        paperId: paperId,
        landscape: landscape,
        duplex: duplex,
        color: color,
      );
      if (!mounted || _disposed || token != _capToken) return;
      setState(() {
        _caps = caps;
        _queryingCaps = false;
        _paperId = caps.paperId;
        _landscape = caps.landscape;
        _duplex = caps.duplex;
        _color = caps.color;
      });
      unawaited(_refreshPreview());
    } catch (error) {
      if (!mounted || _disposed || token != _capToken) return;
      setState(() {
        _queryingCaps = false;
        _caps = null;
        _deviceError = _errorText(error, '无法读取打印机设置');
        _dropPreview();
      });
    }
  }

  void _selectPrinter(String? id) {
    if (id == null || id == _printerId || _locked) return;
    setState(() {
      _printerId = id;
      _paperId = null;
      _landscape = false;
      _duplex = false;
      _color = false;
    });
    unawaited(
      _queryCapabilities(
        paperId: null,
        landscape: false,
        duplex: false,
        color: false,
      ),
    );
  }

  void _requery({String? paperId, bool? landscape, bool? duplex, bool? color}) {
    if (_locked || _printerId == null) return;
    unawaited(
      _queryCapabilities(
        paperId: paperId ?? _paperId,
        landscape: landscape ?? _landscape,
        duplex: duplex ?? _duplex,
        color: color ?? _color,
      ),
    );
  }

  void _updateSelection() {
    switch (_rangeMode) {
      case _PrintRangeMode.all:
        _selectedPages = List.unmodifiable(
          List.generate(_pageCount, (index) => index),
        );
        _rangeError = null;
      case _PrintRangeMode.current:
        final page = widget.currentPage;
        _selectedPages = page >= 0 && page < _pageCount ? [page] : const [];
        _rangeError = _selectedPages.isEmpty ? '当前页不可用' : null;
      case _PrintRangeMode.custom:
        final result = PageRangeParser.parse(
          _customController.text,
          pageCount: _pageCount,
        );
        _selectedPages = result.pages;
        _rangeError = result.error;
    }
    if (_selectedPages.isNotEmpty && !_selectedPages.contains(_previewPage)) {
      _previewPage = _selectedPages.first;
    }
  }

  void _selectRangeMode(_PrintRangeMode mode) {
    if (mode == _rangeMode || _locked) return;
    final oldPage = _previewPage;
    if (mode == _PrintRangeMode.custom &&
        _customController.text.trim().isEmpty) {
      _customController.text = '${widget.currentPage + 1}';
    }
    setState(() {
      _rangeMode = mode;
      _updateSelection();
    });
    if (_previewPage != oldPage) unawaited(_refreshPreview());
  }

  void _onCustomChanged(String value) {
    if (_locked) return;
    final oldPage = _previewPage;
    setState(() {
      _updateSelection();
    });
    if (_previewPage != oldPage) unawaited(_refreshPreview());
  }

  void _setScaleMode(PrintScaleMode mode) {
    if (mode == _scaleMode || _locked) return;
    setState(() {
      _scaleMode = mode;
      final caps = _caps;
      final info = _previewInfo;
      if (caps != null && info != null) {
        final result = widget.layoutEngine.layout(
          capabilities: caps,
          page: info,
          mode: _scaleMode,
          placementIndex: 0,
          documentPage: _previewPage,
          rasterDpi: _rasterDpi,
          checkBudget: false,
        );
        _previewLayout = result.layout;
        _previewError = result.error;
      }
    });
    if (_restricted) unawaited(_refreshPreview());
  }

  void _stepPreview(int delta) {
    if (_locked || _selectedPages.isEmpty) return;
    final index = _selectedPages.indexOf(_previewPage);
    if (index < 0) return;
    final next = (index + delta).clamp(0, _selectedPages.length - 1);
    if (_selectedPages[next] == _previewPage) return;
    setState(() {
      _previewPage = _selectedPages[next];
    });
    unawaited(_refreshPreview());
  }

  Future<void> _refreshPreview() async {
    final caps = _caps;
    if (caps == null || _pageCount <= 0) return;
    final page = _previewPage.clamp(0, _pageCount - 1);
    final token = ++_previewToken;
    _previewOperation?.cancel();
    _previewComplete = false;
    _previewImage?.dispose();
    _previewImage = null;
    if (mounted) {
      setState(() {
        _previewLoading = true;
        _previewError = null;
        _previewLayout = null;
        _previewInfo = null;
      });
    }
    try {
      final info = await widget.session.pageInfo(page);
      if (!mounted || _disposed || token != _previewToken) return;
      final initial = widget.layoutEngine.layout(
        capabilities: caps,
        page: info,
        mode: _scaleMode,
        placementIndex: 0,
        documentPage: page,
        rasterDpi: _rasterDpi,
        checkBudget: false,
      );
      if (!initial.isValid) {
        setState(() {
          _previewLoading = false;
          _previewError = initial.error ?? '无法排版';
          _previewInfo = info;
          _previewLayout = null;
        });
        return;
      }
      final aspect = info.width / info.height;
      var width = math.min(960.0, math.sqrt(previewMaxPixels * aspect));
      if (width < 48) width = 48;
      var widthPx = width.round();
      var heightPx = math.max(1, (info.height * widthPx / info.width).round());
      if (heightPx > 1600) {
        heightPx = 1600;
        widthPx = math.max(1, (info.width * heightPx / info.height).round());
      }
      final placement = initial.layout!.placement;
      final canPrint = widget.session.canPrint;
      // Denied and unknown sessions may only render a VIEW preview. Never
      // ask the engine for PRINT unless the session explicitly allows it.
      final previewPurpose = canPrint
          ? RasterPurpose.print
          : RasterPurpose.view;
      final scale = previewRasterScale(
        page: info,
        placement: placement,
        desiredWidth: widthPx,
        desiredHeight: heightPx,
        purpose: previewPurpose,
        permission: widget.session.printPermission,
      );
      final raster = await _renderPrintPage(
        page,
        RasterRequest(
          scale: scale,
          purpose: previewPurpose,
          maxPixels: previewMaxPixels + 4096,
        ),
        preview: true,
      );
      if (!mounted || _disposed || token != _previewToken) return;
      final image = await _imageFromRaster(raster);
      if (!mounted || _disposed || token != _previewToken) {
        image.dispose();
        return;
      }
      final latest = widget.layoutEngine.layout(
        capabilities: caps,
        page: info,
        mode: _scaleMode,
        placementIndex: 0,
        documentPage: page,
        rasterDpi: _rasterDpi,
        checkBudget: false,
      );
      setState(() {
        _previewImage?.dispose();
        _previewImage = image;
        // A VIEW raster is never evidence that printing is allowed; only a
        // complete PRINT raster from an authorized session can be published.
        _previewComplete =
            canPrint &&
            previewPurpose == RasterPurpose.print &&
            raster.purpose == RasterPurpose.print &&
            raster.isComplete;
        _previewInfo = info;
        _previewLayout = latest.isValid ? latest.layout : null;
        _previewError = latest.error;
        _previewLoading = false;
      });
    } catch (_) {
      if (!mounted || _disposed || token != _previewToken) return;
      setState(() {
        _previewLoading = false;
        _previewError = '无法生成第 ${page + 1} 页预览';
      });
    }
  }

  Future<DocumentRaster> _renderPrintPage(
    int page,
    RasterRequest request, {
    required bool preview,
  }) async {
    final operation = widget.session.beginRender();
    if (preview) {
      _previewOperation = operation;
    } else {
      _outputOperation = operation;
    }
    try {
      return await widget.session.rasterize(
        page,
        request,
        operation: operation,
      );
    } finally {
      if (identical(_previewOperation, operation)) _previewOperation = null;
      if (identical(_outputOperation, operation)) _outputOperation = null;
      operation?.release();
    }
  }

  Future<ui.Image> _imageFromRaster(DocumentRaster raster) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(raster.pixels);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: raster.width,
      height: raster.height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    try {
      final codec = await descriptor.instantiateCodec();
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  }

  void _onJobEvent(PrintEvent event) {
    if (!mounted || _disposed) return;
    if (event.kind == PrintEventKind.failed) {
      _lastFailure = event.message;
    }
  }

  Future<bool> _confirmOverflow(List<int> pages) async {
    final colors = widget.colors;
    final labels = pages.take(8).map((page) => '第 ${page + 1} 页').join('、');
    final list = pages.length > 8 ? '$labels 等 ${pages.length} 页' : labels;
    final proceed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surface,
        title: Text(
          '实际大小会裁切部分页面',
          style: T.ui16.copyWith(
            fontWeight: FontWeight.w600,
            color: colors.text,
          ),
        ),
        content: Text(
          '$list 按实际大小超出可打印区域，超出部分将被裁切。是否继续？',
          style: T.ui13.copyWith(color: colors.text, height: 1.5),
        ),
        actions: [
          TextButton(
            key: const Key('print-overflow-back'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('返回调整'),
          ),
          FilledButton(
            key: const Key('print-overflow-continue'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('仍然打印'),
          ),
        ],
      ),
    );
    return proceed ?? false;
  }

  Future<void> _startPrint() async {
    if (!_canPublish) return;
    final caps = _caps;
    if (caps == null) return;
    final selected = List<int>.of(_selectedPages);
    final scaleMode = _scaleMode;
    final copies = _copies;
    final duplex = caps.duplex;
    final color = caps.color;
    setState(() {
      _phase = _PrintPhase.submitting;
      _cancelRequested = false;
      _acceptedCount = 0;
      _totalPages = 0;
      _message = '正在生成打印计划…';
      _lastFailure = null;
    });

    PrintPlanBuildResult built;
    try {
      built = await buildPrintPlan(
        session: widget.session,
        capabilities: caps,
        documentPages: selected,
        scaleMode: scaleMode,
        copies: copies,
        duplex: duplex,
        color: color,
        engine: widget.layoutEngine,
        rasterDpi: _rasterDpi,
      );
    } catch (_) {
      if (!mounted || _disposed) return;
      _finishFailed('无法生成打印计划');
      return;
    }
    if (!mounted || _disposed) return;
    if (_cancelRequested) {
      setState(() {
        _phase = _PrintPhase.canceled;
        _message = '已取消打印。';
      });
      return;
    }
    if (!built.isValid) {
      _finishFailed(built.error ?? '无法生成打印计划');
      return;
    }
    final plan = built.plan!;
    if (built.overflowPages.isNotEmpty && scaleMode == PrintScaleMode.actual) {
      final proceed = await _confirmOverflow(built.overflowPages);
      if (!mounted || _disposed) return;
      if (!proceed) {
        setState(() {
          _phase = _PrintPhase.editing;
          _message = '';
        });
        return;
      }
    }
    if (_cancelRequested) {
      setState(() {
        _phase = _PrintPhase.canceled;
        _message = '已取消打印。';
      });
      return;
    }

    PrintJob job;
    try {
      job = await widget.service.startJob(plan);
    } catch (error) {
      if (!mounted || _disposed) return;
      _finishFailed(_errorText(error, '无法开始打印'));
      return;
    }
    if (!mounted || _disposed) {
      unawaited(job.dispose());
      return;
    }
    _job = job;
    _jobSub = job.events.listen(_onJobEvent);
    _totalPages = plan.placements.length;
    setState(() {
      _message = '正在准备第 1 / $_totalPages 页…';
    });

    for (var index = 0; index < plan.placements.length; index++) {
      if (_cancelRequested) break;
      final placement = plan.placements[index];
      if (!mounted || _disposed) {
        unawaited(job.dispose());
        return;
      }
      setState(() {
        _message = '正在准备第 ${index + 1} / $_totalPages 页…';
      });
      try {
        final info = await widget.session.pageInfo(placement.documentPage);
        if (!mounted || _disposed || _cancelRequested) break;
        // Real output is always PRINT. `printRasterScale` keeps both bitmap
        // dimensions inside the planned raster box, so a reduced-quality
        // document never exceeds 150 dpi and neither mode exceeds its plan.
        final raster = await _renderPrintPage(
          placement.documentPage,
          RasterRequest(
            scale: printRasterScale(placement, info),
            maxPixels: widget.layoutEngine.maxPagePixels,
            purpose: RasterPurpose.print,
          ),
          preview: false,
        );
        if (!mounted || _disposed || _cancelRequested) break;
        if (raster.purpose != RasterPurpose.print || !raster.isComplete) {
          throw PrintException(
            '第 ${placement.documentPage + 1} 页可能缺少内容，已停止打印。',
          );
        }
        await job.addPage(
          PrintPageData(
            placementIndex: index,
            widthPx: raster.width,
            heightPx: raster.height,
            rgba: raster.pixels,
          ),
        );
        if (!mounted || _disposed) return;
        _acceptedCount = index + 1;
        setState(() {
          _message =
              '已准备第 ${index + 1} / $_totalPages 页'
              '${_cancelRequested ? '，正在取消…' : '…'}';
        });
      } catch (error) {
        if (!mounted || _disposed) return;
        if (_cancelRequested) break;
        _finishFailed(
          _errorText(error, '第 ${placement.documentPage + 1} 页准备失败'),
        );
        return;
      }
    }
    if (!mounted || _disposed) return;
    if (_cancelRequested) {
      try {
        await job.cancel();
      } catch (_) {}
      _finishCanceled();
      return;
    }
    setState(() {
      _message = '正在提交到打印队列…';
    });
    try {
      await job.commit();
      if (!mounted || _disposed) return;
      _acceptedCount = _totalPages;
      _finishSubmitted();
    } catch (error) {
      if (!mounted || _disposed) return;
      _finishFailed(_errorText(error, '提交打印失败'));
    }
  }

  Future<void> _cancelJob() async {
    if (_phase != _PrintPhase.submitting || _cancelRequested) return;
    _outputOperation?.cancel();
    setState(() {
      _cancelRequested = true;
      _message = '正在取消打印…';
    });
    final job = _job;
    if (job != null) {
      try {
        await job.cancel();
      } catch (_) {}
    }
  }

  void _finish(_PrintPhase phase, String message) {
    final job = _job;
    _job = null;
    final subscription = _jobSub;
    _jobSub = null;
    if (subscription != null) unawaited(subscription.cancel());
    if (job != null) unawaited(job.dispose());
    if (!mounted || _disposed) return;
    setState(() {
      _phase = phase;
      _message = message;
    });
  }

  void _finishSubmitted() {
    final copies = _copies;
    _finish(
      _PrintPhase.submitted,
      '已提交到打印队列（$_totalPages 页${copies > 1 ? '，$copies 份' : ''}）。',
    );
  }

  void _finishCanceled() {
    final counts = _totalPages > 0
        ? ' 已提交 $_acceptedCount / $_totalPages 页。'
        : '';
    _finish(_PrintPhase.canceled, '已取消打印。$counts');
  }

  void _finishFailed(String error) {
    final detail = _lastFailure ?? error;
    final counts = _totalPages > 0
        ? ' 已提交 $_acceptedCount / $_totalPages 页。'
        : '';
    _finish(_PrintPhase.failed, '打印失败：$detail$counts');
  }

  void _close() {
    if (_submitting) return;
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    final media = MediaQuery.of(context);
    final width = math.min(1120.0, math.max(320.0, media.size.width - 32));
    final height = math.min(820.0, math.max(380.0, media.size.height - 32));
    return PopScope(
      canPop: !_submitting,
      child: Dialog(
        insetPadding: const EdgeInsets.all(16),
        backgroundColor: colors.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: SizedBox(
          width: width,
          height: height,
          child: Column(
            children: [
              _header(colors),
              Divider(height: 1, color: colors.chromeLine),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final stacked =
                        constraints.maxWidth < 840 ||
                        media.textScaler.scale(1) > 1.35;
                    final preview = _previewPane(colors);
                    final controls = _controls(colors);
                    if (stacked) {
                      return SingleChildScrollView(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(height: 380, child: preview),
                            const SizedBox(height: 12),
                            controls,
                          ],
                        ),
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(flex: 5, child: preview),
                        VerticalDivider(width: 1, color: colors.chromeLine),
                        SizedBox(
                          width: 360,
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(14),
                            child: controls,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              Divider(height: 1, color: colors.chromeLine),
              _footer(colors),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(InkColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 8, 12),
      child: Row(
        children: [
          Icon(Icons.print_outlined, size: 18, color: colors.accent),
          const SizedBox(width: 8),
          Text(
            '打印预览',
            style: T.ui16.copyWith(
              fontWeight: FontWeight.w600,
              color: colors.text,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '使用当前打开的文档版本，不会重新读取原文件。',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: T.ui12.copyWith(color: colors.textSecondary),
            ),
          ),
          if (!_submitting)
            IconButton(
              key: const Key('print-close-icon'),
              tooltip: '关闭',
              icon: const Icon(Icons.close, size: 18),
              color: colors.textSecondary,
              onPressed: _close,
            ),
        ],
      ),
    );
  }

  Widget _previewPane(InkColors colors) {
    return ColoredBox(
      color: colors.canvas,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            Expanded(child: _paperArea(colors)),
            const SizedBox(height: 8),
            _previewNav(colors),
          ],
        ),
      ),
    );
  }

  Widget _paperArea(InkColors colors) {
    if (_loadingPrinters || _queryingCaps) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: colors.accent,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '正在读取打印机设置…',
              style: T.ui12.copyWith(color: colors.textSecondary),
            ),
          ],
        ),
      );
    }
    if (_printers.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _deviceError ?? '没有可用的打印机',
              textAlign: TextAlign.center,
              style: T.ui13.copyWith(color: colors.textSecondary),
            ),
            TextButton(
              key: const Key('print-retry'),
              onPressed: () => unawaited(_loadPrinters()),
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    final caps = _caps;
    if (caps == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _deviceError ?? '无法读取打印机设置',
              textAlign: TextAlign.center,
              style: T.ui13.copyWith(color: colors.textSecondary),
            ),
            TextButton(
              key: const Key('print-retry'),
              onPressed: () {
                unawaited(
                  _queryCapabilities(
                    paperId: _paperId,
                    landscape: _landscape,
                    duplex: _duplex,
                    color: _color,
                  ),
                );
              },
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    final layout = _previewLayout;
    final image = _previewImage;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: AspectRatio(
          aspectRatio: caps.paperWidthMm / caps.paperHeightMm,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.white,
              boxShadow: [
                BoxShadow(
                  color: colors.shadow,
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                CustomPaint(
                  painter: _PrintPaperPainter(
                    image: image,
                    layout: layout,
                    caps: caps,
                    accent: colors.accent,
                  ),
                ),
                if (_previewLoading)
                  Center(
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colors.accent,
                    ),
                  ),
                if (!_previewLoading && _previewError != null)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Text(
                        _previewError!,
                        textAlign: TextAlign.center,
                        style: T.ui12.copyWith(
                          color: colors.textSecondary,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _previewNav(InkColors colors) {
    final count = _pageCount;
    final selectedCount = _selectedPages.length;
    final index = _selectedPages.indexOf(_previewPage);
    final String label;
    if (count <= 0) {
      label = '当前文档没有可打印页面';
    } else if (selectedCount == 0) {
      label = '文档第 ${_previewPage + 1} 页 · 未选择有效页面';
    } else if (index < 0) {
      label = '文档第 ${_previewPage + 1} 页';
    } else {
      label = '文档第 ${_previewPage + 1} 页 · 所选第 ${index + 1} / $selectedCount 页';
    }
    final canPrevious = !_locked && selectedCount > 0 && index > 0;
    final canNext =
        !_locked &&
        selectedCount > 0 &&
        index >= 0 &&
        index < selectedCount - 1;
    return Row(
      children: [
        IconButton(
          key: const Key('print-prev-page'),
          tooltip: '上一页',
          icon: const Icon(Icons.chevron_left, size: 20),
          color: colors.textSecondary,
          onPressed: canPrevious ? () => _stepPreview(-1) : null,
        ),
        Expanded(
          child: Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: T.ui12.copyWith(color: colors.text),
          ),
        ),
        IconButton(
          key: const Key('print-next-page'),
          tooltip: '下一页',
          icon: const Icon(Icons.chevron_right, size: 20),
          color: colors.textSecondary,
          onPressed: canNext ? () => _stepPreview(1) : null,
        ),
      ],
    );
  }

  Widget _controls(InkColors colors) {
    final caps = _caps;
    final editable = !_locked;
    final children = <Widget>[
      _fieldLabel(colors, '打印机'),
      InputDecorator(
        decoration: InputDecoration(
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 4,
          ),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            key: const Key('print-printer'),
            isExpanded: true,
            value: _printers.any((printer) => printer.id == _printerId)
                ? _printerId
                : null,
            hint: const Text('没有可用的打印机'),
            items: [
              for (final printer in _printers)
                DropdownMenuItem(value: printer.id, child: Text(printer.name)),
            ],
            onChanged: editable && !_loadingPrinters && _printers.isNotEmpty
                ? _selectPrinter
                : null,
          ),
        ),
      ),
      if (_deviceError != null && _printers.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            _deviceError!,
            style: T.ui12.copyWith(color: colors.textSecondary),
          ),
        ),
      const SizedBox(height: 12),
      if (caps != null) ...[
        _fieldLabel(colors, '纸张'),
        InputDecorator(
          decoration: InputDecoration(
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 4,
            ),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              key: const Key('print-paper'),
              isExpanded: true,
              value: caps.paperOptions.any((paper) => paper.id == _paperId)
                  ? _paperId
                  : caps.paperId,
              items: [
                for (final paper in caps.paperOptions)
                  DropdownMenuItem(value: paper.id, child: Text(paper.name)),
              ],
              onChanged: editable ? (id) => _requery(paperId: id) : null,
            ),
          ),
        ),
        CheckboxListTile(
          key: const Key('print-landscape'),
          dense: true,
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _landscape,
          title: Text('横向', style: T.ui13.copyWith(color: colors.text)),
          onChanged: editable
              ? (value) => _requery(landscape: value ?? false)
              : null,
        ),
        const SizedBox(height: 8),
        _fieldLabel(colors, '页面'),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            _rangeChip(
              colors,
              key: const Key('print-range-all'),
              label: '全部',
              mode: _PrintRangeMode.all,
              enabled: editable,
            ),
            _rangeChip(
              colors,
              key: const Key('print-range-current'),
              label: '当前页',
              mode: _PrintRangeMode.current,
              enabled: editable,
            ),
            _rangeChip(
              colors,
              key: const Key('print-range-custom'),
              label: '自定义',
              mode: _PrintRangeMode.custom,
              enabled: editable,
            ),
          ],
        ),
        if (_rangeMode == _PrintRangeMode.custom) ...[
          const SizedBox(height: 8),
          TextField(
            key: const Key('print-custom-range'),
            controller: _customController,
            enabled: editable,
            maxLines: 1,
            style: T.ui13.copyWith(color: colors.text),
            decoration: InputDecoration(
              isDense: true,
              hintText: '例如 1, 3-5, 8',
              errorText: _rangeError,
              errorMaxLines: 3,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(6),
              ),
            ),
            onChanged: _onCustomChanged,
          ),
        ],
        const SizedBox(height: 12),
        _fieldLabel(colors, '缩放'),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            _scaleChip(
              colors,
              key: const Key('print-scale-fit'),
              label: '适合',
              mode: PrintScaleMode.fit,
              enabled: editable,
            ),
            _scaleChip(
              colors,
              key: const Key('print-scale-actual'),
              label: '实际大小',
              mode: PrintScaleMode.actual,
              enabled: editable,
            ),
            _scaleChip(
              colors,
              key: const Key('print-scale-shrink'),
              label: '仅缩小',
              mode: PrintScaleMode.shrink,
              enabled: editable,
            ),
          ],
        ),
        const SizedBox(height: 12),
        _fieldLabel(colors, '份数'),
        Row(
          children: [
            IconButton(
              key: const Key('print-copies-decrease'),
              tooltip: '减少份数',
              icon: const Icon(Icons.remove, size: 18),
              color: colors.textSecondary,
              onPressed: editable && _copies > 1
                  ? () => setState(() => _copies--)
                  : null,
            ),
            SizedBox(
              width: 36,
              child: Text(
                '$_copies',
                key: const Key('print-copies-value'),
                textAlign: TextAlign.center,
                style: T.ui14.copyWith(color: colors.text),
              ),
            ),
            IconButton(
              key: const Key('print-copies-increase'),
              tooltip: '增加份数',
              icon: const Icon(Icons.add, size: 18),
              color: colors.textSecondary,
              onPressed: editable && _copies < 99
                  ? () => setState(() => _copies++)
                  : null,
            ),
            if (_copies > 1)
              Text(
                '共 $_copies 份',
                style: T.ui12.copyWith(color: colors.textSecondary),
              ),
          ],
        ),
        if (caps.duplexSupported || caps.colorSupported) ...[
          const SizedBox(height: 4),
          if (caps.duplexSupported)
            CheckboxListTile(
              key: const Key('print-duplex'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _duplex,
              title: Text('双面打印', style: T.ui13.copyWith(color: colors.text)),
              onChanged: editable
                  ? (value) => _requery(duplex: value ?? false)
                  : null,
            ),
          if (caps.colorSupported)
            CheckboxListTile(
              key: const Key('print-color'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _color,
              title: Text('彩色打印', style: T.ui13.copyWith(color: colors.text)),
              onChanged: editable
                  ? (value) => _requery(color: value ?? false)
                  : null,
            ),
        ],
        if (!caps.duplexSupported)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '当前版本未启用双面打印。',
              style: T.ui12.copyWith(color: colors.textSecondary),
            ),
          ),
        if (!caps.colorSupported)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              '当前版本未启用彩色打印。',
              style: T.ui12.copyWith(color: colors.textSecondary),
            ),
          ),
        const SizedBox(height: 8),
        if (!widget.session.canPrint)
          _warning(
            colors,
            widget.session.printPermission == PrintPermission.denied
                ? '此文档禁止打印。你可以继续查看预览。'
                : '当前无法确认此文档的打印权限，已停用真实输出。你可以继续查看预览。',
          )
        else ...[
          Text(
            _restricted ? '文档仅允许低质量打印，最高 150 dpi。' : '打印图像最高 300 dpi，纸张尺寸保持不变。',
            style: T.ui12.copyWith(color: colors.textSecondary),
          ),
          if (_previewImage != null && !_previewComplete)
            _warning(colors, '本页可能缺少内容，无法确认打印完整性。'),
        ],
        if (_previewOverflowWarning) ...[
          const SizedBox(height: 6),
          _warning(
            colors,
            '第 ${_previewPage + 1} 页按实际大小会超出可打印区域'
            '（${_previewLayout!.overflowSides.join('、')}），超出部分将被裁切。'
            '${_selectedPages.length > 1 ? '确认时会核对其余所选页面。' : ''}',
            action: TextButton(
              key: const Key('print-switch-fit'),
              onPressed: editable
                  ? () => _setScaleMode(PrintScaleMode.fit)
                  : null,
              child: const Text('改为适合'),
            ),
          ),
        ],
        if (_previewOverBudgetWarning) ...[
          const SizedBox(height: 6),
          _warning(
            colors,
            '当前页在所选打印机分辨率下超出单页打印内存预算，无法提交真实输出。请降低打印机分辨率或选择其他纸张。',
          ),
        ],
      ],
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  bool get _previewOverflowWarning =>
      _scaleMode == PrintScaleMode.actual &&
      _previewLayout != null &&
      _previewLayout!.overflows;

  bool get _previewOverBudgetWarning {
    final layout = _previewLayout;
    if (layout == null) return false;
    return layout.pixelCount > widget.layoutEngine.maxPagePixels ||
        layout.placement.widthPx > widget.layoutEngine.maxDimension ||
        layout.placement.heightPx > widget.layoutEngine.maxDimension;
  }

  Widget _fieldLabel(InkColors colors, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(
      text,
      style: T.ui12.copyWith(
        color: colors.textSecondary,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  Widget _rangeChip(
    InkColors colors, {
    required Key key,
    required String label,
    required _PrintRangeMode mode,
    required bool enabled,
  }) => ChoiceChip(
    key: key,
    label: Text(label),
    selected: _rangeMode == mode,
    onSelected: enabled ? (_) => _selectRangeMode(mode) : null,
    visualDensity: VisualDensity.compact,
    labelStyle: T.ui13.copyWith(
      color: _rangeMode == mode ? colors.accent : colors.text,
    ),
    selectedColor: colors.accentSoft,
    backgroundColor: colors.chrome,
    side: BorderSide(color: colors.chromeLine),
    showCheckmark: false,
  );

  Widget _scaleChip(
    InkColors colors, {
    required Key key,
    required String label,
    required PrintScaleMode mode,
    required bool enabled,
  }) => ChoiceChip(
    key: key,
    label: Text(label),
    selected: _scaleMode == mode,
    onSelected: enabled ? (_) => _setScaleMode(mode) : null,
    visualDensity: VisualDensity.compact,
    labelStyle: T.ui13.copyWith(
      color: _scaleMode == mode ? colors.accent : colors.text,
    ),
    selectedColor: colors.accentSoft,
    backgroundColor: colors.chrome,
    side: BorderSide(color: colors.chromeLine),
    showCheckmark: false,
  );

  Widget _warning(InkColors colors, String text, {Widget? action}) => Container(
    padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
    decoration: BoxDecoration(
      color: colors.accentSoft,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(text, style: T.ui12.copyWith(color: colors.text, height: 1.45)),
        if (action != null)
          Align(alignment: Alignment.centerLeft, child: action),
      ],
    ),
  );

  Widget _footer(InkColors colors) {
    final buttons = <Widget>[];
    if (_phase == _PrintPhase.editing) {
      buttons.add(
        OutlinedButton(
          key: const Key('print-cancel'),
          onPressed: _close,
          child: const Text('取消'),
        ),
      );
      buttons.add(
        FilledButton(
          key: const Key('print-button'),
          onPressed: _canPublish ? () => unawaited(_startPrint()) : null,
          child: Text(
            _selectedPages.isEmpty ? '打印' : '打印 ${_selectedPages.length} 页',
          ),
        ),
      );
    } else if (_phase == _PrintPhase.submitting) {
      buttons.add(
        OutlinedButton(
          key: const Key('print-cancel-job'),
          onPressed: _cancelRequested ? null : () => unawaited(_cancelJob()),
          child: Text(_cancelRequested ? '正在取消…' : '取消打印'),
        ),
      );
      buttons.add(const FilledButton(onPressed: null, child: Text('正在打印…')));
    } else {
      buttons.add(
        FilledButton(
          key: const Key('print-close'),
          onPressed: _close,
          child: const Text('关闭'),
        ),
      );
    }
    final errorColor = Theme.of(context).colorScheme.error;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_message.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                _message,
                key: const Key('print-status'),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: T.ui12.copyWith(
                  color: _phase == _PrintPhase.failed
                      ? errorColor
                      : colors.textSecondary,
                  height: 1.45,
                ),
              ),
            ),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: buttons,
          ),
        ],
      ),
    );
  }

  bool get _canPublish {
    final caps = _caps;
    return _phase == _PrintPhase.editing &&
        !_queryingCaps &&
        !_loadingPrinters &&
        caps != null &&
        widget.session.canPrint &&
        _previewComplete &&
        !_previewOverBudgetWarning &&
        _previewError == null &&
        _rangeError == null &&
        _selectedPages.isNotEmpty &&
        _pageCount > 0;
  }
}

/// Draws the paper, printable boundary and positioned page. The geometry is
/// shared with output through [PrintPageLayout]; only the raster resolution is
/// lower for the preview.
class _PrintPaperPainter extends CustomPainter {
  _PrintPaperPainter({
    required this.image,
    required this.layout,
    required this.caps,
    required this.accent,
  });

  final ui.Image? image;
  final PrintPageLayout? layout;
  final PrinterCapabilities caps;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final mm = size.width / caps.paperWidthMm;
    final printable = Rect.fromLTWH(
      caps.printableLeftMm * mm,
      caps.printableTopMm * mm,
      caps.printableWidthMm * mm,
      caps.printableHeightMm * mm,
    );
    canvas.save();
    canvas.clipRect(printable);
    final page = layout;
    if (page != null) {
      final pageRect = Rect.fromLTWH(
        page.leftPt / mmToPt * mm,
        page.topPt / mmToPt * mm,
        page.widthPt / mmToPt * mm,
        page.heightPt / mmToPt * mm,
      );
      final current = image;
      if (current != null) {
        canvas.drawImageRect(
          current,
          Rect.fromLTWH(
            0,
            0,
            current.width.toDouble(),
            current.height.toDouble(),
          ),
          pageRect,
          Paint()..filterQuality = FilterQuality.medium,
        );
      } else {
        final placeholder = Paint()..color = const Color(0xFFF4EFE5);
        canvas.drawRect(pageRect, placeholder);
      }
    }
    canvas.restore();

    final border = Paint()
      ..color = accent.withValues(alpha: 0.7)
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;
    _dashedRect(canvas, printable, border);
  }

  void _dashedRect(Canvas canvas, Rect rect, Paint paint) {
    const dash = 4.0;
    const gap = 3.0;
    var x = rect.left;
    while (x < rect.right) {
      final end = math.min(x + dash, rect.right);
      canvas.drawLine(Offset(x, rect.top), Offset(end, rect.top), paint);
      canvas.drawLine(Offset(x, rect.bottom), Offset(end, rect.bottom), paint);
      x += dash + gap;
    }
    var y = rect.top;
    while (y < rect.bottom) {
      final end = math.min(y + dash, rect.bottom);
      canvas.drawLine(Offset(rect.left, y), Offset(rect.left, end), paint);
      canvas.drawLine(Offset(rect.right, y), Offset(rect.right, end), paint);
      y += dash + gap;
    }
  }

  @override
  bool shouldRepaint(covariant _PrintPaperPainter oldDelegate) =>
      oldDelegate.image != image ||
      oldDelegate.layout != layout ||
      oldDelegate.caps != caps ||
      oldDelegate.accent != accent;
}
