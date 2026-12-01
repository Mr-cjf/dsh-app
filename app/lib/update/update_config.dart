/// Where in-app updates come from. Everything network-facing about updates is
/// configured here; the conventions and trade-offs are in `docs/release.md`.
///
/// A build checks and downloads only when update sources were configured at
/// build time. [defaultUpdateSources] otherwise has no endpoints at all, so
/// every check and every download stops before the network. Enabling is
/// explicit, and the only default target of an enabled build is GitHub's
/// `Mr-cjf/dsh-app` releases; the old copy (dl.dshtui.com), a beta channel and
/// public accelerators come back only when a build names them (a beta channel
/// needs both an origin and a token).
///
/// Build-time overrides (no code change needed):
/// - `--dart-define=DSH_UPDATE_ENABLED=true` turns checking on, for GitHub's
///   `Mr-cjf/dsh-app` releases;
/// - `--dart-define=DSH_BETA_CHANNEL_ORIGIN=https://example.com` turns the beta
///   channel on at that origin; it needs `DSH_BETA_CHANNEL_TOKEN`, and neither
///   alone enables anything;
/// - `--dart-define=DSH_UPDATE_MIRROR=https://example.com` adds a copy of
///   the release files (default: none);
/// - `--dart-define=DSH_UPDATE_FEED=https://example.com/dsh/update.json`
///   asks another manifest in place of the copy's (empty string = none);
/// - `--dart-define=DSH_UPDATE_MIRRORS=https://a.example/,https://b.example/`
///   adds GitHub accelerators (default: none).
library;

/// GitHub repository the releases live in.
const updateRepo = 'Mr-cjf/dsh-app';

/// `releases/latest` of the REST API: tag, notes, assets with sizes and
/// SHA-256 digests. Unauthenticated: 60 requests per hour per IP.
final githubLatestApi = Uri.parse('https://api.github.com/repos/$updateRepo/releases/latest');

/// The latest release's page, for "open in browser".
final githubReleasesPage = Uri.parse('https://github.com/$updateRepo/releases/latest');

/// A file attached to the latest release. github.com redirects to the asset
/// CDN; not rate limited like the API and reachable through download mirrors.
Uri githubLatestAsset(String name) => Uri.parse('https://github.com/$updateRepo/releases/latest/download/$name');

/// A file attached to the release tagged [tag].
Uri githubReleaseAsset(String tag, String name) =>
    Uri.parse('https://github.com/$updateRepo/releases/download/$tag/$name');

/// Our public copy of the release files (an R2 bucket): `/update.json`, the
/// latest public manifest with absolute asset URLs, and
/// `/download/<version>/<file>` for every file of every release.
const updateDownloadOrigin = 'https://dl.dshtui.com';

/// The beta channel: `<origin>/beta/update.json` and `<origin>/beta/<version>/<file>`,
/// both behind `Authorization: Bearer <token>`. The token is compiled into beta
/// builds; it only ever goes to [origin] over HTTPS, under `/beta/` (dart:io
/// also drops it on a redirect to another origin).
class UpdateChannel {
  UpdateChannel._(this.origin, this.token);

  /// Null unless [origin] is an explicit, valid HTTPS origin (plain HTTP only
  /// for a loopback test server, not a release configuration) and [token] is
  /// non-empty. A null [origin] means no beta channel, not the old default.
  static UpdateChannel? tryCreate({required String token, String? origin}) {
    final t = token.trim();
    final named = origin?.trim();
    if (t.isEmpty || named == null || named.isEmpty) return null;
    final uri = Uri.tryParse(named.replaceFirst(RegExp(r'/+$'), ''));
    if (uri == null || uri.host.isEmpty || (uri.path.isNotEmpty && uri.path != '/')) return null;
    final loopback = uri.host == 'localhost' || uri.host == '127.0.0.1';
    if (uri.scheme != 'https' && !(uri.scheme == 'http' && loopback)) return null;
    return UpdateChannel._(uri.replace(path: ''), t);
  }

  final Uri origin;
  final String token;

  static const endpointId = 'beta';

  Uri get manifest => origin.replace(path: '/beta/$updateManifestName');

  /// Whether [url] is one of the channel's files, i.e. may carry the token.
  bool covers(Uri url) =>
      url.scheme == origin.scheme &&
      url.host == origin.host &&
      url.port == origin.port &&
      url.path.startsWith('/beta/') &&
      !url.path.contains('/../');

  Map<String, String> get headers => {'authorization': 'Bearer $token'};

  @override
  String toString() => 'UpdateChannel <$origin>';
}

/// A way to reach github.com release files. [prefix] null is GitHub itself;
/// otherwise a "prefix + full URL" accelerator (`https://ghfast.top/https://github.com/…`).
/// With [releases] it is a copy of the release files instead:
/// `…/releases/download/v<version>/<file>` → `<releases><version>/<file>`.
class UpdateMirror {
  const UpdateMirror({required this.id, required this.label, this.prefix, this.releases});

  final String id;

  /// Shown under the download progress ("经由 ghfast.top").
  final String label;
  final String? prefix;

  /// Base URL of a self-hosted copy of tagged release files, ending in `/`.
  final String? releases;

  static const github = UpdateMirror(id: 'github', label: 'GitHub');

  /// The app's own mirror at [origin] (default [updateDownloadOrigin]).
  static UpdateMirror selfHosted([String origin = updateDownloadOrigin]) {
    final base = origin.endsWith('/') ? origin.substring(0, origin.length - 1) : origin;
    return UpdateMirror(id: 'dshgo', label: Uri.tryParse(base)?.host ?? base, releases: '$base/download/');
  }

  /// Rewrites a github.com URL to go through this mirror. URLs on other hosts
  /// (a self-hosted CDN) are not touched: the result is null. A copy of the
  /// release files only has tagged releases' files (not `releases/latest`).
  Uri? rewrite(Uri url) {
    if (url.host != 'github.com') return null;
    if (releases case final base?) {
      final segments = url.pathSegments;
      final repo = updateRepo.split('/');
      final tagged =
          segments.length == 6 &&
          segments[0] == repo[0] &&
          segments[1] == repo[1] &&
          segments[2] == 'releases' &&
          segments[3] == 'download' &&
          segments[4].startsWith('v') &&
          segments[4].length > 1;
      if (!tagged) return null;
      return Uri.parse('$base${Uri.encodeComponent(segments[4].substring(1))}/${Uri.encodeComponent(segments[5])}');
    }
    if (prefix == null) return url;
    return Uri.parse('$prefix$url');
  }
}

/// Public GitHub accelerators. They come and go (domains change every few
/// months, and some answer 403 to whole networks); everything they serve is
/// checked against the release's SHA-256 and, at install time, against the
/// installed app's signing key. Nothing uses them unless a build names them
/// (`DSH_UPDATE_MIRRORS`).
const publicMirrors = [
  UpdateMirror(id: 'ghfast', label: 'ghfast.top', prefix: 'https://ghfast.top/'),
  UpdateMirror(id: 'gh-proxy', label: 'gh-proxy.com', prefix: 'https://gh-proxy.com/'),
];

const _unset = '\u0000';
const _enabledDefine = String.fromEnvironment('DSH_UPDATE_ENABLED');
const _mirrorDefine = String.fromEnvironment('DSH_UPDATE_MIRROR', defaultValue: _unset);
const _feedDefine = String.fromEnvironment('DSH_UPDATE_FEED', defaultValue: _unset);
const _mirrorsDefine = String.fromEnvironment('DSH_UPDATE_MIRRORS', defaultValue: _unset);
const _betaTokenDefine = String.fromEnvironment('DSH_BETA_CHANNEL_TOKEN');
const _betaOriginDefine = String.fromEnvironment('DSH_BETA_CHANNEL_ORIGIN', defaultValue: _unset);

bool _isOn(String value) {
  final v = value.trim().toLowerCase();
  return v == 'true' || v == '1' || v == 'yes';
}

/// Whether a `--dart-define` named it at all (null or the unset sentinel, and
/// an empty value, name nothing).
bool _named(String? value) => value != null && value != _unset && value.trim().isNotEmpty;

/// Whether a build with these `--dart-define` values was told where updates
/// come from. A beta channel counts only when both a token and a valid origin
/// are named: a token alone (or a bad origin) enables nothing, so such a build
/// stays offline exactly like an unconfigured one.
bool updateConfiguredFor({
  String enabled = '',
  String? mirror,
  String? feed,
  String? mirrors,
  String betaToken = '',
  String? betaOrigin,
}) =>
    _isOn(enabled) ||
    _named(mirror) ||
    _named(feed) ||
    _named(mirrors) ||
    UpdateChannel.tryCreate(token: betaToken, origin: betaOrigin == _unset ? null : betaOrigin) != null;

/// Whether this build was told where to look for updates. Release builds that
/// don't say so check nothing and download nothing (see [defaultUpdateSources]).
bool get updateConfigured => updateConfiguredFor(
  enabled: _enabledDefine,
  mirror: _mirrorDefine,
  feed: _feedDefine,
  mirrors: _mirrorsDefine,
  betaToken: _betaTokenDefine,
  betaOrigin: _betaOriginDefine == _unset ? null : _betaOriginDefine,
);

/// The configuration the app ships with (see the library comment for overrides).
///
/// Nothing is configured by default: no endpoint at all, so checks and
/// downloads stop before the network and the app says 「暂时检查不了」.
/// An enabled build asks GitHub's [updateRepo] releases and nothing else
/// unless it names a copy, a feed or accelerators itself.
UpdateSources defaultUpdateSources() {
  if (!updateConfigured) return const UpdateSources(useGithubApi: false, mirrors: []);
  return buildUpdateSources(
    mirror: _mirrorDefine == _unset ? '' : _mirrorDefine,
    feed: _feedDefine == _unset ? null : _feedDefine,
    accelerators: _mirrorsDefine == _unset ? null : _mirrorsDefine,
    channelToken: _betaTokenDefine,
    channelOrigin: _betaOriginDefine == _unset ? null : _betaOriginDefine,
  );
}

/// An enabled build's sources: GitHub's [updateRepo] releases, plus whatever
/// this build names. [mirror] is the origin of a copy of the release files
/// ('' = none); [feed] another manifest to ask (null = the mirror's, '' =
/// none); [accelerators] a comma list of GitHub accelerators (null = none);
/// [channelToken] turns on the beta channel at [channelOrigin], which must be
/// named too (null = off).
UpdateSources buildUpdateSources({
  String mirror = '',
  String? feed,
  String? accelerators,
  String channelToken = '',
  String? channelOrigin,
}) {
  final origin = mirror.trim().replaceFirst(RegExp(r'/+$'), '');
  final own = origin.isEmpty ? null : UpdateMirror.selfHosted(origin);
  final public = [
    if (accelerators case final list?)
      for (final (i, prefix) in list.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).indexed)
        UpdateMirror(id: 'custom$i', label: Uri.tryParse(prefix)?.host ?? prefix, prefix: prefix),
  ];
  final feedUrl = feed ?? (origin.isEmpty ? '' : '$origin/$updateManifestName');
  return UpdateSources(
    channel: UpdateChannel.tryCreate(token: channelToken, origin: channelOrigin),
    feed: feedUrl.isEmpty ? null : Uri.tryParse(feedUrl),
    useGithubApi: true,
    mirrors: [?own, UpdateMirror.github, ...public],
  );
}

/// How a metadata endpoint answers.
enum EndpointKind {
  /// GitHub REST `releases/latest` JSON.
  githubApi,

  /// An `update.json` manifest (release asset or self-hosted feed).
  manifest,
}

/// One place to ask "what is the latest release?".
class UpdateEndpoint {
  const UpdateEndpoint({
    required this.id,
    required this.kind,
    required this.url,
    required this.mirrorId,
    this.headers = const {},
  });

  /// Stable id, used to remember a working accelerator for equal versions.
  final String id;
  final EndpointKind kind;
  final Uri url;

  /// Mirror the endpoint goes through; downloads prefer the same one.
  final String? mirrorId;

  /// Sent with the request (the beta channel's token). Never printed.
  final Map<String, String> headers;

  bool get isAccelerator => mirrorId != null && mirrorId != UpdateMirror.github.id;

  @override
  String toString() => '$id <$url>';
}

/// The ordered list of update sources.
///
/// A source list that names nothing checks and downloads nothing: [channel],
/// [feed] and [mirrors] empty with [useGithubApi] false means every check
/// stops before the network ([UpdateChecker] has no endpoint to ask) and every
/// download has no URL.
///
/// Metadata ties prefer the beta channel, then our feed, then GitHub, then
/// accelerators. A previously selected accelerator wins ties among accelerators.
/// Downloads use the asset URL and its configured mirrors as before.
class UpdateSources {
  const UpdateSources({this.channel, this.feed, this.useGithubApi = false, this.mirrors = const []});

  final UpdateChannel? channel;
  final Uri? feed;
  final bool useGithubApi;
  final List<UpdateMirror> mirrors;

  /// Whether this build was told where updates come from. False: no endpoint
  /// is asked and no file is downloaded — not even one a manifest remembered
  /// from a differently configured build names.
  bool get isConfigured => channel != null || feed != null || useGithubApi || mirrors.isNotEmpty;

  List<UpdateEndpoint> metadataEndpoints({String? preferred}) {
    final manifests = [
      if (feed case final feed?) UpdateEndpoint(id: 'feed', kind: EndpointKind.manifest, url: feed, mirrorId: null),
      for (final mirror in mirrors)
        if (mirror.rewrite(githubLatestAsset(updateManifestName)) case final url?)
          UpdateEndpoint(id: 'manifest:${mirror.id}', kind: EndpointKind.manifest, url: url, mirrorId: mirror.id),
    ];
    return [
      if (channel case final channel?)
        UpdateEndpoint(
          id: UpdateChannel.endpointId,
          kind: EndpointKind.manifest,
          url: channel.manifest,
          mirrorId: null,
          headers: channel.headers,
        ),
      ...manifests.where((e) => !e.isAccelerator),
      if (useGithubApi)
        UpdateEndpoint(id: 'api', kind: EndpointKind.githubApi, url: githubLatestApi, mirrorId: UpdateMirror.github.id),
      ..._preferFirst(manifests.where((e) => e.isAccelerator).toList(), (e) => e.id == preferred),
    ];
  }

  /// Where to download [urls] from (the asset's own URL first, then any
  /// fallbacks), expanded through the mirrors with [preferredMirror] first.
  /// Non-GitHub URLs are used as they are; the beta channel's carry its token.
  /// A build that was told nothing downloads nothing: a manifest it remembered
  /// from another build names no usable URL here.
  List<DownloadUrl> downloadUrls(List<Uri> urls, {String? preferredMirror}) {
    if (!isConfigured) return const [];
    final ordered = _preferFirst(mirrors, (m) => m.id == preferredMirror);
    final seen = <Uri>{};
    final out = <DownloadUrl>[];
    for (final url in urls) {
      if (url.host != 'github.com') {
        if (seen.add(url)) {
          final channel = this.channel;
          final headers = channel != null && channel.covers(url) ? channel.headers : const <String, String>{};
          out.add(DownloadUrl(url, mirrorId: null, label: url.host, headers: headers));
        }
        continue;
      }
      for (final mirror in ordered) {
        final rewritten = mirror.rewrite(url);
        if (rewritten != null && seen.add(rewritten)) {
          out.add(DownloadUrl(rewritten, mirrorId: mirror.id, label: mirror.label));
        }
      }
    }
    return out;
  }

  static List<T> _preferFirst<T>(List<T> list, bool Function(T) test) {
    final i = list.indexWhere(test);
    if (i <= 0) return List.of(list);
    return [list[i], ...list.sublist(0, i), ...list.sublist(i + 1)];
  }
}

/// One candidate URL for a file download.
class DownloadUrl {
  const DownloadUrl(this.url, {required this.mirrorId, required this.label, this.headers = const {}});

  final Uri url;
  final String? mirrorId;
  final String label;

  /// Sent with every request for it (the beta channel's token). Never printed.
  final Map<String, String> headers;

  @override
  String toString() => url.toString();
}

/// Release asset names (docs/release.md).
const updateManifestName = 'update.json';
const checksumsName = 'SHA256SUMS';
