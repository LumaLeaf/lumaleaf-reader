import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/reader/document_contract.dart';
import 'package:lumaleaf_reader/reader/document_session.dart';
import 'package:lumaleaf_reader/reader/file_version.dart';
import 'package:lumaleaf_reader/reader/reader_controller.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart' hide DocumentSession;
import 'package:quirewise_pdf/quirewise_pdf.dart' as sdk show DocumentSession;

const _metadata = DocumentMetadata(
  infoState: MetadataInfoState.present,
  title: MetadataField(MetadataFieldState.present, 'Test'),
  author: MetadataField(MetadataFieldState.absent, null),
  subject: MetadataField(MetadataFieldState.absent, null),
  keywords: MetadataField(MetadataFieldState.absent, null),
  creator: MetadataField(MetadataFieldState.absent, null),
  producer: MetadataField(MetadataFieldState.absent, null),
  created: MetadataField(MetadataFieldState.absent, null),
  modified: MetadataField(MetadataFieldState.absent, null),
);

const _security = SecurityInfo(
  encryption: DocumentEncryption.none,
  lockState: DocumentLockState.unlocked,
  printPermission: PrintPermission.allowed,
  session: sdk.DocumentSession.none,
);

const _geometry = PageGeometry(
  index: 0,
  mediaBox: PdfRect(0, 0, 100, 50),
  cropBox: PdfRect(0, 0, 100, 50),
  hasCropBox: false,
  rotation: 0,
  width: 100,
  height: 50,
  userUnit: 1,
);

class _FakeSource implements DocumentSource {
  _FakeSource({required this.pageCount, this.failOpen = false, this.text = ''});

  final int pageCount;
  final bool failOpen;
  String text;
  bool _open = false;
  int closeCalls = 0;
  int rasterCalls = 0;
  int searchCalls = 0;
  final askedPages = <int>[];
  RasterRequest? lastRequest;
  Completer<void>? searchGate;
  Completer<void>? rasterGate;

  @override
  bool get isOpen => _open;

  @override
  Future<DocumentInfo> open(String path, {String? password}) async {
    if (failOpen) {
      throw EngineException(EngineErrorCode.format, 'bad candidate');
    }
    _open = true;
    return DocumentInfo(
      path: path,
      pageCount: pageCount,
      repairCount: 1,
      metadata: _metadata,
      security: _security,
    );
  }

  @override
  Future<ViewerPreferences> viewerPreferences() async =>
      const ViewerPreferences(
        hideToolbar: false,
        hideMenubar: false,
        hideWindowUi: false,
        fitWindow: false,
        displayDocTitle: false,
        direction: 0,
        printScalingNone: false,
      );

  @override
  Future<PageLabels> pageLabels() async => const PageLabels([]);

  @override
  Future<PageGeometry> pageInfo(int page) async {
    askedPages.add(page);
    if (page < 0 || page >= pageCount) {
      throw EngineException(EngineErrorCode.argument, 'page out of range');
    }
    return PageGeometry(
      index: page,
      mediaBox: _geometry.mediaBox,
      cropBox: _geometry.cropBox,
      hasCropBox: false,
      rotation: 0,
      width: _geometry.width,
      height: _geometry.height,
      userUnit: 1,
    );
  }

  @override
  Future<PageContentFlags> pageContentFlags(int page) async {
    if (page < 0 || page >= pageCount) {
      throw EngineException(EngineErrorCode.argument, 'page out of range');
    }
    return const PageContentFlags(
      hasText: true,
      hasVisibleText: true,
      hasSearchableText: true,
      hasTransparency: false,
      unknownReason: 0,
    );
  }

  @override
  Future<DocumentRaster> rasterize(int page, RasterRequest request) async {
    rasterCalls++;
    lastRequest = request;
    final gate = rasterGate;
    if (gate != null) await gate.future;
    final width = (_geometry.width * request.scale).ceil();
    final height = (_geometry.height * request.scale).ceil();
    return DocumentRaster(
      width: width,
      height: height,
      pixels: Uint8List(width * height * 4),
      purpose: request.purpose,
      truncated: false,
      opsApplied: 1,
      opsSkipped: 0,
      coverage: 15,
      annotationsMissingAppearance: 0,
      widgetsMissingAppearance: 0,
      needsAppearances: false,
    );
  }

  @override
  RenderOperation? beginRender() => null;

  @override
  Future<List<OutlineEntry>> outline() async => const [];

  @override
  Future<List<SearchHit>> searchPage(
    int page,
    String query, {
    int maxHits = 300,
  }) async {
    searchCalls++;
    askedPages.add(page);
    final gate = searchGate;
    if (gate != null) await gate.future;
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty ||
        maxHits <= 0 ||
        !text.toLowerCase().contains(needle)) {
      return const [];
    }
    return [
      SearchHit(page: page, snippet: text, rect: const PdfRect(0, 0, 10, 10)),
    ];
  }

  @override
  Future<void> close() async {
    closeCalls++;
    _open = false;
  }
}

class _FakeOperation implements RenderOperation {
  @override
  int get id => 77;

  @override
  ({OperationState state, int status})? get state =>
      (state: OperationState.running, status: QwvStatus.ok);

  @override
  int cancel() => CancelResult.accepted;

  @override
  int release() => ReleaseResult.done;
}

class _FakeVersions implements FileVersionService {
  _FakeVersions(this.result);
  FileProbe result;
  Completer<FileProbe>? pending;
  int probes = 0;

  @override
  Future<FileProbe> probe(String path) {
    probes++;
    final waiting = pending;
    if (waiting != null) return waiting.future;
    return Future.value(result);
  }
}

FileVersion _version(int length) => FileVersion(
  length: length,
  modified: DateTime.utc(2026, 12, 14, 10),
  changed: DateTime.utc(2026, 12, 14, 10),
);

final _v1 = _version(10);
final _v2 = _version(20);

FileProbe _available(FileVersion version) =>
    FileProbe(FileProbeKind.available, version);

class _Harness {
  _Harness(this.dir, List<_FakeSource> sources, {FileVersionService? versions})
    : versions = versions ?? _FakeVersions(_available(_v1)),
      file = File.fromUri(dir.uri.resolve('document.pdf')) {
    file.writeAsStringSync('%PDF placeholder');
    controller = ReaderController(
      sourceFactory: () async {
        final next = sources.removeAt(0);
        created.add(next);
        return next;
      },
      fileVersions: this.versions,
    );
  }

  final Directory dir;
  final File file;
  final FileVersionService versions;
  final created = <_FakeSource>[];
  late final ReaderController controller;

  Future<void> settle() async {
    for (var i = 0; i < 8; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  void dispose() {
    controller.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a session closes once and ignores repeated releases', () async {
    final source = _FakeSource(pageCount: 2);
    final session = await DocumentSession.open(source, 'x', id: 1);
    expect(session.leaseCount, 1);
    session.acquire();
    expect(session.leaseCount, 2);
    await session.release();
    expect(source.closeCalls, 0);
    expect(session.isOpen, isTrue);
    await session.release();
    expect(source.closeCalls, 1);
    expect(session.isOpen, isFalse);
    await session.release();
    await session.release();
    expect(source.closeCalls, 1);
    await session.closed;
    expect(() => session.acquire(), throwsStateError);
    await expectLater(session.pageInfo(0), throwsStateError);
  });

  test('a failed session open closes its source', () async {
    final source = _FakeSource(pageCount: 2, failOpen: true);
    await expectLater(
      DocumentSession.open(source, 'x', id: 2),
      throwsA(isA<EngineException>()),
    );
    expect(source.closeCalls, 1);
    expect(source.isOpen, isFalse);
  });

  test('session attaches an operation id to the outgoing request', () async {
    final source = _FakeSource(pageCount: 1);
    final session = await DocumentSession.open(source, 'x', id: 3);
    addTearDown(session.release);
    const request = RasterRequest(
      purpose: RasterPurpose.print,
      scale: 1,
      region: PdfRect(5, 6, 25, 26),
      allowTruncated: true,
      maxPixels: 1234,
    );
    final raster = await session.rasterize(
      0,
      request,
      operation: _FakeOperation(),
    );
    expect(source.lastRequest?.operationId, 77);
    expect(source.lastRequest?.purpose, RasterPurpose.print);
    expect(source.lastRequest?.region, const PdfRect(5, 6, 25, 26));
    expect(source.lastRequest?.allowTruncated, isTrue);
    expect(source.lastRequest?.maxPixels, 1234);
    expect(request.operationId, 0);
    expect((raster.width, raster.height), (100, 50));
    expect(await session.pageContentFlags(0), isA<PageContentFlags>());
  });

  test('native statuses map to stable Reader errors', () {
    QuirewiseStatusException status(int value) => QuirewiseStatusException(
      operation: 'qwv_test',
      status: value,
      statusName: 'status$value',
    );
    expect(
      mapNativeError(status(QwvStatus.invalidArgument)).code,
      EngineErrorCode.argument,
    );
    expect(
      mapNativeError(status(QwvStatus.resourceLimit)).code,
      EngineErrorCode.limit,
    );
    expect(
      mapNativeError(status(QwvStatus.cancelled)).code,
      EngineErrorCode.canceled,
    );
    expect(
      mapNativeError(status(QwvStatus.security)).code,
      EngineErrorCode.locked,
    );
    expect(
      mapNativeError(status(QwvStatus.abiMismatch)).code,
      EngineErrorCode.incompatibleLibrary,
    );
    expect(
      mapNativeError(status(QwvStatus.structSize)).code,
      EngineErrorCode.incompatibleLibrary,
    );
    expect(
      mapNativeError(status(QwvStatus.format)).code,
      EngineErrorCode.format,
    );
    expect(mapNativeError(status(QwvStatus.io)).code, EngineErrorCode.io);
    expect(
      mapNativeError(status(QwvStatus.unsupported)).code,
      EngineErrorCode.unsupported,
    );
    expect(
      mapNativeError(
        QuirewiseReducedQualityPrintException(
          scale: 4,
          requestedDpi: 288,
          maxDpi: 150,
        ),
      ).code,
      EngineErrorCode.limit,
    );
    expect(
      mapNativeLoadError(QuirewiseLibraryMissingException()).code,
      EngineErrorCode.missingLibrary,
    );
    expect(
      mapNativeLoadError(
        QuirewiseLibraryLoadException(path: 'x', cause: 'bad'),
      ).code,
      EngineErrorCode.loadFailure,
    );
    expect(
      mapNativeLoadError(
        QuirewiseIncompatibleLibraryException(
          path: 'x',
          reportedAbi: 2,
          expectedAbi: 3,
        ),
      ).code,
      EngineErrorCode.incompatibleLibrary,
    );
    expect(
      mapNativeLoadError(QuirewiseLayoutMismatchException('bad')).code,
      EngineErrorCode.incompatibleLibrary,
    );
    expect(
      mapNativeLoadError(
        QuirewiseSymbolMissingException(path: 'x', symbol: 'qwv_raster'),
      ).code,
      EngineErrorCode.incompatibleLibrary,
    );
  });

  test(
    'reloading a candidate that fails keeps the old snapshot readable',
    () async {
      final dir = Directory.systemTemp.createTempSync('lumaleaf-reload-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final versions = _FakeVersions(_available(_v1));
      final first = _FakeSource(pageCount: 3, text: 'old');
      final failed = _FakeSource(pageCount: 1, failOpen: true);
      final harness = _Harness(dir, [first, failed], versions: versions);
      addTearDown(harness.dispose);

      await harness.controller.open(harness.file.path);
      await harness.settle();
      harness.controller.setPage(2);
      final oldId = harness.controller.sessionId;
      expect(harness.controller.pageCount, 3);
      expect(harness.controller.externalState, ExternalFileState.unchanged);

      versions.result = _available(_v2);
      await harness.controller.probeExternalFile(force: true);
      expect(harness.controller.externalState, ExternalFileState.modified);
      expect(harness.controller.externalNoticeVisible, isTrue);
      expect(harness.controller.pageCount, 3);

      expect(await harness.controller.reload(), isFalse);
      expect(harness.controller.reloadFailed, isTrue);
      expect(harness.controller.reloadError, ReaderController.corruptMessage);
      expect(harness.controller.hasDocument, isTrue);
      expect(harness.controller.sessionId, oldId);
      expect(harness.controller.pageCount, 3);
      expect(harness.controller.page, 2);
      expect(first.isOpen, isTrue);
      expect(failed.closeCalls, 1);
      expect(await harness.controller.pageInfo(1), isA<PageGeometry>());
      expect(harness.controller.externalNoticeVisible, isTrue);
    },
  );

  test('a successful reload keeps a print lease on the old snapshot', () async {
    final dir = Directory.systemTemp.createTempSync('lumaleaf-lease-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final first = _FakeSource(pageCount: 5, text: 'old');
    final second = _FakeSource(pageCount: 2, text: 'new');
    final harness = _Harness(dir, [first, second]);
    addTearDown(harness.dispose);

    await harness.controller.open(harness.file.path);
    await harness.settle();
    harness.controller.setPage(4);
    final oldId = harness.controller.sessionId;
    final lease = harness.controller.acquireSession();
    expect(lease, isNotNull);
    expect(lease!.id, oldId);
    expect(lease.leaseCount, 2);

    expect(await harness.controller.reload(), isTrue);
    expect(harness.controller.sessionId, isNot(oldId));
    expect(harness.controller.pageCount, 2);
    expect(harness.controller.page, 1);
    expect(first.closeCalls, 0, reason: 'the print lease keeps A open');
    expect(second.isOpen, isTrue);
    final oldPage = await lease.rasterPage(0, width: 32);
    expect(oldPage.width, 32);
    expect(first.rasterCalls, 1);

    await lease.release();
    expect(first.closeCalls, 1);
    await lease.release();
    await lease.release();
    expect(first.closeCalls, 1);
  });

  test('an old search cannot publish into the new session', () async {
    final dir = Directory.systemTemp.createTempSync('lumaleaf-search-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final first = _FakeSource(pageCount: 2, text: 'needle old');
    final gate = Completer<void>();
    first.searchGate = gate;
    final second = _FakeSource(pageCount: 2, text: 'needle new');
    final harness = _Harness(dir, [first, second]);
    addTearDown(harness.dispose);

    await harness.controller.open(harness.file.path);
    await harness.settle();
    final oldSearch = harness.controller.search('needle');
    await harness.settle();
    expect(first.askedPages, contains(0));
    expect(await harness.controller.reload(), isTrue);
    gate.complete();
    expect(await oldSearch, isEmpty);
    final fresh = await harness.controller.search('needle');
    expect(fresh, isNotEmpty);
    expect(fresh.length, 2);
    expect(fresh.every((hit) => hit.page < 2), isTrue);
  });

  test('an old render cannot populate the new session cache', () async {
    final dir = Directory.systemTemp.createTempSync('lumaleaf-render-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final first = _FakeSource(pageCount: 2, text: 'old');
    final gate = Completer<void>();
    first.rasterGate = gate;
    final second = _FakeSource(pageCount: 2, text: 'new');
    final harness = _Harness(dir, [first, second]);
    addTearDown(harness.dispose);

    await harness.controller.open(harness.file.path);
    await harness.settle();
    final oldImage = harness.controller.imageFor(0, 32);
    for (var i = 0; i < 10 && first.rasterCalls == 0; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(first.rasterCalls, 1);
    expect(await harness.controller.reload(), isTrue);
    gate.complete();
    expect(await oldImage, isNull);
    expect(harness.controller.cachedImage(0, 32), isNull);
    expect(second.rasterCalls, 0);
  });

  test(
    'external changes, keeping a version and missing files are reported',
    () async {
      final dir = Directory.systemTemp.createTempSync('lumaleaf-probe-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final versions = _FakeVersions(_available(_v1));
      final harness = _Harness(dir, [
        _FakeSource(pageCount: 3, text: 'old'),
      ], versions: versions);
      addTearDown(harness.dispose);
      await harness.controller.open(harness.file.path);
      await harness.settle();
      expect(harness.controller.externalState, ExternalFileState.unchanged);
      expect(harness.controller.externalNoticeVisible, isFalse);

      versions.result = _available(_v2);
      await harness.controller.probeExternalFile(force: true);
      expect(harness.controller.externalState, ExternalFileState.modified);
      expect(harness.controller.externalNoticeVisible, isTrue);
      final probesBefore = versions.probes;
      harness.controller.dismissExternalNotice();
      expect(harness.controller.externalNoticeVisible, isFalse);
      await harness.controller.probeExternalFile(force: true);
      expect(harness.controller.externalNoticeVisible, isFalse);
      expect(versions.probes, greaterThan(probesBefore));

      versions.result = _available(_version(30));
      await harness.controller.probeExternalFile(force: true);
      expect(harness.controller.externalNoticeVisible, isTrue);

      versions.result = const FileProbe.missing();
      await harness.controller.probeExternalFile(force: true);
      expect(harness.controller.externalState, ExternalFileState.missing);
      expect(harness.controller.externalNoticeVisible, isTrue);
      harness.controller.dismissExternalNotice();
      await harness.controller.probeExternalFile(force: true);
      expect(harness.controller.externalNoticeVisible, isFalse);

      versions.result = _available(_v1);
      await harness.controller.probeExternalFile(force: true);
      expect(harness.controller.externalState, ExternalFileState.unchanged);
      expect(harness.controller.pageCount, 3);
    },
  );

  test('a slow probe holds no lock and can finish later', () async {
    final dir = Directory.systemTemp.createTempSync('lumaleaf-slow-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final versions = _FakeVersions(_available(_v1));
    final pending = Completer<FileProbe>();
    versions.pending = pending;
    final harness = _Harness(dir, [
      _FakeSource(pageCount: 3, text: 'old'),
    ], versions: versions);
    addTearDown(harness.dispose);
    final controller = harness.controller;
    await controller.open(harness.file.path);
    expect(controller.hasDocument, isTrue);
    expect(controller.pageCount, 3);
    expect(controller.externalState, ExternalFileState.unknown);
    expect(await controller.pageInfo(0), isA<PageGeometry>());
    pending.complete(_available(_v1));
    await harness.settle();
    expect(controller.externalState, ExternalFileState.unchanged);
  });

  test(
    'a missing original fails reload without dropping the snapshot',
    () async {
      final dir = Directory.systemTemp.createTempSync('lumaleaf-moved-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final versions = _FakeVersions(_available(_v1));
      final first = _FakeSource(pageCount: 3, text: 'old');
      final harness = _Harness(dir, [first], versions: versions);
      addTearDown(harness.dispose);
      await harness.controller.open(harness.file.path);
      await harness.settle();
      expect(harness.controller.hasDocument, isTrue);
      harness.file.deleteSync();
      versions.result = const FileProbe.missing();
      await harness.controller.probeExternalFile(force: true);
      expect(harness.controller.externalState, ExternalFileState.missing);
      expect(await harness.controller.reload(), isFalse);
      expect(harness.controller.reloadError, ReaderController.missingMessage);
      expect(harness.controller.hasDocument, isTrue);
      expect(harness.controller.pageCount, 3);
      expect(first.isOpen, isTrue);
      expect(await harness.controller.pageInfo(0), isA<PageGeometry>());
    },
  );
}
