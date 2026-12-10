import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:convert';

void main() => runApp(const MaterialApp(home: AlarmTest()));

class AlarmTest extends StatefulWidget {
  const AlarmTest({super.key});
  @override
  State<AlarmTest> createState() => _AlarmTestState();
}

class _AlarmTestState extends State<AlarmTest> {
  static const channel = MethodChannel('alert/test');
  String? phoneId;
  String? sendKey;
  String? topicResult;
  final topicName = TextEditingController();
  final topicId = TextEditingController();
  final joinKey = TextEditingController();
  final memberId = TextEditingController();
  final senderKeyId = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) call('register');
    });
  }

  @override
  void dispose() {
    topicName.dispose();
    topicId.dispose();
    joinKey.dispose();
    memberId.dispose();
    senderKeyId.dispose();
    super.dispose();
  }

  Future<void> topicCall(String method, {String? topic, String? value}) async {
    try {
      final response = await channel.invokeMethod<String>(method, {'topic': topic, 'value': value});
      final result = jsonDecode(response!);
      if (!mounted) return;
      setState(() {
        if (result is Map<String, dynamic>) {
          if (result['id'] != null) topicId.text = result['id'] as String;
          topicResult = result.entries.map((entry) => '${entry.key}: ${entry.value}').join('\n');
        } else {
          topicResult = const JsonEncoder.withIndent('  ').convert(result);
        }
      });
    } on PlatformException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? 'Topic request failed.')));
    }
  }

  Future<void> call(String method) async {
    try {
      final value = await channel.invokeMethod<String>(method);
      if (!mounted) return;
      setState(() {
        if (method == 'register') phoneId = value;
        if (method == 'createKey') sendKey = value;
      });
    } on PlatformException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? 'Request failed.')));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Alert phone')),
    body: SingleChildScrollView(child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Register this phone, allow notifications and choose your alert sound.'),
        const SizedBox(height: 24),
        ElevatedButton(onPressed: () => call('register'), child: const Text('Register phone')),
        if (phoneId != null) SelectableText('Phone ID: $phoneId'),
        if (phoneId != null) ElevatedButton(onPressed: () => call('createKey'), child: const Text('Create send key')),
        if (sendKey != null) SelectableText('Send key: $sendKey'),
        ElevatedButton(onPressed: () => topicCall('listKeys'), child: const Text('Show sender keys')),
        TextField(controller: senderKeyId, decoration: const InputDecoration(labelText: 'Sender key ID')),
        ElevatedButton(onPressed: () => topicCall('revokeKey', value: senderKeyId.text.trim()), child: const Text('Revoke sender key')),
        ElevatedButton(onPressed: () => channel.invokeMethod('permissions'), child: const Text('Allow notifications')),
        ElevatedButton(onPressed: () => channel.invokeMethod('sound'), child: const Text('Choose sound')),
        const SizedBox(height: 24),
        const Text('Private topics', style: TextStyle(fontSize: 20)),
        TextField(controller: topicName, decoration: const InputDecoration(labelText: 'Topic name')),
        ElevatedButton(onPressed: () => topicCall('createTopic', value: topicName.text.trim()), child: const Text('Create topic')),
        TextField(controller: topicId, decoration: const InputDecoration(labelText: 'Topic ID')),
        TextField(controller: joinKey, decoration: const InputDecoration(labelText: 'Join key')),
        ElevatedButton(onPressed: () => topicCall('joinTopic', topic: topicId.text.trim(), value: joinKey.text.trim()), child: const Text('Follow topic')),
        ElevatedButton(onPressed: () => topicCall('listTopics'), child: const Text('My topics')),
        ElevatedButton(onPressed: () => topicCall('listMembers', topic: topicId.text.trim()), child: const Text('Show members')),
        TextField(controller: memberId, decoration: const InputDecoration(labelText: 'Member phone ID')),
        ElevatedButton(onPressed: () => topicCall('removeMember', topic: topicId.text.trim(), value: memberId.text.trim()), child: const Text('Remove member')),
        ElevatedButton(onPressed: () => topicCall('rotateTopic', topic: topicId.text.trim(), value: 'join'), child: const Text('Rotate join key')),
        ElevatedButton(onPressed: () => topicCall('rotateTopic', topic: topicId.text.trim(), value: 'send'), child: const Text('Rotate send key')),
        if (topicResult != null) SelectableText(topicResult!),
        ElevatedButton(onPressed: () async {
          try {
            await channel.invokeMethod('schedule');
            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Test scheduled. Lock your phone now.')));
          } on PlatformException catch (error) {
            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? 'Could not schedule the test.')));
          }
        }, child: const Text('Test alarm in 30 seconds')),
      ]),
    )),
  );
}
