import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:convert';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

void main() => runApp(MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: ThemeData(
    brightness: Brightness.dark,
    colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xffaabaff), brightness: Brightness.dark),
    scaffoldBackgroundColor: const Color(0xff101219),
    useMaterial3: true,
    inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder()),
  ),
  home: const AlarmTest(),
));

class AlarmTest extends StatefulWidget {
  const AlarmTest({super.key});
  @override
  State<AlarmTest> createState() => _AlarmTestState();
}

class _AlarmTestState extends State<AlarmTest> with WidgetsBindingObserver {
  static const channel = MethodChannel('alert/test');
  bool? notificationsEnabled;
  bool requestedPermission = false;
  int page = 0;
  String? phoneId;
  String? sendKey;
  List<dynamic> topics = [];
  List<dynamic> senderKeys = [];
  String? pendingInvite;
  bool handlingInvite = false;
  final topicName = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    channel.setMethodCallHandler((call) async {
      if (call.method == 'inviteReceived') {
        pendingInvite = call.arguments as String?;
        if (notificationsEnabled == true) await acceptInvite();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        channel.invokeMethod<String>('inviteLink').then((link) {
          if (link != null) {
            pendingInvite = link;
            if (notificationsEnabled == true && phoneId != null) acceptInvite();
          }
        });
        checkNotifications();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) checkNotifications();
  }

  Future<void> checkNotifications() async {
    try {
      var enabled = await channel.invokeMethod<bool>('notificationStatus') ?? false;
      if (!enabled && !requestedPermission) {
        requestedPermission = true;
        enabled = await channel.invokeMethod<bool>('requestNotificationPermission') ?? false;
      }
      if (!mounted) return;
      setState(() => notificationsEnabled = enabled);
      if (enabled && phoneId == null) call('register');
      if (enabled && pendingInvite != null) acceptInvite();
    } on PlatformException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? 'Could not check notifications.')));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    channel.setMethodCallHandler(null);
    topicName.dispose();
    super.dispose();
  }

  Future<void> topicCall(String method, {String? topic, String? value}) async {
    try {
      final response = await channel.invokeMethod<String>(method, {'topic': topic, 'value': value});
      final result = jsonDecode(response!);
      if (!mounted) return;
      if (method == 'listTopics') {
        setState(() => topics = result as List<dynamic>);
      } else if (method == 'listKeys') {
        setState(() => senderKeys = result as List<dynamic>);
      } else if (method == 'createInvite') {
        final link = 'notifie://invite/${result['token']}';
        await showDialog<void>(context: context, builder: (context) => AlertDialog(
          title: const Text('Invite to topic'),
          content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Single use. Expires in 24 hours.'),
            const SizedBox(height: 16),
            Container(color: Colors.white, padding: const EdgeInsets.all(12),
              child: QrImageView(data: link, size: 200)),
            copyBox('Invite link', link),
          ])),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
        ));
      } else if (method == 'createTopic') {
        await details('Topic created', {'Topic ID': result['id'], 'Send key': result['send_key']});
        await topicCall('listTopics');
      } else if (method == 'rotateTopic') {
        await details('New send key', {'Send key': result['key']});
      } else if (method == 'redeemInvite') {
        await details('Topic joined', {'Topic': result['name'], 'Topic ID': result['id']});
        await topicCall('listTopics');
      } else if (method == 'listMembers') {
        await showDialog<void>(context: context, builder: (dialogContext) => AlertDialog(
          title: const Text('Members'),
          content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min,
            children: (result as List).map((member) => ListTile(
              title: Text(member.toString()),
              trailing: member.toString().replaceAll('-', '') == phoneId?.replaceAll('-', '')
                ? const Text('Owner')
                : IconButton(icon: const Icon(Icons.person_remove_outlined), tooltip: 'Remove member',
                    onPressed: () async {
                      Navigator.pop(dialogContext);
                      final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
                        title: const Text('Remove member?'),
                        content: const Text('This member will stop receiving future topic alerts. Unused invitations will be invalidated.'),
                        actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove'))],
                      ));
                      if (confirmed == true) await topicCall('removeMember', topic: topic, value: member.toString());
                    }),
            )).toList())),
          actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Done'))],
        ));
      } else {
        if (method == 'revokeKey') {
          setState(() => sendKey = null);
          await topicCall('listKeys');
        }
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Done')));
      }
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
      if (method == 'register') {
        await topicCall('listTopics');
        await topicCall('listKeys');
        if (pendingInvite != null) await acceptInvite();
      }
      if (method == 'createKey' && value != null) {
        await details('Send key', {'Send key': value});
        await topicCall('listKeys');
      }
    } on PlatformException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? 'Request failed.')));
    }
  }

  Widget copyBox(String label, String value) => Card(child: ListTile(
    title: Text(label), subtitle: SelectableText(value),
    trailing: IconButton(tooltip: 'Copy', icon: const Icon(Icons.copy), onPressed: () {
      Clipboard.setData(ClipboardData(text: value));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$label copied')));
    }),
  ));

  Future<void> details(String title, Map<String, dynamic> values) async {
    await showDialog<void>(context: context, builder: (context) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min,
        children: values.entries.map((item) => copyBox(item.key, item.value.toString())).toList())),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
    ));
  }

  Future<void> acceptInvite() async {
    final link = pendingInvite;
    if (link == null || phoneId == null || !mounted || handlingInvite) return;
    handlingInvite = true;
    pendingInvite = null;
    try {
    final uri = Uri.tryParse(link);
    if (uri == null || uri.scheme != 'notifie' || uri.host != 'invite' || uri.pathSegments.length != 1) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Invalid invitation')));
      return;
    }
    final preview = await channel.invokeMethod<String>('previewInvite', {'value': uri.pathSegments.single});
    final name = (jsonDecode(preview!) as Map<String, dynamic>)['name'] as String;
    if (!mounted) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Join topic?'),
      content: Text('Join "$name" to receive its alerts?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Join')),
      ],
    ));
    if (confirmed == true) await topicCall('redeemInvite', value: uri.pathSegments.single);
    } on PlatformException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? 'Could not check invitation.')));
    } finally {
      handlingInvite = false;
    }
  }

  Future<void> scanInvite() async {
    var detected = false;
    final link = await Navigator.push<String>(context, MaterialPageRoute(builder: (context) => Scaffold(
      appBar: AppBar(title: const Text('Scan invitation')),
      body: MobileScanner(onDetect: (capture) {
        final value = capture.barcodes.firstOrNull?.rawValue;
        if (!detected && value != null) {
          detected = true;
          Navigator.pop(context, value);
        }
      }),
    )));
    if (link != null) {
      pendingInvite = link;
      await acceptInvite();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('NotiFie')),
    bottomNavigationBar: notificationsEnabled == true ? NavigationBar(
      selectedIndex: page,
      onDestinationSelected: (value) => setState(() => page = value),
      destinations: const [
        NavigationDestination(icon: Icon(Icons.phone_android), label: 'Device'),
        NavigationDestination(icon: Icon(Icons.groups_outlined), label: 'Topics'),
        NavigationDestination(icon: Icon(Icons.notifications_active_outlined), label: 'Test'),
      ],
    ) : null,
    body: notificationsEnabled != true
      ? Center(child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Enable notifications to use Alert phone.'),
            if (notificationsEnabled == false) ...[
              const SizedBox(height: 16),
              ElevatedButton(onPressed: () => channel.invokeMethod('notificationSettings'), child: const Text('Open notification settings')),
            ],
          ]),
        ))
      : SingleChildScrollView(child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (page == 0) ...[
        Text('Your device', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 12),
        const Text('Register this phone and choose your alert sound.'),
        const SizedBox(height: 24),
        ElevatedButton(onPressed: () => call('register'), child: const Text('Register phone')),
        if (phoneId != null) copyBox('Your phone ID', phoneId!),
        const Divider(height: 40),
        Text('Developer', style: Theme.of(context).textTheme.titleLarge),
        const Text('Create and manage keys for sending alerts to this phone.'),
        if (phoneId != null) ElevatedButton(onPressed: () => call('createKey'), child: const Text('Create send key')),
        if (sendKey != null) copyBox('New send key', sendKey!),
        for (final key in senderKeys) Card(child: ListTile(
          title: Text(key['label'] ?? 'Sender'),
          subtitle: Text('Key ID: ${key['id']}'),
          trailing: IconButton(icon: const Icon(Icons.delete_outline), tooltip: 'Revoke key',
            onPressed: () async {
              final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
                title: const Text('Revoke this key?'),
                content: const Text('The sender will no longer be able to send alerts using this key.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                  FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Revoke')),
                ],
              ));
              if (confirmed == true) await topicCall('revokeKey', value: key['id']);
            }),
        )),
        ElevatedButton(onPressed: () => channel.invokeMethod('sound'), child: const Text('Choose sound')),
        ],
        if (page == 1) ...[
        const SizedBox(height: 24),
        const Text('Private topics', style: TextStyle(fontSize: 20)),
        const SizedBox(height: 16),
        TextField(controller: topicName, decoration: const InputDecoration(labelText: 'Topic name')),
        ElevatedButton(onPressed: () => topicCall('createTopic', value: topicName.text.trim()), child: const Text('Create topic')),
        const Divider(height: 40),
        ElevatedButton.icon(onPressed: scanInvite, icon: const Icon(Icons.qr_code_scanner), label: const Text('Scan QR to join')),
        ElevatedButton(onPressed: () async {
          final controller = TextEditingController();
          final link = await showDialog<String>(context: context, builder: (context) => AlertDialog(
            title: const Text('Join with invite link'),
            content: TextField(controller: controller, decoration: const InputDecoration(labelText: 'Invitation link')),
            actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Continue'))],
          ));
          controller.dispose();
          if (link != null) { pendingInvite = link; await acceptInvite(); }
        }, child: const Text('Enter invite link')),
        Text('Your topics', style: Theme.of(context).textTheme.titleLarge),
        if (topics.isEmpty) const Text('No topics yet.'),
        for (final topic in topics) Card(child: ListTile(
          title: Text(topic['name']),
          subtitle: topic['owner'] == true ? const Text('YOU ARE THE OWNER', style: TextStyle(color: Colors.greenAccent)) : const Text('Member'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => showModalBottomSheet<void>(context: context, showDragHandle: true, builder: (sheetContext) => SafeArea(
            child: SingleChildScrollView(child: Padding(padding: const EdgeInsets.all(20), child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                Text(topic['name'], style: Theme.of(context).textTheme.headlineSmall),
                copyBox('Topic ID', topic['id']),
                if (topic['owner'] == true) ...[
                  FilledButton.icon(onPressed: () { Navigator.pop(sheetContext); topicCall('createInvite', topic: topic['id']); }, icon: const Icon(Icons.qr_code), label: const Text('Invite member')),
                  TextButton(onPressed: () { Navigator.pop(sheetContext); topicCall('listMembers', topic: topic['id']); }, child: const Text('Show members')),
                  TextButton(onPressed: () async {
                    Navigator.pop(sheetContext);
                    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
                      title: const Text('Rotate send key?'),
                      content: const Text('Existing integrations using the old key will stop working.'),
                      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Rotate'))],
                    ));
                    if (confirmed == true) await topicCall('rotateTopic', topic: topic['id'], value: 'send');
                  }, child: const Text('Rotate topic send key')),
                ],
              ],
            ))),
          )),
        )),
        const Divider(height: 40),
        ],
        if (page == 2) ...[
        Text('Test your alarm', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 12),
        const Text('Schedule a test and lock your phone.'),
        ElevatedButton(onPressed: () async {
          try {
            await channel.invokeMethod('schedule');
            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Test scheduled. Lock your phone now.')));
          } on PlatformException catch (error) {
            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? 'Could not schedule the test.')));
          }
        }, child: const Text('Test alarm in 30 seconds')),
        ],
      ]),
    )),
  );
}
