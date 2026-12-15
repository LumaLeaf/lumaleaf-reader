import 'package:flutter/services.dart';

import 'print_contract.dart';

/// Native Windows printer enumeration and confirmed printable geometry.
///
/// Real output stays disabled until the SDK can establish print permissions;
/// [startJob] is deliberately refused rather than risking unverified output.
class WindowsPrintService implements PrintService {
  WindowsPrintService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName);

  static const channelName = 'lumaleaf/windows_printing';
  final MethodChannel _channel;

  @override
  Future<List<PrinterInfo>> listPrinters() async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('listPrinters');
      if (raw is! List) {
        throw const PrintException('打印机列表格式无效。');
      }
      final printers = <PrinterInfo>[];
      for (final item in raw) {
        if (item is! Map) continue;
        final id = item['id'];
        final name = item['name'];
        if (id is! String || name is! String || id.isEmpty) continue;
        printers.add(
          PrinterInfo(
            id: id,
            name: name,
            isDefault: item['isDefault'] == true,
            isSimulated: false,
          ),
        );
      }
      return printers;
    } on PrintException {
      rethrow;
    } on PlatformException {
      throw const PrintException('无法读取打印机列表。');
    } on MissingPluginException {
      throw const PrintException('无法读取打印机列表。');
    }
  }

  @override
  Future<PrinterCapabilities> queryCapabilities(
    String printerId, {
    String? paperId,
    bool landscape = false,
    bool duplex = false,
    bool color = false,
  }) async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('queryCapabilities', {
        'printerId': printerId,
        'paperId': paperId,
        'landscape': landscape,
        'duplex': duplex,
        'color': color,
      });
      if (raw is! Map) {
        throw const PrintException('打印机设置格式无效。');
      }
      return _decodeCapabilities(raw, printerId);
    } on PrintException {
      rethrow;
    } on PlatformException {
      throw const PrintException('无法读取打印机设置。');
    } on MissingPluginException {
      throw const PrintException('无法读取打印机设置。');
    }
  }

  @override
  Future<PrintJob> startJob(PrintPlan plan) async {
    throw const PrintException('当前无法确认此文档的打印权限，已停用真实输出。');
  }

  PrinterCapabilities _decodeCapabilities(
    Map<dynamic, dynamic> map,
    String requestedId,
  ) {
    final id = map['printerId'];
    final name = map['printerName'];
    final version = map['configurationVersion'];
    final paperId = map['paperId'];
    final paperName = map['paperName'];
    if (id is! String ||
        name is! String ||
        version is! String ||
        paperId is! String ||
        paperName is! String) {
      throw const PrintException('打印机设置格式无效。');
    }
    final paperOptions = <PaperOption>[];
    final rawPapers = map['paperOptions'];
    if (rawPapers is List) {
      for (final item in rawPapers) {
        if (item is! Map) continue;
        final optionId = item['id'];
        final optionName = item['name'];
        if (optionId is! String || optionName is! String) continue;
        paperOptions.add(
          PaperOption(
            id: optionId,
            name: optionName,
            widthMm: _number(item['widthMm']),
            heightMm: _number(item['heightMm']),
            isDefault: item['isDefault'] == true,
          ),
        );
      }
    }
    return PrinterCapabilities(
      printerId: id.isEmpty ? requestedId : id,
      printerName: name,
      configurationVersion: version,
      paperId: paperId,
      paperName: paperName,
      paperWidthMm: _number(map['paperWidthMm']),
      paperHeightMm: _number(map['paperHeightMm']),
      printableLeftMm: _number(map['printableLeftMm']),
      printableTopMm: _number(map['printableTopMm']),
      printableWidthMm: _number(map['printableWidthMm']),
      printableHeightMm: _number(map['printableHeightMm']),
      dpiX: _number(map['dpiX']),
      dpiY: _number(map['dpiY']),
      landscape: map['landscape'] == true,
      paperOptions: List.unmodifiable(paperOptions),
      duplexSupported: map['duplexSupported'] == true,
      colorSupported: map['colorSupported'] == true,
      duplex: map['duplex'] == true,
      color: map['color'] == true,
      printPermissionKnown: map['printPermissionKnown'] == true,
    );
  }

  double _number(dynamic value) {
    if (value is num) return value.toDouble();
    throw const PrintException('打印机设置格式无效。');
  }
}
