/// Slice 11: media link/copy identity + health + relink, and
/// the declarative effect plugin API.
library;

import 'package:tongcut_core/tongcut_core.dart';

import '../harness.dart';

MediaAsset _asset({
  String id = 'media-1',
  String uri = '/videos/clip.mp4',
  MediaReferenceMode mode = MediaReferenceMode.linked,
  bool identity = true,
}) =>
    MediaAsset(
      id: id,
      uri: uri,
      kind: MediaKind.video,
      mode: mode,
      duration: sec(10),
      width: 1920,
      height: 1080,
      displayName: 'clip.mp4',
      originalUri:
          mode == MediaReferenceMode.copied ? '/videos/clip.mp4' : null,
      fileSizeBytes: identity ? 1000 : null,
      fileModifiedAt: identity ? DateTime.utc(2026, 12, 29) : null,
      contentHash: identity ? 'sha256:abc' : null,
    );

Project _project(MediaAsset asset) => Project(
      id: 'p1',
      name: 'P',
      canvas: CanvasSettings.vertical9x16(),
      timeline: Timeline(
        tracks: [
          Track(
            id: 'v1',
            type: TrackType.video,
            clips: [
              Clip(
                id: 'c1',
                mediaId: asset.id,
                label: 'Clip',
                start: Duration.zero,
                duration: sec(4),
                sourceIn: sec(2),
              ),
            ],
          ),
        ],
      ),
      mediaAssets: [asset],
      createdAt: DateTime.utc(2026),
      modifiedAt: DateTime.utc(2026),
    );

EffectPluginDescriptor _plugin({
  String version = '1.0.0',
  PluginApiVersion api = const PluginApiVersion(1, 0),
}) =>
    EffectPluginDescriptor(
      id: 'com.example.fx',
      version: version,
      displayName: 'Example FX',
      vendor: 'Example',
      apiVersion: api,
      effects: [
        PluginEffectDescriptor(
          id: 'warm',
          label: 'Warm',
          description: 'Warmth',
          params: [
            PluginParamDescriptor(
              id: 'amount',
              label: 'Amount',
              type: PluginParamType.number,
              defaultValue: 0.5,
              min: 0,
              max: 1,
            ),
          ],
          graph: [
            const PluginGraphOp(
              PluginGraphOpKind.warmth,
              bindings: {'amount': PluginBinding(paramId: 'amount')},
            ),
          ],
        ),
      ],
    );

void registerMediaPluginSuite(Harness h) {
  h.test('identity fields round-trip; absent fields stay absent', () {
    final format = TongcutFormat();
    final project = _project(_asset(mode: MediaReferenceMode.copied));
    final decoded = format.decodeString(format.encodeToString(project));
    h.expectEq(decoded, project);
    final legacy = _project(_asset(identity: false));
    final json = legacy.mediaAssets.single.toJson();
    h.expectFalse(json.containsKey('contentHash'));
    h.expectFalse(json.containsKey('originalUri'));
    // Legacy shape (pre-slice-11 keys only) loads unchanged.
    final loaded = MediaAsset.fromJson({
      'id': 'm',
      'uri': '/a.mp4',
      'kind': 'video',
      'mode': 'linked',
      'durationUs': 1000000,
      'width': 640,
      'height': 360,
      'proxyUri': null,
      'displayName': 'a.mp4',
    });
    h.expectEq(loaded.hasIdentity, false);
    h.expectEq(loaded.mode, MediaReferenceMode.linked);
  });

  h.test('health: present / changed / missing linked+copied', () {
    final linked = _asset();
    h.expectEq(
      evaluateMediaHealth(
        linked,
        MediaFileObservation(
          exists: true,
          fileSizeBytes: 1000,
          fileModifiedAt: DateTime.utc(2026, 12, 29),
          contentHash: 'sha256:abc',
        ),
      ).availability,
      MediaAvailability.present,
    );
    h.expectEq(
      evaluateMediaHealth(
        linked,
        const MediaFileObservation(
          exists: true,
          fileSizeBytes: 2000,
          contentHash: 'sha256:xyz',
        ),
      ).availability,
      MediaAvailability.changed,
    );
    // Sampled vs full hash schemes are never compared.
    h.expectEq(
      evaluateMediaHealth(
        linked,
        const MediaFileObservation(
          exists: true,
          fileSizeBytes: 1000,
          contentHash: 'sha256-sampled:xyz',
        ),
      ).availability,
      MediaAvailability.present,
    );
    final missingLinked = evaluateMediaHealth(
      linked,
      const MediaFileObservation.missing(),
    );
    h.expectTrue(missingLinked.isMissing);
    h.expectTrue(missingLinked.detail.contains('linked file is gone'));
    final missingCopied = evaluateMediaHealth(
      _asset(mode: MediaReferenceMode.copied),
      const MediaFileObservation.missing(),
    );
    h.expectTrue(missingCopied.detail.contains('copied file is gone'));
    h.expectTrue(missingCopied.detail.contains('/videos/clip.mp4'));
  });

  h.test('project health lists dangling clip references', () {
    final project = _project(_asset()).removeMedia('media-1');
    final health = projectMediaHealth(
      project,
      (_) => const MediaFileObservation(exists: true),
    );
    h.expectEq(health.length, 1);
    h.expectEq(
      health.single.availability,
      MediaAvailability.missingReference,
    );
    h.expectEq(health.single.clipLabels.single, 'Clip');
  });

  h.test('relink verdicts: kind/short refuse, mismatch warns', () {
    final asset = _asset();
    final wrongKind = validateRelink(
      asset,
      const RelinkCandidate(uri: '/x.mp3', kind: MediaKind.audio),
    );
    h.expectTrue(wrongKind.isRefused);
    final tooShort = validateRelink(
      asset,
      RelinkCandidate(
        uri: '/x.mp4',
        kind: MediaKind.video,
        duration: sec(5),
      ),
      requiredSourceOut: sec(6),
    );
    h.expectTrue(tooShort.isRefused);
    h.expectTrue(tooShort.summary.contains('cut clips'));
    final mismatch = validateRelink(
      asset,
      RelinkCandidate(
        uri: '/x.mp4',
        kind: MediaKind.video,
        duration: sec(20),
        width: 1280,
        height: 720,
        contentHash: 'sha256:different',
      ),
      requiredSourceOut: sec(6),
    );
    h.expectTrue(mismatch.needsConfirmation);
    h.expectEq(mismatch.warnings.length, 3);
    final clean = validateRelink(
      asset,
      RelinkCandidate(
        uri: '/moved/clip.mp4',
        kind: MediaKind.video,
        duration: sec(10),
        width: 1920,
        height: 1080,
        fileSizeBytes: 1000,
        contentHash: 'sha256:abc',
      ),
      requiredSourceOut: sec(6),
    );
    h.expectTrue(clean.isClean);
    h.expectEq(
      requiredSourceOutFor(_project(asset), 'media-1'),
      sec(6),
    );
  });

  h.test('folder relink: hash > name+size > name, ambiguous held', () {
    final a = _asset(id: 'a', uri: '/old/a.mp4');
    final b = MediaAsset(
      id: 'b',
      uri: '/old/b.mp4',
      kind: MediaKind.video,
      displayName: 'b.mp4',
      fileSizeBytes: 500,
    );
    final c = MediaAsset(
      id: 'c',
      uri: '/old/c.mp4',
      kind: MediaKind.video,
      displayName: 'c.mp4',
    );
    final plan = planFolderRelink([
      a,
      b,
      c
    ], [
      const RelinkCandidate(
        uri: '/new/renamed.mp4',
        kind: MediaKind.other,
        contentHash: 'sha256:abc',
      ),
      const RelinkCandidate(
        uri: '/new/b.mp4',
        kind: MediaKind.other,
        fileSizeBytes: 500,
      ),
      const RelinkCandidate(uri: '/new/c.mp4', kind: MediaKind.other),
      const RelinkCandidate(uri: '/new2/c.mp4', kind: MediaKind.other),
    ]);
    h.expectEq(plan.matches.length, 2);
    h.expectEq(plan.matches[0].matchedBy, 'hash');
    h.expectEq(plan.matches[1].matchedBy, 'name+size');
    h.expectEq(plan.ambiguous.single.id, 'c');
    h.expectEq(plan.unmatched.length, 0);
  });

  h.test('relink command is one undoable step', () {
    final session = EditorSession(_project(_asset()));
    final replacement = relinkedAsset(
      _asset(),
      const RelinkCandidate(
        uri: '/moved/clip.mp4',
        kind: MediaKind.video,
        duration: Duration(seconds: 10),
        fileSizeBytes: 1000,
        contentHash: 'sha256:abc',
      ),
    );
    session.execute(RelinkMediaCommand([replacement]));
    h.expectEq(session.project.mediaAssets.single.uri, '/moved/clip.mp4');
    h.expectEq(session.project.mediaAssets.single.proxyUri, null);
    h.expectTrue(session.undo());
    h.expectEq(session.project.mediaAssets.single.uri, '/videos/clip.mp4');
    h.expectTrue(session.redo());
    h.expectEq(session.project.mediaAssets.single.uri, '/moved/clip.mp4');
  });

  h.test('plugin registry: register/resolve/negotiate', () {
    final registry = EffectPluginRegistry(plugins: [_plugin()]);
    final ok = registry.resolve(
      const AppliedPluginEffect(
        pluginId: 'com.example.fx',
        pluginVersion: '1.0.0',
        effectId: 'warm',
        params: {'amount': 0.8},
      ),
    );
    h.expectTrue(ok.isOk);
    h.expectEq(ok.validatedParams['amount'], 0.8);
    // Missing plugin: labelled state, not a throw.
    final missing = registry.resolve(
      const AppliedPluginEffect(
        pluginId: 'com.other.fx',
        pluginVersion: '2.0.0',
        effectId: 'warm',
      ),
    );
    h.expectEq(missing.status, PluginResolutionStatus.missing);
    h.expectTrue(missing.detail.contains('not applied'));
    h.expectEq(
      describePluginResolutions([missing]),
      'plugin-missing:com.other.fx',
    );
    // Unknown effect / invalid params / unknown param.
    h.expectEq(
      registry
          .resolve(
            const AppliedPluginEffect(
              pluginId: 'com.example.fx',
              pluginVersion: '1.0.0',
              effectId: 'nope',
            ),
          )
          .status,
      PluginResolutionStatus.incompatible,
    );
    h.expectEq(
      registry
          .resolve(
            const AppliedPluginEffect(
              pluginId: 'com.example.fx',
              pluginVersion: '1.0.0',
              effectId: 'warm',
              params: {'amount': 5},
            ),
          )
          .status,
      PluginResolutionStatus.invalidParams,
    );
    h.expectEq(
      registry
          .resolve(
            const AppliedPluginEffect(
              pluginId: 'com.example.fx',
              pluginVersion: '1.0.0',
              effectId: 'warm',
              params: {'evil': 1},
            ),
          )
          .status,
      PluginResolutionStatus.invalidParams,
    );
    // Newer recorded version still resolves, labelled.
    final newer = registry.resolve(
      const AppliedPluginEffect(
        pluginId: 'com.example.fx',
        pluginVersion: '9.9.9',
        effectId: 'warm',
      ),
    );
    h.expectTrue(newer.isOk);
    h.expectTrue(newer.detail.contains('project recorded v9.9.9'));
    h.expectEq(newer.validatedParams['amount'], 0.5);
  });

  h.test('plugin registration fails closed', () {
    final registry = EffectPluginRegistry(plugins: [_plugin()]);
    h.expectThrows<ArgumentError>(() => registry.register(_plugin()));
    h.expectThrows<ArgumentError>(
      () => EffectPluginRegistry(
        plugins: [_plugin(api: const PluginApiVersion(2, 0))],
      ),
    );
    h.expectThrows<ArgumentError>(
      () => EffectPluginRegistry(
        plugins: [_plugin(api: const PluginApiVersion(1, 9))],
      ),
    );
    // Unknown graph slot / unknown bound param / bad ids.
    h.expectThrows<ArgumentError>(
      () => PluginEffectDescriptor(
        id: 'x',
        label: 'X',
        description: '',
        params: const [],
        graph: [
          const PluginGraphOp(
            PluginGraphOpKind.blur,
            bindings: {'shell': PluginBinding.constant(1)},
          ),
        ],
      ),
    );
    h.expectThrows<ArgumentError>(
      () => PluginEffectDescriptor(
        id: 'x',
        label: 'X',
        description: '',
        params: const [],
        graph: [
          const PluginGraphOp(
            PluginGraphOpKind.blur,
            bindings: {'sigma': PluginBinding(paramId: 'nope')},
          ),
        ],
      ),
    );
    h.expectThrows<ArgumentError>(
      () => EffectPluginDescriptor(
        id: 'not reverse domain!',
        version: '1.0.0',
        displayName: 'X',
        vendor: 'X',
        apiVersion: const PluginApiVersion(1, 0),
        effects: _plugin().effects,
      ),
    );
  });

  h.test('applied plugin effects round-trip in clip properties', () {
    const applied = AppliedPluginEffect(
      pluginId: 'com.example.fx',
      pluginVersion: '1.0.0',
      effectId: 'warm',
      params: {'amount': 0.8},
    );
    final properties = pluginEffectsProperties([applied]);
    final parsed = pluginEffectsFromProperties(properties);
    h.expectEq(parsed.single, applied);
    h.expectEq(pluginEffectsProperties(const []).values.single, null);
    h.expectThrows<FormatException>(
      () => pluginEffectsFromProperties({'pluginEffects': 'rm -rf'}),
    );
  });
}
