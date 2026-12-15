import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumaleaf_reader/platform/printing/print_contract.dart';
import 'package:lumaleaf_reader/reader/printing/simulated_print_service.dart';

PrintPlan _plan(
  PrinterCapabilities caps, {
  List<int> pages = const [0, 1],
  int copies = 1,
  bool duplex = false,
  bool color = false,
}) => PrintPlan(
  printerId: caps.printerId,
  configurationVersion: caps.configurationVersion,
  placements: [
    for (var index = 0; index < pages.length; index++)
      PrintPagePlacement(
        placementIndex: index,
        documentPage: pages[index],
        xPx: 0,
        yPx: 0,
        widthPx: 10,
        heightPx: 20,
      ),
  ],
  copies: copies,
  duplex: duplex,
  color: color,
  scaleMode: PrintScaleMode.fit,
);

PrintPageData _page(int index, {int width = 10, int height = 20}) =>
    PrintPageData(
      placementIndex: index,
      widthPx: width,
      heightPx: height,
      rgba: Uint8List(width * height * 4),
    );

Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'simulated devices expose paper, orientation and option capabilities',
    () async {
      final service = SimulatedPrintService();
      final printers = await service.listPrinters();
      expect(printers, hasLength(1));
      expect(printers.single.name, '合成打印机 A');
      expect(printers.single.isDefault, isTrue);
      expect(printers.single.isSimulated, isTrue);

      final portrait = await service.queryCapabilities(printers.single.id);
      expect(portrait.paperWidthMm, 210);
      expect(portrait.paperHeightMm, 297);
      expect(portrait.printableWidthMm, 200);
      expect(portrait.printableHeightMm, 287);
      expect(portrait.dpiX, 300);
      expect(portrait.duplexSupported, isTrue);
      expect(portrait.colorSupported, isTrue);
      expect(portrait.printPermissionKnown, isTrue);

      final landscape = await service.queryCapabilities(
        printers.single.id,
        paperId: 'a5',
        landscape: true,
      );
      expect(landscape.paperWidthMm, 210);
      expect(landscape.paperHeightMm, 148);
      expect(landscape.printableWidthMm, 200);
      expect(landscape.printableHeightMm, 138);
      expect(landscape.landscape, isTrue);

      final unsupported = SimulatedPrintService(
        printers: const [
          SimulatedPrinter(
            id: 'sim-b',
            name: '合成打印机 B',
            printPermissionKnown: false,
          ),
        ],
      );
      final caps = await unsupported.queryCapabilities(
        'sim-b',
        duplex: true,
        color: true,
      );
      expect(caps.duplex, isFalse);
      expect(caps.color, isFalse);
      expect(caps.printPermissionKnown, isFalse);
    },
  );

  test('no devices and unknown devices are reported, not faked', () async {
    final empty = SimulatedPrintService(printers: const []);
    expect(await empty.listPrinters(), isEmpty);
    await expectLater(
      empty.queryCapabilities('sim-a'),
      throwsA(isA<PrintException>()),
    );
    final service = SimulatedPrintService();
    await expectLater(
      service.queryCapabilities('missing'),
      throwsA(isA<PrintException>()),
    );
  });

  test('a changed configuration invalidates an older plan', () async {
    final service = SimulatedPrintService();
    final first = await service.queryCapabilities('sim-a');
    final second = await service.queryCapabilities('sim-a', landscape: true);
    expect(first.configurationVersion, isNot(second.configurationVersion));
    await expectLater(
      service.startJob(_plan(first)),
      throwsA(isA<PrintException>()),
    );
    final job = await service.startJob(_plan(second));
    expect(job, isA<SimulatedPrintJob>());
    await job.dispose();
  });

  test(
    'job emits prepared pages then one submitted event with copies kept in plan',
    () async {
      final service = SimulatedPrintService();
      final caps = await service.queryCapabilities('sim-a');
      final plan = _plan(caps, pages: const [2, 4, 7], copies: 3, duplex: true);
      final job = await service.startJob(plan);
      final events = <PrintEvent>[];
      final subscription = job.events.listen(events.add);
      addTearDown(subscription.cancel);

      await job.addPage(_page(0));
      await job.addPage(_page(1));
      await job.addPage(_page(2));
      await job.commit();
      await job.commit();
      await _flush();

      expect(events.map((event) => event.kind), [
        PrintEventKind.prepared,
        PrintEventKind.prepared,
        PrintEventKind.prepared,
        PrintEventKind.submitted,
      ]);
      expect(
        events
            .where((event) => event.kind == PrintEventKind.prepared)
            .map((event) => event.documentPage),
        [2, 4, 7],
      );
      final submitted = events.last;
      expect(submitted.submittedCount, 3);
      expect(submitted.totalCount, 3);
      expect((job as SimulatedPrintJob).pages, hasLength(3));
      expect(
        plan.copies,
        3,
        reason: 'copies are not multiplied into placements',
      );
    },
  );

  test(
    'a driver failure reports the submitted prefix and never retries automatically',
    () async {
      final service = SimulatedPrintService(failAtPlacement: 1);
      final caps = await service.queryCapabilities('sim-a');
      final plan = _plan(caps, pages: const [0, 1, 2]);
      final job = await service.startJob(plan);
      final events = <PrintEvent>[];
      final subscription = job.events.listen(events.add);
      addTearDown(subscription.cancel);

      await job.addPage(_page(0));
      await expectLater(job.addPage(_page(1)), throwsA(isA<PrintException>()));
      await _flush();
      final failed = events.lastWhere(
        (event) => event.kind == PrintEventKind.failed,
      );
      expect(failed.placementIndex, 1);
      expect(failed.documentPage, 1);
      expect(failed.submittedCount, 1);
      expect(failed.totalCount, 3);
      await expectLater(job.commit(), throwsA(isA<PrintException>()));
      expect((job as SimulatedPrintJob).failed, isTrue);
      expect(service.jobs, hasLength(1));

      final zero = SimulatedPrintService(failAtPlacement: 0);
      final zeroCaps = await zero.queryCapabilities('sim-a');
      final zeroJob = await zero.startJob(_plan(zeroCaps, pages: const [0, 1]));
      final zeroEvents = <PrintEvent>[];
      final zeroSub = zeroJob.events.listen(zeroEvents.add);
      addTearDown(zeroSub.cancel);
      await expectLater(
        zeroJob.addPage(_page(0)),
        throwsA(isA<PrintException>()),
      );
      await _flush();
      final zeroFailed = zeroEvents.lastWhere(
        (event) => event.kind == PrintEventKind.failed,
      );
      expect(zeroFailed.submittedCount, 0);
    },
  );

  test(
    'canceling stops further pages and reports the accepted prefix once',
    () async {
      final service = SimulatedPrintService();
      final caps = await service.queryCapabilities('sim-a');
      final job = await service.startJob(_plan(caps, pages: const [5, 6]));
      final events = <PrintEvent>[];
      final subscription = job.events.listen(events.add);
      addTearDown(subscription.cancel);

      await job.addPage(_page(0));
      await job.cancel();
      await job.cancel();
      await _flush();
      expect(
        events.where((event) => event.kind == PrintEventKind.canceled),
        hasLength(1),
      );
      final canceled = events.last;
      expect(canceled.submittedCount, 1);
      expect(canceled.totalCount, 2);
      await expectLater(job.addPage(_page(1)), throwsA(isA<PrintException>()));
      expect((job as SimulatedPrintJob).pages, hasLength(1));
    },
  );

  test('canceling while a page is loading does not accept that page', () async {
    final service = SimulatedPrintService(
      pageDelay: const Duration(milliseconds: 60),
    );
    final caps = await service.queryCapabilities('sim-a');
    final job = await service.startJob(_plan(caps, pages: const [0, 1]));
    final events = <PrintEvent>[];
    final subscription = job.events.listen(events.add);
    addTearDown(subscription.cancel);

    final pending = job.addPage(_page(0));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await job.cancel();
    await expectLater(pending, throwsA(isA<PrintException>()));
    await _flush();
    expect((job as SimulatedPrintJob).pages, isEmpty);
    expect(events.last.kind, PrintEventKind.canceled);
    expect(events.last.submittedCount, 0);
  });

  test('a rejected queue commit is reported as failed', () async {
    final service = SimulatedPrintService(failOnCommit: true);
    final caps = await service.queryCapabilities('sim-a');
    final job = await service.startJob(_plan(caps, pages: const [0]));
    final events = <PrintEvent>[];
    final subscription = job.events.listen(events.add);
    addTearDown(subscription.cancel);
    await job.addPage(_page(0));
    await expectLater(job.commit(), throwsA(isA<PrintException>()));
    await _flush();
    expect(events.last.kind, PrintEventKind.failed);
    expect(events.last.message, contains('队列'));
  });

  test(
    'invalid plans and page bitmaps are rejected before submission',
    () async {
      final service = SimulatedPrintService();
      final caps = await service.queryCapabilities('sim-a');

      final partial = _plan(caps, pages: const [0, 1]);
      final missingPlan = PrintPlan(
        printerId: partial.printerId,
        configurationVersion: partial.configurationVersion,
        placements: const [],
        copies: 1,
        duplex: false,
        color: false,
        scaleMode: PrintScaleMode.fit,
      );
      await expectLater(
        service.startJob(missingPlan),
        throwsA(isA<PrintException>()),
      );
      await expectLater(
        service.startJob(
          PrintPlan(
            printerId: partial.printerId,
            configurationVersion: partial.configurationVersion,
            placements: partial.placements,
            copies: 0,
            duplex: false,
            color: false,
            scaleMode: PrintScaleMode.fit,
          ),
        ),
        throwsA(isA<PrintException>()),
      );
      final job = await service.startJob(partial);
      await expectLater(job.addPage(_page(1)), throwsA(isA<PrintException>()));
    await job.dispose();
    await job.dispose();
      await expectLater(job.addPage(_page(0)), throwsA(isA<PrintException>()));
    },
  );
}
