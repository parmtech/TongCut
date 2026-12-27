import 'dart:convert';

import 'package:tongcut_core/tongcut_core.dart';

import '../fixtures.dart';
import '../harness.dart';

void registerFormatSuite(Harness h) {
  final format = TongcutFormat();

  h.test('rich project JSON round-trip is exact', () {
    final project = richProject();
    final text = format.encodeToString(project);
    final restored = format.decodeString(text);
    h.expectEq(restored, project);
    h.expectEq(restored.hashCode, project.hashCode);
    // Compact form round-trips too, and re-encoding is stable.
    final compact = format.encodeToString(project, pretty: false);
    h.expectEq(format.decodeString(compact), project);
    h.expectEq(format.encodeToString(restored), text);
    final envelope = jsonDecode(text) as Map<String, Object?>;
    h.expectEq(envelope['format'], 'tongcut');
    h.expectEq(envelope['schemaVersion'], 1);
  });

  h.test('empty project round-trip', () {
    final project = Project.create(
      id: 'p',
      name: '',
      now: DateTime.utc(2026, 1, 1),
    );
    h.expectEq(
      format.decodeString(format.encodeToString(project)),
      project,
    );
  });

  h.test('unicode text and nested properties survive', () {
    final restored = format.decodeString(format.encodeToString(richProject()));
    final textClip = restored.timeline.clipById('text-1')!;
    h.expectEq(textClip.text, 'ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ');
    final clip = restored.timeline.clipById('clip-1')!;
    h.expectEq(clip.properties['filter'], 'warm');
    h.expectEq(
      (clip.properties['nested'] as Map)['flags'].toString(),
      '[true, false]',
    );
  });

  h.test('project properties round-trip; absent means empty', () {
    final base = richProject();
    h.expectEq(base.properties.isEmpty, true);
    h.expectEq(
      (jsonDecode(format.encodeToString(base)) as Map)['project']
          .containsKey('properties'),
      false,
    );
    final withProps = base.copyWith(
      properties: const {'loudnessTargetLufs': -14, 'loudnessGainDb': 3.5},
    );
    final restored = format.decodeString(format.encodeToString(withProps));
    h.expectEq(restored, withProps);
    h.expectEq(restored.properties['loudnessTargetLufs'], -14);
    h.expectEq(restored.properties['loudnessGainDb'], 3.5);
    h.expectEq(withProps == base, false);
  });

  h.test('v0 pre-release shape migrates to v1', () {
    final v0 = {
      'id': 'old-1',
      'name': 'Old Project',
      'timeline': {
        'tracks': [
          {
            'id': 'v1',
            'type': 'video',
            'clips': [
              {
                'id': 'c1',
                'mediaId': 'm1',
                'startUs': 0,
                'durationUs': 2000000,
              },
            ],
          },
        ],
      },
    };
    h.expectEq(format.schemaVersionOf(v0), 0);
    final project = format.decode(v0);
    h.expectEq(project.id, 'old-1');
    h.expectEq(project.canvas.ratio, CanvasRatio.vertical9x16);
    h.expectEq(project.fps, 30);
    h.expectEq(project.timeline.clipCount, 1);
    h.expectEq(project.timeline.clipById('c1')!.duration, sec(2));
  });

  h.test('newer schema fails loudly, never half-loads', () {
    h.expectThrows<FormatException>(
      () => format.decode({
        'format': 'tongcut',
        'schemaVersion': 99,
        'project': <String, Object?>{},
      }),
      'Update TongCut',
    );
  });

  h.test('corrupt inputs throw FormatException with a reason', () {
    h.expectThrows<FormatException>(() => format.decodeString('not json'));
    h.expectThrows<FormatException>(() => format.decodeString('[1,2]'));
    h.expectThrows<FormatException>(() => format.decodeString('{}'));
    h.expectThrows<FormatException>(
      () => format.decode({'schemaVersion': 1, 'format': 'other'}),
    );
    h.expectThrows<FormatException>(
      () => format.decode({'schemaVersion': 1, 'format': 'tongcut'}),
      'project',
    );
    // Valid envelope, invalid project body (clip duration zero).
    final envelope = format.encode(richProject());
    final projectJson = (envelope['project'] as Map<String, Object?>);
    final timelineJson = projectJson['timeline'] as Map<String, Object?>;
    final tracks = timelineJson['tracks'] as List<Object?>;
    final firstTrack = tracks.first as Map<String, Object?>;
    final clips = firstTrack['clips'] as List<Object?>;
    (clips.first as Map<String, Object?>)['durationUs'] = 0;
    h.expectThrows<FormatException>(() => format.decode(envelope));
    // Unknown enum value names the field.
    final envelope2 = format.encode(richProject());
    final p2 = envelope2['project'] as Map<String, Object?>;
    final t2 = p2['timeline'] as Map<String, Object?>;
    ((t2['tracks'] as List<Object?>).first as Map<String, Object?>)['type'] =
        'hologram';
    h.expectThrows<FormatException>(() => format.decode(envelope2), 'hologram');
  });

  h.test('custom migration chain hook works and validates steps', () {
    // Simulate a future v2 reader: current code writes v1, so test the
    // hook by registering a v0 migration that stamps the name, and a
    // broken migration that skips a version.
    final stamping = TongcutFormat(migrations: {
      0: (envelope) {
        final migrated = TongcutFormat.builtInMigrations[0]!(envelope);
        (migrated['project'] as Map<String, Object?>)['name'] = 'Migrated';
        return migrated;
      },
    });
    final project = stamping.decode({
      'id': 'x',
      'name': 'Before',
      'timeline': {'tracks': <Object?>[]},
    });
    h.expectEq(project.name, 'Migrated');

    final broken = TongcutFormat(migrations: {
      0: (envelope) => {...envelope, 'schemaVersion': 7},
    });
    h.expectThrows<FormatException>(
      () => broken.decode({
        'id': 'x',
        'name': 'Before',
        'timeline': {'tracks': <Object?>[]},
      }),
      'exactly one version',
    );
  });

  h.test('autosave snapshot round-trip and restore', () {
    final policy = AutosavePolicy();
    final project = richProject();
    final snapshot = policy.createSnapshot(
      project,
      revision: 42,
      now: DateTime.utc(2026, 12, 25, 12),
    );
    h.expectTrue(snapshot.isIntact);
    h.expectEq(snapshot.projectId, 'project-1');
    final parsed = AutosaveSnapshot.fromJsonString(snapshot.toJsonString());
    h.expectEq(parsed, snapshot);
    h.expectEq(policy.restore(parsed), project);
  });

  h.test('autosave detects corruption and refuses restore', () {
    final policy = AutosavePolicy();
    final snapshot = policy.createSnapshot(
      richProject(),
      revision: 1,
      now: DateTime.utc(2026),
    );
    final tampered = AutosaveSnapshot(
      projectId: snapshot.projectId,
      revision: snapshot.revision,
      savedAt: snapshot.savedAt,
      payloadJson: snapshot.payloadJson.replaceFirst('Intro', 'Hacked'),
      checksum: snapshot.checksum,
    );
    h.expectFalse(tampered.isIntact);
    h.expectThrows<FormatException>(() => policy.restore(tampered), 'checksum');
    h.expectThrows<FormatException>(
      () => AutosaveSnapshot.fromJsonString(tampered.toJsonString()),
      'checksum',
    );
    h.expectThrows<FormatException>(
        () => AutosaveSnapshot.fromJsonString('{"kind":"nope"}'));
    h.expectFalse(
      policy.isRecoveryCandidate(tampered, lastExplicitSaveAt: null),
      'corrupt snapshot is never a recovery candidate',
    );
  });

  h.test('autosave debounce policy decisions', () {
    final policy = AutosavePolicy(interval: sec(2));
    final t0 = DateTime.utc(2026, 12, 25, 12);
    h.expectTrue(
        policy.shouldAutosave(
          currentRevision: 1,
          lastSavedRevision: null,
          now: t0,
          lastChangeAt: t0,
        ),
        'first save happens immediately');
    h.expectFalse(
        policy.shouldAutosave(
          currentRevision: 5,
          lastSavedRevision: 5,
          now: t0.add(sec(60)),
          lastChangeAt: t0,
        ),
        'nothing changed since save');
    h.expectFalse(
        policy.shouldAutosave(
          currentRevision: 6,
          lastSavedRevision: 5,
          now: t0.add(sec(1)),
          lastChangeAt: t0,
        ),
        'inside debounce window');
    h.expectTrue(
        policy.shouldAutosave(
          currentRevision: 6,
          lastSavedRevision: 5,
          now: t0.add(sec(2)),
          lastChangeAt: t0,
        ),
        'debounce elapsed');
  });

  h.test('recovery candidate only when newer than explicit save', () {
    final policy = AutosavePolicy();
    final snapshot = policy.createSnapshot(
      richProject(),
      revision: 3,
      now: DateTime.utc(2026, 12, 25, 12),
    );
    h.expectTrue(
        policy.isRecoveryCandidate(snapshot, lastExplicitSaveAt: null));
    h.expectTrue(policy.isRecoveryCandidate(
      snapshot,
      lastExplicitSaveAt: DateTime.utc(2026, 12, 25, 11),
    ));
    h.expectFalse(policy.isRecoveryCandidate(
      snapshot,
      lastExplicitSaveAt: DateTime.utc(2026, 12, 25, 13),
    ));
  });

  h.test('AI provider hook: disabled provider offers nothing', () {
    const ai = DisabledAiProvider();
    h.expectEq(ai.id, 'disabled');
    h.expectTrue(ai.capabilities.isEmpty);
    for (final capability in AiCapability.values) {
      h.expectFalse(ai.supports(capability));
    }
    h.expectThrows<AiUnavailableException>(
      () => ai.transcribe(const TranscriptionRequest(mediaId: 'm')),
      'autoCaptions',
    );
    h.expectThrows<AiUnavailableException>(
      () => ai.synthesizeSpeech(const TextToSpeechRequest(text: 'hi')),
    );
    h.expectThrows<AiUnavailableException>(
      () => ai.removeBackground(const BackgroundRemovalRequest(clipId: 'c')),
    );
    h.expectThrows<AiUnavailableException>(
      () => ai.reframe(ReframeRequest(
        clipId: 'c',
        targetCanvas: CanvasSettings.square1x1(),
      )),
    );
  });

  h.test('caption cue model validates range', () {
    final cue = CaptionCue(start: sec(1), end: sec(3), text: 'Hello');
    h.expectEq(cue.duration, sec(2));
    h.expectThrows<ArgumentError>(
        () => CaptionCue(start: sec(3), end: sec(3), text: 'x'));
    h.expectThrows<ArgumentError>(
        () => CaptionCue(start: sec(-1), end: sec(1), text: 'x'));
  });
}
