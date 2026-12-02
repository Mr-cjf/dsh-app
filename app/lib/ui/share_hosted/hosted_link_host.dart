// Hosted conversation links opened in the app.
// `https://go.dshtui.com/c/<id>#k=<key>` — an App Link, shared text
// (lib/links/share_intake.dart → the link router) or the web viewer's
// `dshgo://go.dshtui.com/c/…` — is fetched, decrypted on the phone and opened
// in the replay page.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../links/app_links.dart';
import '../../rust_core/rust_core_bootstrap.dart';
import '../../share_code/conversation_share.dart'
    show DecodedConversation, decodeConversationBody, decodeConversationFile;
import '../../share_code/rust_share_codec.dart';
import '../../share_code/share_codec.dart' show readShareEnvelope;
import '../../share_code/share_models.dart' show ShareFormatException;
import '../../share_hosted/hosted_client.dart';
import '../../share_hosted/hosted_link.dart';
import '../../share_hosted/hosted_links_state.dart';
import '../replay/replay_page.dart' show openConversationReplay;

/// Short copy for a hosted link that can't be opened.
String hostedOpenError(Object error) => switch (error) {
  HostedShareException(:final message) => message,
  ShareFormatException(reason: 'newer format') => appL10n.remoteHostedUpdateRequired,
  _ => appL10n.remoteHostedCannotOpen,
};

/// Fetches [uri]'s conversation and opens its replay. Errors become a toast.
/// False when [uri] isn't a hosted link on one of our hosts.
Future<bool> openHostedLink(BuildContext context, Uri uri) async {
  final l10n = context.l10n;
  if (!isHostedLink(uri)) return false;
  final container = ProviderScope.containerOf(context, listen: false);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final ref = parseHostedUrl(uri.toString())!;
  // Quiet unless it takes a moment.
  var hinted = false;
  final hint = Timer(const Duration(milliseconds: 600), () {
    if (!context.mounted) return;
    hinted = true;
    messenger?.showSnackBar(SnackBar(content: Text(l10n.remoteOpening), duration: const Duration(seconds: 20)));
  });
  try {
    final bytes = await container.read(hostedShareClientProvider).download('${ref.origin}/c/${ref.id}#k=${ref.key}');
    final conversation = await decodeHostedConversationFile(bytes, l10n.pluginsChat);
    hint.cancel();
    if (hinted && messenger?.mounted == true) messenger!.hideCurrentSnackBar();
    if (!context.mounted) return true;
    await openConversationReplay(context, conversation);
  } catch (e) {
    hint.cancel();
    if (hinted && messenger?.mounted == true) messenger!.hideCurrentSnackBar();
    if (context.mounted) {
      messenger?.showSnackBar(SnackBar(content: Text(hostedOpenError(e))));
    }
  }
  return true;
}

/// Decodes the file a hosted link carried.
///
/// The host stores the `.dshgo` file (or a bare code), encrypted; `download`
/// has already opened it, so the text is a share envelope around a short code.
/// On a host where the core runs ([RustCoreBootstrap.nativeAvailable], the
/// gate [RustShareCodec] uses) the wire layer is the core's; the envelope, the
/// JSON and the assets stay Dart's, on a worker. Off Android the whole decode
/// stays in one worker, exactly as before. [codec] and [coreDecodes] are for
/// tests.
Future<DecodedConversation> decodeHostedConversationFile(
  Uint8List bytes,
  String fallbackTitle, {
  RustShareCodec? codec,
  bool? coreDecodes,
}) {
  if (!(coreDecodes ?? RustCoreBootstrap.instance.nativeAvailable)) {
    return compute(_decodeConversation, (bytes, fallbackTitle));
  }
  return _decodeFileWithCore(bytes, fallbackTitle, codec ?? RustShareCodec.instance);
}

/// The core inflates and checks the code on the main isolate; the envelope,
/// the JSON and the assets stay Dart's, on a worker (a worker never starts or
/// calls the core).
Future<DecodedConversation> _decodeFileWithCore(
  Uint8List bytes,
  String fallbackTitle,
  RustShareCodec codec,
) async {
  final (code, written, assets) = await compute(_readEnvelope, bytes);
  final body = await codec.decodeBody(code, conversation: true);
  return compute(_decodeCoreBody, (body, written, assets, fallbackTitle));
}

/// The core does not trim; Dart hands it the trimmed code. Everything after
/// that sees the code as written, as [decodeConversationFile] does.
(String, String, Map<Object?, Object?>?) _readEnvelope(Uint8List bytes) {
  final envelope = readShareEnvelope(utf8.decode(bytes));
  return (envelope.code.trim(), envelope.code, envelope.assets);
}

DecodedConversation _decodeCoreBody((Uint8List, String, Map<Object?, Object?>?, String) input) {
  final (body, code, assets, fallbackTitle) = input;
  return decodeConversationBody(body, code, assets: assets, fallbackTitle: fallbackTitle);
}

DecodedConversation _decodeConversation((Uint8List, String) input) =>
    decodeConversationFile(utf8.decode(input.$1), fallbackTitle: input.$2);

/// Registers `<share host>/c` with [router] — https and `dshgo://` links
/// alike — so hosted links open in the replay page. [LinkHost] calls it.
/// Returns the unregister function.
VoidCallback registerHostedLinks(LinkRouter router) {
  Future<bool> open(Uri uri) async {
    final ui = router.context;
    if (ui == null) return false;
    return openHostedLink(ui, uri);
  }

  final off = [for (final origin in hostedOrigins) router.registerLinkHandler('${Uri.parse(origin).host}/c', open)];
  return () {
    for (final f in off) {
      f();
    }
  };
}
