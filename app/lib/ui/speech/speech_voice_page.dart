// 设置 › 语音 › 朗读的声音: the voice used for reading replies and voice calls.
// Fields save as they are edited, and preview uses the current form values.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../speech/deepseek_speech.dart';
import '../../speech/speech_settings.dart';
import '../../speech/voice_playback.dart';
import '../../speech/voice_source.dart';
import '../../state/account_state.dart';
import '../../state/android_features.dart' show operatingSystemProvider;
import '../providers/provider_widgets.dart';
import '../settings/settings_widgets.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/semantic_colors.dart';

class SpeechVoicePage extends ConsumerStatefulWidget {
  const SpeechVoicePage({super.key});

  @override
  ConsumerState<SpeechVoicePage> createState() => _SpeechVoicePageState();
}

class _SpeechVoicePageState extends ConsumerState<SpeechVoicePage> {
  final _base = TextEditingController();
  final _key = TextEditingController();
  final _model = TextEditingController();
  final _voice = TextEditingController();
  final _url = TextEditingController();
  final _headers = TextEditingController();
  final _body = TextEditingController();
  final _field = TextEditingController();
  final _presetKey = TextEditingController();
  final _presetVoice = TextEditingController();
  final _presetStyle = TextEditingController();
  bool _filled = false;

  // Held from the start: edits still waiting are saved as the page closes,
  // when it can no longer read providers.
  late final VoiceOutputSettingsController _store = ref.read(speechVoiceSettingsProvider.notifier);

  CompanionSpeaker get _speaker => ref.read(speechSpeakerProvider);

  CompanionVoiceSettings? _seen;

  @override
  void initState() {
    super.initState();
    _store; // Bind now, not on first use.
  }

  bool _obscure = true;
  Timer? _saveTimer;

  /// 试听: null idle, '' requesting, 'ok', or why it failed.
  String? _preview;

  List<TextEditingController> get _all => [
    _base,
    _key,
    _model,
    _voice,
    _url,
    _headers,
    _body,
    _field,
    _presetKey,
    _presetVoice,
    _presetStyle,
  ];

  @override
  void dispose() {
    _saveTimer?.cancel();
    // Providers can't change while the tree is being torn down: right after.
    final pending = _pending();
    if (pending != null) scheduleMicrotask(() => unawaited(_store.update(pending)));
    for (final c in _all) {
      c.dispose();
    }
    super.dispose();
  }

  void _fill(CompanionVoiceSettings s) {
    if (_filled) return;
    _filled = true;
    _base.text = s.openaiBase;
    _key.text = s.openaiKey;
    _model.text = s.openaiModel;
    _voice.text = s.openaiVoice;
    _url.text = s.customUrl;
    _headers.text = s.customHeaders;
    _body.text = s.customBody;
    _field.text = s.customField;
    _presetKey.text = s.presetKey;
    _presetVoice.text = s.presetVoice;
    _presetStyle.text = s.presetStyle;
  }

  CompanionVoiceSettings _fromFields(CompanionVoiceSettings s) => s.copyWith(
    presetKeys: {...s.presetKeys, if (_presetKey.text.trim() != s.presetKey) s.preset: _presetKey.text.trim()},
    presetVoices: {...s.presetVoices, if (_presetVoice.text.trim() != s.presetVoice) s.preset: _presetVoice.text.trim()}
      ..removeWhere((_, voice) => voice.isEmpty),
    presetStyle: _presetStyle.text.trim(),
    openaiBase: _base.text.trim(),
    openaiKey: _key.text.trim(),
    openaiModel: _model.text.trim(),
    openaiVoice: _voice.text.trim(),
    customUrl: _url.text.trim(),
    customHeaders: _headers.text,
    customBody: _body.text,
    customField: _field.text.trim(),
  );

  void _edited() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), _flush);
    if (_preview != null && _preview != '') setState(() => _preview = null);
  }

  /// The settings as the fields have them, when they differ from what is saved.
  CompanionVoiceSettings? _pending() {
    final s = _seen;
    if (s == null || !_filled) return null;
    final next = _fromFields(s);
    final changed =
        next.plain().toString() != s.plain().toString() ||
        next.openaiKey != s.openaiKey ||
        next.customHeaders != s.customHeaders ||
        next.presetKeys.toString() != s.presetKeys.toString();
    return changed ? next : null;
  }

  void _flush() {
    _saveTimer?.cancel();
    final next = _pending();
    if (next == null) return;
    _seen = next;
    unawaited(_store.update(next));
  }

  /// Another service: what is typed so far stays with the one before, and the
  /// fields show what this one has.
  Future<void> _choosePreset(CompanionVoiceSettings s, String id) async {
    final merged = _fromFields(s);
    final next = merged.copyWith(preset: id);
    _seen = next;
    _presetKey.text = next.presetKey;
    _presetVoice.text = next.presetVoice;
    setState(() => _preview = null);
    await _store.update(next);
  }

  Future<void> _set(CompanionVoiceSettings next) async {
    final merged = _fromFields(next);
    _seen = merged;
    await _store.update(merged);
  }

  Future<void> _try(CompanionVoiceSettings s) async {
    _flush();
    setState(() => _preview = '');
    // Older stored data may still have the shared model's cloning fields.
    final voice = _fromFields(s).copyWith(cloneOn: false, cloneSample: '');
    final why = await _speaker.preview(voice, context.l10n.speechVoiceHello);
    if (mounted) setState(() => _preview = why ?? 'ok');
  }

  String _why(String reason) {
    final l10n = context.l10n;
    return switch (reason) {
      'no-phone-voice' => l10n.companionVoiceUnavailable,
      'not-set-up' => l10n.companionVoiceNotSetUp,
      'no-deepseek' => ref.read(accountProvider).signedIn ? l10n.speechAccountUnusable : l10n.speechNoCredential,
      _ when reason.startsWith('deepseek ') => switch (reason.split(' ')[1]) {
        'noCredential' => l10n.speechNoCredential,
        'accountUnusable' => l10n.speechAccountUnusable,
        'signIn' => l10n.speechSignIn,
        'unauthorized' => l10n.speechUnauthorized,
        'insufficientBalance' => l10n.speechBalance,
        'rateLimited' => l10n.speechRateLimited,
        'busy' => l10n.speechBusy,
        'network' => l10n.speechNetwork,
        _ => l10n.companionVoicePreviewFailed(reason),
      },
      _ => l10n.companionVoicePreviewFailed(reason),
    };
  }

  Widget _text(
    TextEditingController controller, {
    String? hint,
    bool url = false,
    bool secret = false,
    int lines = 1,
  }) => TextField(
    controller: controller,
    onChanged: (_) => _edited(),
    onEditingComplete: _flush,
    minLines: lines,
    maxLines: secret ? 1 : (lines == 1 ? 1 : lines + 3),
    obscureText: secret && _obscure,
    obscuringCharacter: '•',
    autocorrect: false,
    enableSuggestions: !secret,
    enableIMEPersonalizedLearning: !secret,
    keyboardType: secret
        ? TextInputType.visiblePassword
        : url
        ? TextInputType.url
        : (lines > 1 ? TextInputType.multiline : TextInputType.text),
    style: lines > 1 ? const TextStyle(fontFamily: 'monospace', fontSize: 13) : null,
    decoration: InputDecoration(
      hintText: hint,
      suffixIcon: secret
          ? IconButton(
              tooltip: _obscure ? context.l10n.engineFieldShow : context.l10n.commonHide,
              icon: Icon(_obscure ? AppIcons.showSecret : AppIcons.hideSecret, size: 20),
              onPressed: () => setState(() => _obscure = !_obscure),
            )
          : null,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final s = _seen = ref.watch(speechVoiceSettingsProvider);
    if (s == null) return AppPage.list(title: l10n.speechVoiceTitle, children: const []);
    // HarmonyOS plays DeepSeek's stream for 朗读 and its own voice everywhere;
    // the others have no player there yet.
    final ohos = ref.watch(operatingSystemProvider) == 'ohos';
    final chosen = s.source;
    _fill(s);
    final busy = _preview == '';
    final status = switch (_preview) {
      null => null,
      '' => Text(l10n.companionVoicePreviewing, style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
      'ok' => Text(
        l10n.companionVoicePreviewOk,
        style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary),
      ),
      final reason => Text(_why(reason), style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
    };

    return AppPage.list(
      title: l10n.speechVoiceTitle,
      children: [
        SettingsSection(
          title: l10n.companionVoiceSource,
          children: [
            for (final (source, title, hint) in [
              (CompanionVoiceSource.deepseek, l10n.speechVoiceDeepseek, l10n.speechVoiceDeepseekHint),
              (CompanionVoiceSource.system, l10n.companionVoiceSystem, l10n.companionVoiceSystemHint),
              if (!ohos) ...[
                (CompanionVoiceSource.preset, l10n.companionVoicePreset, l10n.companionVoicePresetHint),
                (CompanionVoiceSource.openai, l10n.companionVoiceOpenai, l10n.companionVoiceOpenaiHint),
                (CompanionVoiceSource.custom, l10n.companionVoiceCustom, l10n.companionVoiceCustomHint),
              ],
            ])
              SettingsTile(
                title: title,
                subtitle: hint,
                chevron: false,
                key: ValueKey('voice-source-${source.name}'),
                trailing: chosen == source ? const Icon(AppIcons.selected, size: 20) : null,
                onTap: () {
                  setState(() => _preview = null);
                  unawaited(_set(s.copyWith(source: source)));
                },
              ),
          ],
        ),
        if (chosen == CompanionVoiceSource.deepseek)
          SettingsSection(
            title: l10n.companionVoiceVoice,
            footer: Text(l10n.speechVoiceDeepseekFooter),
            children: [
              for (final voice in deepSeekVoices)
                SettingsTile(
                  key: ValueKey('voice-deepseek-$voice'),
                  title: switch (voice) {
                    'tide' => l10n.speechVoiceTide,
                    _ => l10n.speechVoiceStella,
                  },
                  chevron: false,
                  trailing: s.deepseekVoice == voice ? const Icon(AppIcons.selected, size: 20) : null,
                  onTap: () {
                    setState(() => _preview = null);
                    unawaited(_set(s.copyWith(deepseekVoice: voice)));
                  },
                ),
            ],
          ),
        if (chosen == CompanionVoiceSource.preset) ...[
          SettingsSection(
            title: l10n.companionVoiceService,
            children: [
              for (final preset in companionVoicePresets)
                SettingsTile(
                  title: preset.name,
                  subtitle: preset.site,
                  chevron: false,
                  trailing: s.preset == preset.id ? const Icon(AppIcons.selected, size: 20) : null,
                  onTap: () => unawaited(_choosePreset(s, preset.id)),
                ),
            ],
          ),
          SettingsSection(
            footer: Text(l10n.companionVoicePrivacy),
            children: [
              FormFieldGroup(
                children: [
                  FormFieldBlock(
                    label: 'API Key',
                    helper: l10n.companionVoiceKeyWhere(s.presetInfo.site),
                    child: _text(_presetKey, hint: 'sk-…', secret: true),
                  ),
                  FormFieldBlock(
                    label: s.presetInfo.clones ? l10n.companionVoicePresetVoice : l10n.companionVoiceVoice,
                    helper: l10n.companionVoiceVoiceCustomHelper,
                    below: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final voice in s.presetInfo.voices)
                          ChoiceChip(
                            label: Text(switch (voice.kind) {
                              'f' => '${voice.id} · ${l10n.companionVoiceFemale}',
                              'm' => '${voice.id} · ${l10n.companionVoiceMale}',
                              _ => voice.id,
                            }),
                            selected: _presetVoice.text.trim() == voice.id,
                            onSelected: (_) {
                              setState(() => _presetVoice.text = voice.id);
                              _edited();
                            },
                          ),
                      ],
                    ),
                    child: _text(_presetVoice, hint: s.presetInfo.voices.first.id),
                  ),
                  if (s.presetInfo.styled)
                    FormFieldBlock(
                      label: l10n.companionVoiceStyle,
                      helper: l10n.companionVoiceStyleHelper,
                      child: _text(_presetStyle, hint: companionVoiceStyleDefault, lines: 2),
                    ),
                ],
              ),
            ],
          ),
        ],
        if (chosen == CompanionVoiceSource.openai)
          SettingsSection(
            title: l10n.companionVoiceApi,
            footer: Text(l10n.companionVoicePrivacy),
            children: [
              FormFieldGroup(
                children: [
                  FormFieldBlock(
                    label: l10n.companionVoiceBase,
                    helper: l10n.companionVoiceBaseHelper,
                    child: _text(_base, hint: 'https://api.openai.com/v1', url: true),
                  ),
                  FormFieldBlock(
                    label: 'API Key',
                    helper: l10n.companionVoiceKeyHelper,
                    child: _text(_key, hint: 'sk-…', secret: true),
                  ),
                  FormFieldBlock(
                    label: l10n.companionVoiceModel,
                    child: _text(_model, hint: 'gpt-4o-mini-tts'),
                  ),
                  FormFieldBlock(
                    label: l10n.companionVoiceVoice,
                    helper: l10n.companionVoiceVoiceHelper,
                    child: _text(_voice, hint: 'alloy'),
                  ),
                ],
              ),
            ],
          ),
        if (chosen == CompanionVoiceSource.custom)
          SettingsSection(
            title: l10n.companionVoiceRequest,
            footer: Text(l10n.companionVoicePrivacy),
            children: [
              FormFieldGroup(
                children: [
                  FormFieldBlock(
                    label: l10n.companionVoiceUrl,
                    helper: l10n.companionVoiceUrlHelper,
                    child: _text(_url, hint: 'https://tts.example.com/speak', url: true),
                  ),
                  FormFieldBlock(
                    label: l10n.companionVoiceMethod,
                    child: SegmentedPill<bool>(
                      segments: const [PillSegment(true, 'POST'), PillSegment(false, 'GET')],
                      selected: s.customPost,
                      onChanged: (post) => unawaited(_set(s.copyWith(customPost: post))),
                    ),
                  ),
                  FormFieldBlock(
                    label: l10n.companionVoiceHeaders,
                    helper: l10n.companionVoiceHeadersHelper,
                    child: _text(_headers, hint: 'Authorization: Bearer sk-…', lines: 2),
                  ),
                  if (s.customPost)
                    FormFieldBlock(
                      label: l10n.companionVoiceBody,
                      helper: l10n.companionVoiceBodyHelper,
                      child: _text(_body, hint: '{"text": "{text}"}', lines: 3),
                    ),
                  FormFieldBlock(
                    label: l10n.companionVoiceField,
                    helper: l10n.companionVoiceFieldHelper,
                    child: _text(_field, hint: 'data.audio'),
                  ),
                ],
              ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(SettingsMetrics.inset + 8, 4, SettingsMetrics.inset + 8, 24),
          child: Row(
            children: [
              FilledButton.tonal(
                onPressed: busy ? null : () => unawaited(_try(s)),
                child: Text(l10n.companionVoicePreview),
              ),
              const SizedBox(width: 12),
              if (status != null) Expanded(child: status),
            ],
          ),
        ),
      ],
    );
  }
}
