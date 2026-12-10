import 'package:alert_phone/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('alert/test');

  testWidgets('Registration shows the assigned phone ID', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'register') return '7K3M-9R4T';
          return null;
        });
    await tester.pumpWidget(const MaterialApp(home: AlarmTest()));
    await tester.tap(find.text('Register phone'));
    await tester.pump();
    expect(find.text('Phone ID: 7K3M-9R4T'), findsOneWidget);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
}
