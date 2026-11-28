import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:raah/core/shared_entry.dart';
import 'package:raah/core/subscriptions.dart';
import 'package:raah/ui/share_entry.dart';

void main() {
  testWidgets('share QR stays fully visible in the compact Windows window', (
    tester,
  ) async {
    const viewport = Size(368, 440);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = viewport;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final link = 'https://provider.example/subscribe?token=${'a' * 1100}';
    final entry = SharedEntry.subscription(
      VpnSubscription(id: 'test', name: 'Long subscription', url: link),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showShareEntry(context, entry),
              child: const Text('Share'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Share'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'initial share dialog');
    await tester.tap(find.text('Show QR code').hitTestable());
    await tester.pumpAndSettle();
    final qr = find.bySemanticsLabel('Raah share QR code').hitTestable();
    expect(qr, findsOneWidget);
    final rect = tester.getRect(qr);
    expect(rect.width, greaterThan(190));
    expect((Offset.zero & viewport).contains(rect.topLeft), isTrue);
    expect((Offset.zero & viewport).contains(rect.bottomRight), isTrue);
    expect(tester.takeException(), isNull);
  });
}
