import 'package:flutter_test/flutter_test.dart';

/// Give filesystem I/O real time while pumping the widget test's microtasks.
Future<void> waitForSave(WidgetTester tester, Future<void> pending) async {
  var complete = false;
  pending.then((_) => complete = true);
  final clock = Stopwatch()..start();
  while (!complete && clock.elapsed < const Duration(seconds: 10)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(complete, isTrue, reason: 'Pending file write did not finish');
}
