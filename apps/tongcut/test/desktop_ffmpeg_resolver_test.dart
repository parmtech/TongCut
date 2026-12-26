import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/editor/media_gateway.dart';

/// N2: desktop FFmpeg resolution must pick the bundled pinned LGPL
/// build inside the app bundle first, never silently prefer a system
/// FFmpeg, and fail honestly on a partial bundle.
void main() {
  group('resolveDesktopFfmpeg', () {
    test('bundled Linux pair wins over env override and PATH', () {
      final resolution = resolveDesktopFfmpeg(
        executablePath: '/opt/tongcut/tongcut',
        platformEnvironment: const {'TONGCUT_FFMPEG': '/usr/bin/ffmpeg'},
        fileExists: (path) =>
            path == '/opt/tongcut/ffmpeg/ffmpeg' ||
            path == '/opt/tongcut/ffmpeg/ffprobe',
        isWindows: false,
        isMacOS: false,
      );
      expect(resolution.ffmpeg, '/opt/tongcut/ffmpeg/ffmpeg');
      expect(resolution.ffprobe, '/opt/tongcut/ffmpeg/ffprobe');
      expect(resolution.isBundled, isTrue);
      expect(resolution.sourceLabel, contains('bundled'));
      expect(
        resolution.environment?['LD_LIBRARY_PATH'],
        '/opt/tongcut/ffmpeg/lib',
      );
    });

    test('bundled LD_LIBRARY_PATH prepends to an existing value', () {
      final resolution = resolveDesktopFfmpeg(
        executablePath: '/opt/tongcut/tongcut',
        platformEnvironment: const {'LD_LIBRARY_PATH': '/elsewhere/lib'},
        fileExists: (path) => path.endsWith('/ffmpeg/ffmpeg'),
        isWindows: false,
        isMacOS: false,
      );
      expect(
        resolution.environment?['LD_LIBRARY_PATH'],
        '/opt/tongcut/ffmpeg/lib:/elsewhere/lib',
      );
    });

    test('partial bundle is taken as-is, no silent system fallback', () {
      final resolution = resolveDesktopFfmpeg(
        executablePath: '/opt/tongcut/tongcut',
        platformEnvironment: const {},
        // ffprobe missing from the bundle: resolution must still
        // point at the bundled pair so the failure is honest.
        fileExists: (path) => path == '/opt/tongcut/ffmpeg/ffmpeg',
        isWindows: false,
        isMacOS: false,
      );
      expect(resolution.ffmpeg, '/opt/tongcut/ffmpeg/ffmpeg');
      expect(resolution.ffprobe, '/opt/tongcut/ffmpeg/ffprobe');
      expect(resolution.isBundled, isTrue);
    });

    test('Windows bundle uses .exe names and no library-path env', () {
      final resolution = resolveDesktopFfmpeg(
        executablePath: r'C:\Program Files\TongCut\tongcut.exe',
        platformEnvironment: const {},
        fileExists: (path) => path.endsWith('ffmpeg.exe'),
        isWindows: true,
        isMacOS: false,
      );
      expect(resolution.ffmpeg, endsWith('/ffmpeg/ffmpeg.exe'));
      expect(resolution.ffprobe, endsWith('/ffmpeg/ffprobe.exe'));
      expect(resolution.isBundled, isTrue);
      expect(resolution.environment, isNull);
    });

    test('macOS bundle is found under Contents/Resources', () {
      final resolution = resolveDesktopFfmpeg(
        executablePath: '/Applications/tongcut.app/Contents/MacOS/tongcut',
        platformEnvironment: const {},
        fileExists: (path) =>
            path ==
            '/Applications/tongcut.app/Contents/MacOS/../Resources/ffmpeg/ffmpeg',
        isWindows: false,
        isMacOS: true,
      );
      expect(resolution.isBundled, isTrue);
      expect(resolution.ffmpeg, contains('Resources/ffmpeg/ffmpeg'));
      expect(
        resolution.environment?['DYLD_LIBRARY_PATH'],
        contains('Resources/ffmpeg/lib'),
      );
    });

    test('env override is the fallback when no bundle is staged', () {
      final resolution = resolveDesktopFfmpeg(
        executablePath: '/home/dev/tongcut/build/tongcut',
        platformEnvironment: const {
          'TONGCUT_FFMPEG': '/pinned/bin/ffmpeg',
          'TONGCUT_FFPROBE': '/pinned/bin/ffprobe',
        },
        fileExists: (_) => false,
        isWindows: false,
        isMacOS: false,
      );
      expect(resolution.ffmpeg, '/pinned/bin/ffmpeg');
      expect(resolution.ffprobe, '/pinned/bin/ffprobe');
      expect(resolution.isBundled, isFalse);
      expect(resolution.sourceLabel, contains('TONGCUT_FFMPEG'));
    });

    test('PATH names are the last-resort development fallback', () {
      final resolution = resolveDesktopFfmpeg(
        executablePath: '/home/dev/tongcut/build/tongcut',
        platformEnvironment: const {},
        fileExists: (_) => false,
        isWindows: false,
        isMacOS: false,
      );
      expect(resolution.ffmpeg, 'ffmpeg');
      expect(resolution.ffprobe, 'ffprobe');
      expect(resolution.sourceLabel, 'system FFmpeg');
    });

    test('explicit arguments are never overridden (Android delegate)', () {
      final resolution = resolveDesktopFfmpeg(
        ffmpeg: '/data/app/lib/arm64/libffmpeg.so',
        ffprobe: '/data/app/lib/arm64/libffprobe.so',
        environment: const {'LD_LIBRARY_PATH': '/data/app/lib/arm64'},
        executablePath: '/opt/tongcut/tongcut',
        platformEnvironment: const {},
        fileExists: (_) => true,
        isWindows: false,
        isMacOS: false,
      );
      expect(resolution.ffmpeg, '/data/app/lib/arm64/libffmpeg.so');
      expect(resolution.ffprobe, '/data/app/lib/arm64/libffprobe.so');
      expect(resolution.environment?['LD_LIBRARY_PATH'], '/data/app/lib/arm64');
      expect(resolution.isBundled, isFalse);
    });
  });
}
