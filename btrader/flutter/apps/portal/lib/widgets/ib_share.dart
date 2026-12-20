import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../security/app_lock.dart' show systemInteraction;
import 'package:btrader_core/btrader_core.dart';


/// What an IB sends to a prospect: their own Partner Code and referral link, as the dashboard holds them.
String ibShareMessage(String code, String link) => [
      'Join me on Burjex Prime.',
      if (code.isNotEmpty) 'Partner Code: $code',
      if (link.isNotEmpty) 'Sign up: $link',
    ].join('\n');

Rect? _originOf(BuildContext context) {
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.hasSize) return null;
  return box.localToGlobal(Offset.zero) & box.size; // iPad needs the button's rectangle for its share popover
}

void _say(ScaffoldMessengerState? messenger, String text) => messenger?.showSnackBar(SnackBar(content: Text(text)));

/// Open the device's share sheet with the Partner Code and link. Where sharing is not available (some browsers,
/// desktop) the same text is copied instead, so the IB can paste it anywhere.
Future<void> shareIbInvite(BuildContext context, {required String code, required String link}) async {
  final text = ibShareMessage(code, link);
  final origin = _originOf(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    final r = await systemInteraction(() => Share.share(text, subject: 'Join me on Burjex Prime', sharePositionOrigin: origin));
    if (r.status != ShareResultStatus.unavailable) return;
  } catch (_) {}
  await Clipboard.setData(ClipboardData(text: text));
  _say(messenger, 'Sharing is not available here. Partner Code and link copied.');
}

/// The two buttons under the Partner Code / link on the IB card: Share, and the QR code.
class IbShareButtons extends StatelessWidget {
  const IbShareButtons({super.key, required this.code, required this.link});
  final String code;
  final String link;

  @override
  Widget build(BuildContext context) {
    final style = OutlinedButton.styleFrom(
      foregroundColor: Colors.white,
      side: BorderSide(color: Colors.white.withValues(alpha: 0.35)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
    return Row(children: [
      Expanded(
        child: Builder(
          builder: (ctx) => OutlinedButton.icon(
            style: style,
            onPressed: () => shareIbInvite(ctx, code: code, link: link),
            icon: const Icon(Icons.ios_share, size: 18),
            label: const Text('Share'),
          ),
        ),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: OutlinedButton.icon(
          style: style,
          onPressed: link.isEmpty ? null : () => showIbQrSheet(context, code: code, link: link),
          icon: const Icon(Icons.qr_code_2, size: 20),
          label: const Text('QR code'),
        ),
      ),
    ]);
  }
}

/// The referral link as a QR code (a camera scan opens the registration page), with Share and Copy.
Future<void> showIbQrSheet(BuildContext context, {required String code, required String link}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _IbQrSheet(code: code, link: link),
  );
}

class _IbQrSheet extends StatefulWidget {
  const _IbQrSheet({required this.code, required this.link});
  final String code;
  final String link;
  @override
  State<_IbQrSheet> createState() => _IbQrSheetState();
}

class _IbQrSheetState extends State<_IbQrSheet> {
  final _qrKey = GlobalKey();
  bool _busy = false;

  Future<Uint8List?> _png() async {
    final boundary = _qrKey.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary) return null;
    final image = await boundary.toImage(pixelRatio: 4);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return bytes?.buffer.asUint8List();
  }

  Future<void> _shareImage(BuildContext btnContext) async {
    setState(() => _busy = true);
    final origin = _originOf(btnContext);
    final text = ibShareMessage(widget.code, widget.link);
    try {
      final png = await _png();
      if (png != null) {
        final file = XFile.fromData(png, mimeType: 'image/png', name: 'burjex-referral-qr.png');
        final r = await systemInteraction(() => Share.shareXFiles([file], text: text, subject: 'Join me on Burjex Prime', sharePositionOrigin: origin, fileNameOverrides: const ['burjex-referral-qr.png']));
        if (r.status != ShareResultStatus.unavailable) return;
      }
    } catch (_) {
      // falls through to the text share below
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    // ignore: use_build_context_synchronously
    await shareIbInvite(btnContext, code: widget.code, link: widget.link);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Scan to register', style: TextStyle(fontSize: 18, fontWeight: appW800)),
          const SizedBox(height: 4),
          Text('Opens the Burjex Prime registration page with your Partner Code.',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: Theme.of(context).hintColor)),
          const SizedBox(height: 16),
          RepaintBoundary(
            key: _qrKey,
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(16),
              child: QrImageView(
                data: widget.link,
                semanticsLabel: 'QR code: ${widget.link}',
                size: 220,
                backgroundColor: Colors.white,
                eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Colors.black),
                dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: Colors.black),
              ),
            ),
          ),
          if (widget.code.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('Partner Code  ${widget.code}', style: TextStyle(fontWeight: appW800, letterSpacing: 0.6)),
          ],
          const SizedBox(height: 16),
          Row(children: [
            Expanded(
              child: Builder(
                builder: (ctx) => FilledButton.icon(
                  onPressed: _busy ? null : () => _shareImage(ctx),
                  icon: const Icon(Icons.ios_share, size: 18),
                  label: const Text('Share QR'),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () async {
                  final messenger = ScaffoldMessenger.maybeOf(context);
                  await Clipboard.setData(ClipboardData(text: widget.link));
                  _say(messenger, 'Referral link copied');
                },
                icon: const Icon(Icons.copy, size: 18),
                label: const Text('Copy link'),
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}
