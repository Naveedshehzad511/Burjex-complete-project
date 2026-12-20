import 'dart:async';

import 'package:btrader_core/btrader_core.dart' show BtConfig, appW800, appFigures, kTabularFigures;
import '../widgets/ios_glass.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../crm/crm.dart';
import '../main.dart' show kNavy;
import '../widgets/portal_ui.dart';

// Support: Live Chat and Support Tickets (Android, iOS and the web portal).
// Every list (categories, priorities, statuses), label and chat setting comes from the CRM.

const _kAttachExt = ['jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'pdf', 'txt', 'doc', 'docx'];

Map<String, dynamic> _data(dynamic body) =>
    body is Map && body['data'] is Map ? Map<String, dynamic>.from(body['data'] as Map) : <String, dynamic>{};

String _when(dynamic iso, {bool time = true}) {
  final d = DateTime.tryParse('${iso ?? ''}')?.toLocal();
  if (d == null) return '';
  return DateFormat(time ? 'dd MMM yyyy, HH:mm' : 'dd MMM yyyy').format(d);
}

Future<void> _openFile(String? url) async {
  if (url == null || url.isEmpty) return;
  final u = url.startsWith('http') ? Uri.parse(url) : Uri.parse(Uri.parse(BtConfig.crmBase).origin).resolve(url);
  await launchUrl(u, mode: LaunchMode.externalApplication);
}

Future<PlatformFile?> _pickFile() async {
  final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: _kAttachExt, withData: true);
  if (r == null || r.files.isEmpty || r.files.first.bytes == null) return null;
  return r.files.first;
}

Color _statusColor(String s) => switch (s) {
      'PENDING' => const Color(0xFFB26A00),
      'OPEN' => const Color(0xFF1565C0),
      'IN_PROGRESS' => const Color(0xFF6A1B9A),
      'RESOLVED' => const Color(0xFF2E7D32),
      'CLOSED' => const Color(0xFF616161),
      _ => const Color(0xFF616161),
    };

Color _priorityColor(String p) => switch (p) {
      'URGENT' => const Color(0xFFC62828),
      'HIGH' => const Color(0xFFE65100),
      'MEDIUM' => const Color(0xFFB26A00),
      _ => const Color(0xFF616161),
    };

class _Chip extends StatelessWidget {
  const _Chip(this.text, this.color);
  final String text;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
        child: Text(text, style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w700)),
      );
}

// ── Providers ─────────────────────────────────────────────────────────────────

final supportTicketsProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) async {
  ref.watch(crmSessionProvider.select((s) => s.token));
  final res = await ref.watch(crmDioProvider).get('/support/tickets/', queryParameters: {'limit': 100});
  return _data(res.data);
});

final supportTicketProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, String>((ref, number) async {
  final res = await ref.watch(crmDioProvider).get('/support/tickets/${Uri.encodeComponent(number)}/');
  return _data(res.data);
});

final supportChatInfoProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) async {
  ref.watch(crmSessionProvider.select((s) => s.token));
  final dio = ref.watch(crmDioProvider);
  final res = await dio.get('/support/chat/unread/');
  return _data(res.data);
});

// ── Need Help? (hub) ──────────────────────────────────────────────────────────

/// Keeps the help page current while it is open: support's replies and status changes show without a manual refresh.
class _SupportAutoRefresh extends ConsumerStatefulWidget {
  const _SupportAutoRefresh({required this.child});
  final Widget child;
  @override
  ConsumerState<_SupportAutoRefresh> createState() => _SupportAutoRefreshState();
}

class _SupportAutoRefreshState extends ConsumerState<_SupportAutoRefresh> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return; // only while this page is on screen
      ref.invalidate(supportTicketsProvider);
      ref.invalidate(supportChatInfoProvider);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class SupportScreen extends ConsumerWidget {
  const SupportScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => _SupportAutoRefresh(child: _build(context, ref));

  Widget _build(BuildContext context, WidgetRef ref) {
    final tickets = ref.watch(supportTicketsProvider);
    final unread = ref.watch(supportChatInfoProvider).valueOrNull?['unread'] == true;
    final cs = Theme.of(context).colorScheme;
    return PortalPage(
      title: 'Need Help?',
      actions: [
        IconButton(
          tooltip: 'Refresh',
          onPressed: () {
            ref.invalidate(supportTicketsProvider);
            ref.invalidate(supportChatInfoProvider);
          },
          icon: const Icon(Icons.refresh),
        ),
      ],
      child: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(supportChatInfoProvider);
          await ref.refresh(supportTicketsProvider.future).catchError((_) => <String, dynamic>{});
        },
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            InfoCard(
              padding: EdgeInsets.zero,
              child: Material(
                type: MaterialType.transparency,
                child: ListTile(
                  key: const ValueKey('support-chat-tile'),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  leading: Badge(
                    isLabelVisible: unread,
                    smallSize: 10,
                    child: Icon(Icons.chat_bubble_outline, color: cs.primary, size: 28),
                  ),
                  title: Text('Live Chat', style: TextStyle(fontWeight: appW800)),
                  subtitle: Text(unread ? 'Support replied to you' : 'Chat with our support team'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    // Tawk.to switched on in CRM > Support: its own chat opens instead of ours.
                    final tawk = '${ref.read(supportChatInfoProvider).valueOrNull?['tawk_url'] ?? ''}';
                    if (tawk.startsWith('https://')) {
                      final uri = Uri.parse(tawk);
                      kIsWeb
                          ? await launchUrl(uri, webOnlyWindowName: '_blank')
                          : await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
                      return;
                    }
                    await context.push('/support/chat');
                    ref.invalidate(supportChatInfoProvider);
                    ref.invalidate(supportTicketsProvider); // a chat may have become a ticket meanwhile
                  },
                ),
              ),
            ),
            const SizedBox(height: 18),
            Row(children: [
              Expanded(child: Text('My tickets', style: TextStyle(fontWeight: appW800, fontSize: 17))),
              FilledButton.icon(
                key: const ValueKey('support-new-ticket'),
                style: FilledButton.styleFrom(backgroundColor: kNavy, foregroundColor: Colors.white),
                onPressed: () async {
                  final created = await context.push<String>('/support/new');
                  ref.invalidate(supportTicketsProvider);
                  if (created != null && context.mounted) context.push('/support/tickets/$created');
                },
                icon: const Icon(Icons.add, size: 18),
                label: const Text('New ticket'),
              ),
            ]),
            const SizedBox(height: 10),
            tickets.when(
              loading: () => const Padding(
                padding: EdgeInsets.all(30),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              ),
              error: (e, _) => ErrorBox(crmMessage(e, 'Could not load your tickets.')),
              data: (d) {
                final list = (d['tickets'] as List? ?? const []).whereType<Map>().toList();
                if (list.isEmpty) {
                  return const InfoCard(
                    child: Text('You have no support tickets yet. Tap “New ticket” to contact support.',
                        textAlign: TextAlign.center),
                  );
                }
                return Column(
                  children: [for (final t in list) _TicketCard(ticket: Map<String, dynamic>.from(t))],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _TicketCard extends ConsumerWidget {
  const _TicketCard({required this.ticket});
  final Map<String, dynamic> ticket;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = '${ticket['status'] ?? ''}';
    final priority = '${ticket['priority'] ?? ''}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () async {
          await context.push('/support/tickets/${ticket['ticket_number']}');
          ref.invalidate(supportTicketsProvider);
        },
        child: InfoCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Text('${ticket['subject'] ?? ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              ),
              const SizedBox(width: 8),
              _Chip('${ticket['status_label'] ?? status}', _statusColor(status)),
            ]),
            const SizedBox(height: 6),
            Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('${ticket['ticket_number'] ?? ''}', style: TextStyle(fontSize: 12, fontFamily: iosGlass ? null : 'monospace', fontFeatures: iosGlass ? kTabularFigures : null)),
              _Chip('${ticket['priority_label'] ?? priority}', _priorityColor(priority)),
              Text('${ticket['category_label'] ?? ''}', style: const TextStyle(fontSize: 12)),
            ]),
            const SizedBox(height: 4),
            Text('Updated ${_when(ticket['updated_at'])}', style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
          ]),
        ),
      ),
    );
  }
}

// ── New ticket ────────────────────────────────────────────────────────────────

class NewTicketScreen extends ConsumerStatefulWidget {
  const NewTicketScreen({super.key});
  @override
  ConsumerState<NewTicketScreen> createState() => _NewTicketScreenState();
}

class _NewTicketScreenState extends ConsumerState<NewTicketScreen> {
  final _subject = TextEditingController();
  final _description = TextEditingController();
  String? _category;
  String? _priority;
  PlatformFile? _file;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _subject.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_subject.text.trim().isEmpty || _description.text.trim().isEmpty) {
      setState(() => _error = 'Enter a subject and describe your issue.');
      return;
    }
    if (_category == null || _priority == null) {
      setState(() => _error = 'Choose a category and a priority.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await ref.read(crmDioProvider).post('/support/tickets/',
          data: FormData.fromMap({
            'subject': _subject.text.trim(),
            'description': _description.text.trim(),
            'category': _category,
            'priority': _priority,
            if (_file?.bytes != null) 'attachment': MultipartFile.fromBytes(_file!.bytes!, filename: _file!.name),
          }));
      final number = '${(_data(res.data)['ticket'] as Map?)?['ticket_number'] ?? ''}';
      if (mounted) context.pop(number.isEmpty ? null : number);
      return;
    } on DioException catch (e) {
      _error = crmMessage(e, 'Could not create the ticket. Please try again.');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final opts = ref.watch(supportTicketsProvider);
    return PortalPage(
      title: 'New ticket',
      child: opts.when(
        loading: () => const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        error: (e, _) => Padding(padding: const EdgeInsets.all(16), child: ErrorBox(crmMessage(e, 'Could not load the form.'))),
        data: (d) {
          List<DropdownMenuItem<String>> items(String key) => [
                for (final o in (d[key] as List? ?? const []).whereType<Map>())
                  DropdownMenuItem(value: '${o['value']}', child: Text('${o['label']}')),
              ];
          final cats = items('ticket_categories');
          final pris = items('ticket_priorities');
          _category ??= cats.isNotEmpty ? cats.first.value : null;
          _priority ??= pris.isNotEmpty ? (pris.length > 1 ? pris[1].value : pris.first.value) : null;
          return ListView(padding: const EdgeInsets.all(16), children: [
            TextField(
              key: const ValueKey('ticket-subject'),
              controller: _subject,
              maxLength: 200,
              decoration: portalField(context, 'Subject'),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              key: const ValueKey('ticket-category'),
              initialValue: _category,
              items: cats,
              onChanged: (v) => setState(() => _category = v),
              decoration: portalField(context, 'Category'),
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              key: const ValueKey('ticket-priority'),
              initialValue: _priority,
              items: pris,
              onChanged: (v) => setState(() => _priority = v),
              decoration: portalField(context, 'Priority'),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('ticket-description'),
              controller: _description,
              minLines: 5,
              maxLines: 10,
              maxLength: 5000,
              decoration: portalField(context, 'Describe your issue'),
            ),
            const SizedBox(height: 4),
            OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      final f = await _pickFile();
                      if (f != null) setState(() => _file = f);
                    },
              icon: const Icon(Icons.attach_file),
              label: Text(_file == null ? 'Attach a file (optional)' : _file!.name, overflow: TextOverflow.ellipsis),
            ),
            if (_file != null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(onPressed: () => setState(() => _file = null), child: const Text('Remove file')),
              ),
            if (_error != null) ...[const SizedBox(height: 10), ErrorBox(_error!)],
            const SizedBox(height: 16),
            FilledButton(
              key: const ValueKey('ticket-submit'),
              style: navyButton(),
              onPressed: _busy ? null : _submit,
              child: _busy
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Text('Submit ticket'),
            ),
          ]);
        },
      ),
    );
  }
}

// ── Ticket detail ─────────────────────────────────────────────────────────────

class TicketDetailScreen extends ConsumerStatefulWidget {
  const TicketDetailScreen({super.key, required this.number});
  final String number;
  @override
  ConsumerState<TicketDetailScreen> createState() => _TicketDetailScreenState();
}

class _TicketDetailScreenState extends ConsumerState<TicketDetailScreen> {
  final _reply = TextEditingController();
  PlatformFile? _file;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _reply.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_reply.text.trim().isEmpty && _file == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(crmDioProvider).post('/support/tickets/${Uri.encodeComponent(widget.number)}/',
          data: FormData.fromMap({
            'message': _reply.text.trim(),
            if (_file?.bytes != null) 'attachment': MultipartFile.fromBytes(_file!.bytes!, filename: _file!.name),
          }));
      _reply.clear();
      _file = null;
      ref.invalidate(supportTicketProvider(widget.number));
    } on DioException catch (e) {
      _error = crmMessage(e, 'Could not send your reply.');
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _close() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Close this ticket?'),
        content: const Text('Close it if your issue is solved. You can open a new ticket any time.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Close ticket')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(crmDioProvider).post('/support/tickets/${Uri.encodeComponent(widget.number)}/close/');
      ref.invalidate(supportTicketProvider(widget.number));
    } on DioException catch (e) {
      if (mounted) setState(() => _error = crmMessage(e, 'Could not close the ticket.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = ref.watch(supportTicketProvider(widget.number));
    final t = d.valueOrNull?['ticket'] is Map ? Map<String, dynamic>.from(d.valueOrNull!['ticket'] as Map) : null;
    return PortalPage(
      title: 'Ticket',
      actions: [
        IconButton(onPressed: () => ref.invalidate(supportTicketProvider(widget.number)), icon: const Icon(Icons.refresh)),
        if (t?['can_close'] == true)
          IconButton(
              key: const ValueKey('ticket-close'), tooltip: 'Close ticket', onPressed: _close, icon: const Icon(Icons.task_alt)),
      ],
      child: d.when(
        loading: () => const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        error: (e, _) => Padding(padding: const EdgeInsets.all(16), child: ErrorBox(crmMessage(e, 'Could not load the ticket.'))),
        data: (data) {
          final ticket = Map<String, dynamic>.from(data['ticket'] as Map? ?? const {});
          final replies = (data['replies'] as List? ?? const []).whereType<Map>().toList();
          final status = '${ticket['status'] ?? ''}';
          final priority = '${ticket['priority'] ?? ''}';
          return Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: InfoCard(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${ticket['subject'] ?? ''}', style: TextStyle(fontWeight: appW800, fontSize: 16)),
                  const SizedBox(height: 6),
                  Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    Text('${ticket['ticket_number'] ?? ''}', style: TextStyle(fontSize: 12, fontFamily: iosGlass ? null : 'monospace', fontFeatures: iosGlass ? kTabularFigures : null)),
                    _Chip('${ticket['status_label'] ?? status}', _statusColor(status)),
                    _Chip('${ticket['priority_label'] ?? priority}', _priorityColor(priority)),
                    Text('${ticket['category_label'] ?? ''}', style: const TextStyle(fontSize: 12)),
                  ]),
                ]),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  _Bubble(
                    mine: true,
                    name: 'You',
                    text: '${ticket['description'] ?? ''}',
                    time: _when(ticket['created_at']),
                  ),
                  for (final r in replies)
                    _Bubble(
                      mine: r['is_admin'] != true,
                      name: r['is_admin'] == true ? 'Support' : 'You',
                      text: '${r['message'] ?? ''}',
                      time: _when(r['created_at']),
                      fileUrl: r['attachment'] as String?,
                      fileName: r['attachment_name'] as String?,
                    ),
                ],
              ),
            ),
            if (_error != null) Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 0), child: ErrorBox(_error!)),
            if (ticket['can_reply'] == true)
              _Composer(
                controller: _reply,
                busy: _busy,
                file: _file,
                allowFile: true,
                hint: 'Write a reply…',
                onPick: () async {
                  final f = await _pickFile();
                  if (f != null) setState(() => _file = f);
                },
                onClearFile: () => setState(() => _file = null),
                onSend: _send,
              )
            else
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('This ticket is closed. Open a new ticket if you need more help.', textAlign: TextAlign.center),
              ),
          ]);
        },
      ),
    );
  }
}

// ── Live chat ─────────────────────────────────────────────────────────────────

class SupportChatScreen extends ConsumerStatefulWidget {
  const SupportChatScreen({super.key, this.pollEvery = const Duration(seconds: 3)});
  final Duration pollEvery;
  @override
  ConsumerState<SupportChatScreen> createState() => _SupportChatScreenState();
}

class _SupportChatScreenState extends ConsumerState<SupportChatScreen> with WidgetsBindingObserver {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  Map<String, dynamic> _settings = const {};
  Map<String, dynamic>? _conv;
  final List<Map<String, dynamic>> _msgs = [];
  bool _loading = true;
  bool _busy = false;
  bool _polling = false;
  String? _error;
  PlatformFile? _file;
  Timer? _timer;

  bool get _open => _conv?['is_open'] == true;
  int get _lastId => _msgs.isEmpty ? 0 : (_msgs.last['id'] as num? ?? 0).toInt();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startPolling();
      _poll();
    } else if (state == AppLifecycleState.paused) {
      _timer?.cancel();
    }
  }

  void _startPolling() {
    _timer?.cancel();
    if (_open) _timer = Timer.periodic(widget.pollEvery, (_) => _poll());
  }

  void _merge(List list) {
    final known = {for (final m in _msgs) m['id']};
    for (final m in list.whereType<Map>()) {
      if (!known.contains(m['id'])) _msgs.add(Map<String, dynamic>.from(m));
    }
    _msgs.sort((a, b) => ((a['id'] as num?) ?? 0).compareTo((b['id'] as num?) ?? 0));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  Future<void> _load() async {
    try {
      final res = await ref.read(crmDioProvider).get('/support/chat/');
      final d = _data(res.data);
      _settings = Map<String, dynamic>.from(d['settings'] as Map? ?? const {});
      _conv = d['conversation'] is Map ? Map<String, dynamic>.from(d['conversation'] as Map) : null;
      _msgs.clear();
      if (_open) _merge(d['messages'] as List? ?? const []);
      _error = null;
    } on DioException catch (e) {
      _error = crmMessage(e, 'Could not open the chat.');
    }
    if (!mounted) return;
    setState(() => _loading = false);
    _startPolling();
  }

  Future<void> _poll() async {
    if (_polling || !_open || _conv == null) return;
    _polling = true;
    try {
      final res =
          await ref.read(crmDioProvider).get('/support/chat/${_conv!['id']}/messages/', queryParameters: {'after_id': _lastId});
      final d = _data(res.data);
      if (d['conversation'] is Map) _conv = Map<String, dynamic>.from(d['conversation'] as Map);
      final list = d['messages'] as List? ?? const [];
      if (mounted && (list.isNotEmpty || !_open)) setState(() => _merge(list));
      if (!_open) _timer?.cancel();
    } catch (_) {
      // Lost network: try again on the next tick.
    } finally {
      _polling = false;
    }
  }

  Future<bool> _ensureConversation() async {
    if (_open) return true;
    final res = await ref.read(crmDioProvider).post('/support/chat/start/', data: {'source': 'app'});
    final d = _data(res.data);
    _conv = Map<String, dynamic>.from(d['conversation'] as Map);
    _msgs.clear();
    _merge(d['messages'] as List? ?? const []);
    _startPolling();
    return true;
  }

  Future<void> _start() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _ensureConversation();
    } on DioException catch (e) {
      _error = crmMessage(e, 'Could not start the chat.');
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _send() async {
    final text = _text.text.trim();
    if (text.isEmpty && _file == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _ensureConversation();
      final res = await ref.read(crmDioProvider).post('/support/chat/${_conv!['id']}/send/',
          data: FormData.fromMap({
            'text': text,
            if (_file?.bytes != null) 'attachment': MultipartFile.fromBytes(_file!.bytes!, filename: _file!.name),
          }));
      final d = _data(res.data);
      if (d['conversation'] is Map) _conv = Map<String, dynamic>.from(d['conversation'] as Map);
      _merge(d['messages'] as List? ?? const []);
      _text.clear();
      _file = null;
    } on DioException catch (e) {
      _error = crmMessage(e, 'Message not sent. Please try again.');
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _end() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('End this chat?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('End chat')),
        ],
      ),
    );
    if (ok != true || _conv == null) return;
    try {
      await ref.read(crmDioProvider).post('/support/chat/${_conv!['id']}/close/');
      _timer?.cancel();
      await _load();
    } on DioException catch (e) {
      if (mounted) setState(() => _error = crmMessage(e, 'Could not end the chat.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _settings['enabled'] != false;
    final online = _settings['online'] != false;
    // Only an open chat has someone on the other side; after it ended the header goes back to the general line.
    final agent = _conv?['is_open'] == false ? '' : '${_conv?['agent_name'] ?? ''}';
    return PortalPage(
      title: '${_settings['title'] ?? 'Live Chat'}',
      actions: [
        if (_open)
          IconButton(
              key: const ValueKey('chat-end'), tooltip: 'End chat', onPressed: _end, icon: const Icon(Icons.call_end_outlined)),
      ],
      child: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                child: Row(children: [
                  Icon(Icons.circle, size: 10, color: online ? const Color(0xFF2E7D32) : const Color(0xFF9E9E9E)),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      !enabled
                          ? 'Live chat is not available right now.'
                          : agent.isNotEmpty
                              ? 'You are chatting with $agent'
                              : online
                                  ? '${_settings['subtitle'] ?? 'Chat with our support team'}'
                                  : ('${_settings['offline_message'] ?? ''}'.isNotEmpty
                                      ? '${_settings['offline_message']}'
                                      : 'Support is offline. Leave a message and we will reply.'),
                      style: TextStyle(fontSize: 12.5, color: Theme.of(context).hintColor),
                    ),
                  ),
                ]),
              ),
              Expanded(
                child: !_open
                    ? _ChatStart(
                        enabled: enabled,
                        busy: _busy,
                        onStart: _start,
                        onTicket: () => context.push('/support/new'),
                      )
                    : ListView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                        itemCount: _msgs.length,
                        itemBuilder: (_, i) {
                          final m = _msgs[i];
                          final type = '${m['sender_type'] ?? ''}';
                          if (type == 'SYSTEM' || type == 'AI') {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Text('${m['text'] ?? ''}',
                                  textAlign: TextAlign.center,
                                  style:
                                      TextStyle(fontSize: 12.5, fontStyle: FontStyle.italic, color: Theme.of(context).hintColor)),
                            );
                          }
                          final mine = type == 'CLIENT' || type == 'GUEST';
                          final url = '${m['attachment_url'] ?? ''}';
                          return _Bubble(
                            mine: mine,
                            name: mine ? 'You' : ('${m['sender_name'] ?? ''}'.isNotEmpty ? '${m['sender_name']}' : 'Support'),
                            text: '${m['text'] ?? ''}',
                            time: _when(m['created_at']),
                            fileUrl: url.isEmpty ? null : url,
                            fileName: m['attachment_name'] as String?,
                          );
                        },
                      ),
              ),
              if (_error != null) Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 0), child: ErrorBox(_error!)),
              if (_open && enabled)
                _Composer(
                  controller: _text,
                  busy: _busy,
                  file: _file,
                  allowFile: _settings['attachments_enabled'] == true,
                  hint: 'Type a message…',
                  onPick: () async {
                    final f = await _pickFile();
                    if (f != null) setState(() => _file = f);
                  },
                  onClearFile: () => setState(() => _file = null),
                  onSend: _send,
                ),
            ]),
    );
  }
}

class _ChatStart extends StatelessWidget {
  const _ChatStart({required this.enabled, required this.busy, required this.onStart, required this.onTicket});
  final bool enabled;
  final bool busy;
  final VoidCallback onStart;
  final VoidCallback onTicket;
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.forum_outlined, size: 56, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 12),
            Text('How can we help?', style: TextStyle(fontWeight: appW800, fontSize: 18)),
            const SizedBox(height: 18),
            if (enabled)
              FilledButton(
                key: const ValueKey('chat-start'),
                style: navyButton(),
                onPressed: busy ? null : onStart,
                child: const Text('Start chat'),
              ),
            const SizedBox(height: 8),
            TextButton(onPressed: onTicket, child: const Text('Open a support ticket instead')),
          ]),
        ),
      );
}

// ── Shared widgets ────────────────────────────────────────────────────────────

class _Bubble extends StatelessWidget {
  const _Bubble({required this.mine, required this.name, required this.text, required this.time, this.fileUrl, this.fileName});
  final bool mine;
  final String name;
  final String text;
  final String time;
  final String? fileUrl;
  final String? fileName;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bg = mine ? kNavy : cs.surface;
    final fg = mine ? Colors.white : cs.onSurface;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.78),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Column(crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start, children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: bg,
                border: mine ? null : Border.all(color: Theme.of(context).dividerColor),
                borderRadius: BorderRadius.only(
                  topLeft: const Radius.circular(16),
                  topRight: const Radius.circular(16),
                  bottomLeft: Radius.circular(mine ? 16 : 4),
                  bottomRight: Radius.circular(mine ? 4 : 16),
                ),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (text.isNotEmpty) SelectableText(text, style: TextStyle(color: fg, fontSize: 14.5, height: 1.3)),
                if (fileUrl != null && fileUrl!.isNotEmpty)
                  InkWell(
                    onTap: () => _openFile(fileUrl),
                    child: Padding(
                      padding: EdgeInsets.only(top: text.isNotEmpty ? 6 : 0),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.attach_file, size: 16, color: fg),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            (fileName == null || fileName!.isEmpty) ? 'Attachment' : fileName!,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: fg, decoration: TextDecoration.underline, fontSize: 13.5),
                          ),
                        ),
                      ]),
                    ),
                  ),
              ]),
            ),
            const SizedBox(height: 3),
            Text('$name · $time', style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor)),
          ]),
        ),
      ),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.busy,
    required this.file,
    required this.allowFile,
    required this.hint,
    required this.onPick,
    required this.onClearFile,
    required this.onSend,
  });
  final TextEditingController controller;
  final bool busy;
  final PlatformFile? file;
  final bool allowFile;
  final String hint;
  final VoidCallback onPick;
  final VoidCallback onClearFile;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      decoration: BoxDecoration(color: cs.surface, border: Border(top: BorderSide(color: Theme.of(context).dividerColor))),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (file != null)
          Row(children: [
            const Icon(Icons.attach_file, size: 16),
            Expanded(child: Text(file!.name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13))),
            IconButton(visualDensity: VisualDensity.compact, onPressed: onClearFile, icon: const Icon(Icons.close, size: 18)),
          ]),
        Row(children: [
          if (allowFile)
            IconButton(
                key: const ValueKey('composer-attach'),
                tooltip: 'Attach file',
                onPressed: busy ? null : onPick,
                icon: const Icon(Icons.attach_file)),
          Expanded(
            child: TextField(
              key: const ValueKey('composer-text'),
              controller: controller,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.newline,
              decoration: InputDecoration(
                hintText: hint,
                isDense: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(22)),
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              ),
            ),
          ),
          const SizedBox(width: 6),
          IconButton.filled(
            key: const ValueKey('composer-send'),
            style: IconButton.styleFrom(backgroundColor: kNavy, foregroundColor: Colors.white),
            onPressed: busy ? null : onSend,
            icon: busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.send, size: 20),
          ),
        ]),
      ]),
    );
  }
}
