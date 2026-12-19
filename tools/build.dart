// ignore_for_file: avoid_print
//
// UniKM — Universal Build Script
// ─────────────────────────────────────────────────────────────────────────────
// Run from the project root:
//   dart run tools/build.dart
//
// What gets built per host OS:
//
//  ┌─────────────────────────────────────────┬─────────┬─────────┐
//  │ Artifact                                │ Windows │  Linux  │
//  ├─────────────────────────────────────────┼─────────┼─────────┤
//  │ UniKM_Windows_Portable_vX.Y.Z.zip       │   ✔     │         │
//  │ UniKM-Setup.exe  (Inno Setup)           │   ✔     │         │
//  │ UniKM_Linux_Portable_vX.Y.Z.tar.gz      │         │   ✔     │
//  │ UniKM_linux_amd64_vX.Y.Z.deb            │         │   ✔     │
//  │ UniKM_linux_x86_64_vX.Y.Z.pkg.tar.zst   │         │   ✔     │
//  │ UniKM-release-<cpu>.apk  (one per CPU)  │   ✔     │   ✔    │
//  │ UniKM-release.aab                       │   ✔     │   ✔    │
//  └─────────────────────────────────────────┴─────────┴─────────┘
//
// Android makes one APK per CPU type (arm64-v8a, armeabi-v7a, x86_64); the
// in-app updater downloads the one for the phone's CPU type. --combined makes
// the single UniKM-release.apk with every CPU type instead, as up to 1.3.0.
//
// All outputs land in dist/ at the project root.
// ─────────────────────────────────────────────────────────────────────────────

import 'dart:convert';
import 'dart:io';

// Build toggles: set false to disable that artifact type
const bool kEnableDeb = true; // .deb for Debian/Ubuntu
const bool kEnableArchPkg = false; // .pkg.tar.zst for Arch Linux / SteamOS (Steam Deck)
const bool kEnableFlatpak = false; // Flatpak for Linux (works on most distros, including SteamOS/Deck)
const bool kEnableSnap = false; // Snap for Linux (requires snapd which isn't universal)
const bool kEnableAab = false; // Android App Bundle (.aab)
const bool kDeleteBuildFolder = false; // set false to keep the build directory after the build finishes

const _androidSqliteAssetId = 'package:sqlite3/src/ffi/libsqlite3.g.dart';
const _androidKeyPropertiesPath = 'android/key.properties';
const _androidGeneratedJniLibsDir =
  'android/app/build/generated/copilot_jniLibs';
const _windowsSigningTimestampUrl = 'http://timestamp.digicert.com';

// ── ANSI colour helpers ───────────────────────────────────────────────────────

const _r = '\x1B[0m';
const _bold = '\x1B[1m';
const _dim = '\x1B[2m';
const _green = '\x1B[32m';
const _yellow = '\x1B[33m';
const _red = '\x1B[31m';
const _cyan = '\x1B[36m';

void _log(String msg) => print('$_cyan▶$_r $msg');
void _ok(String msg) => print('$_green✔$_r $msg');
void _warn(String msg) => print('$_yellow⚠$_r $msg');
void _err(String msg) => print('$_red✘$_r $msg');

void _header(String title) {
  final bar = '═' * (title.length + 4);
  print('\n$_bold$_cyan╔$bar╗$_r');
  print('$_bold$_cyan║  $title  ║$_r');
  print('$_bold$_cyan╚$bar╝$_r\n');
}

// ── Artifact registry ────────────────────────────────────────────────────────

final _artifacts = <({String label, String path})>[];

void _record(String label, String path) {
  final f = File(path);
  if (f.existsSync()) {
    _artifacts.add((label: label, path: path));
    _ok('$label  →  $path  (${_fmtSize(f.lengthSync())})');
  } else {
    _warn('Expected artifact not found: $path');
  }
}

// ── Utilities ────────────────────────────────────────────────────────────────

String _fmtSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

String _readVersion() {
  final lines = File('pubspec.yaml').readAsLinesSync();
  for (final line in lines) {
    if (line.trimLeft().startsWith('version:')) {
      // strip optional build number (+N)
      return line.split(':')[1].trim().split('+').first.trim();
    }
  }
  throw StateError('Could not find version: in pubspec.yaml');
}

void _ensureDist() => Directory('dist').createSync(recursive: true);

void _deleteFileIfExists(String path) {
  final file = File(path);
  if (file.existsSync()) {
    try {
      file.deleteSync();
    } catch (e) {
      _warn('Could not delete stale artifact $path: $e');
    }
  }
}

void _deleteDirectoryIfExists(String path) {
  final directory = Directory(path);
  if (directory.existsSync()) {
    try {
      directory.deleteSync(recursive: true);
    } catch (e) {
      _warn('Could not delete stale build directory $path: $e');
    }
  }
}

String? _readEnvValue(String name) {
  final value = Platform.environment[name]?.trim();
  if (value == null || value.isEmpty) {
    return null;
  }
  return value;
}

Map<String, String> _readPropertiesFile(String path) {
  final file = File(path);
  if (!file.existsSync()) {
    return const {};
  }

  final properties = <String, String>{};
  for (final rawLine in file.readAsLinesSync()) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#') || line.startsWith('!')) {
      continue;
    }

    final separatorIndex = line.indexOf('=');
    if (separatorIndex <= 0) {
      continue;
    }

    final key = line.substring(0, separatorIndex).trim();
    final value = line.substring(separatorIndex + 1).trim();
    if (key.isNotEmpty && value.isNotEmpty) {
      properties[key] = value;
    }
  }

  return properties;
}

String? _androidSigningValue(String propertyName, String envName) {
  final propertyValue = _readPropertiesFile(
    _androidKeyPropertiesPath,
  )[propertyName];
  if (propertyValue != null && propertyValue.trim().isNotEmpty) {
    return propertyValue.trim();
  }
  return _readEnvValue(envName);
}

bool _androidReleaseSigningConfigured() {
  return _androidSigningValue('storeFile', 'UNIKM_ANDROID_KEYSTORE') != null &&
      _androidSigningValue(
            'storePassword',
            'UNIKM_ANDROID_STORE_PASSWORD',
          ) !=
          null &&
      _androidSigningValue('keyAlias', 'UNIKM_ANDROID_KEY_ALIAS') != null &&
      _androidSigningValue('keyPassword', 'UNIKM_ANDROID_KEY_PASSWORD') != null;
}

bool _windowsCodeSigningConfigured() {
  return _readEnvValue('UNIKM_WINDOWS_SIGN_PFX') != null ||
      _readEnvValue('UNIKM_WINDOWS_SIGN_THUMBPRINT') != null;
}

Future<String?> _resolveWindowsSignTool() async {
  final configuredPath = _readEnvValue('UNIKM_WINDOWS_SIGNTOOL');
  if (configuredPath != null) {
    if (File(configuredPath).existsSync()) {
      return configuredPath;
    }
    _warn('UNIKM_WINDOWS_SIGNTOOL points to a missing file: $configuredPath');
    return null;
  }

  final whereResult = await Process.run(
    'where',
    ['signtool.exe'],
    runInShell: true,
  );
  if (whereResult.exitCode == 0) {
    for (final line in LineSplitter.split('${whereResult.stdout}')) {
      final candidate = line.trim();
      if (candidate.isNotEmpty && File(candidate).existsSync()) {
        return candidate;
      }
    }
  }

  final kitRoots = [
    Platform.environment['ProgramFiles(x86)'],
    Platform.environment['ProgramFiles'],
  ].whereType<String>();

  for (final root in kitRoots) {
    final binDirectory = Directory('$root\\Windows Kits\\10\\bin');
    if (!binDirectory.existsSync()) {
      continue;
    }

    final versionDirectories = binDirectory.listSync().whereType<Directory>().toList()
      ..sort((a, b) => b.path.compareTo(a.path));

    for (final versionDirectory in versionDirectories) {
      for (final arch in ['x64', 'x86']) {
        final candidate = File('${versionDirectory.path}\\$arch\\signtool.exe');
        if (candidate.existsSync()) {
          return candidate.path;
        }
      }
    }
  }

  return null;
}

List<String> _windowsSigningArgs(String filePath) {
  final pfxPath = _readEnvValue('UNIKM_WINDOWS_SIGN_PFX');
  final thumbprint = _readEnvValue('UNIKM_WINDOWS_SIGN_THUMBPRINT');
  final password = _readEnvValue('UNIKM_WINDOWS_SIGN_PASSWORD');
  final timestampUrl =
      _readEnvValue('UNIKM_WINDOWS_SIGN_TIMESTAMP_URL') ??
      _windowsSigningTimestampUrl;
  final useMachineStore =
      (_readEnvValue('UNIKM_WINDOWS_SIGN_MACHINE_STORE') ?? '')
          .toLowerCase() ==
      'true';

  final args = <String>['sign', '/fd', 'SHA256'];
  if (timestampUrl.isNotEmpty) {
    args.addAll(['/tr', timestampUrl, '/td', 'SHA256']);
  }

  if (pfxPath != null) {
    if (!File(pfxPath).existsSync()) {
      throw StateError('UNIKM_WINDOWS_SIGN_PFX points to a missing file: $pfxPath');
    }
    args.addAll(['/f', pfxPath]);
    if (password != null) {
      args.addAll(['/p', password]);
    }
  } else if (thumbprint != null) {
    args.addAll(['/sha1', thumbprint]);
    if (useMachineStore) {
      args.add('/sm');
    }
  } else {
    throw StateError(
      'Windows signing requires UNIKM_WINDOWS_SIGN_PFX or UNIKM_WINDOWS_SIGN_THUMBPRINT.',
    );
  }

  args.add(filePath);
  return args;
}

Future<void> _signWindowsFile(
  String signtoolPath,
  String filePath, {
  String? label,
}) async {
  final name =
      label ?? File(filePath).uri.pathSegments.lastWhere((part) => part.isNotEmpty);
  _log('Signing $name…');
  await _exec(signtoolPath, _windowsSigningArgs(filePath));
  _ok('Signed $name');
}

Future<void> _signWindowsReleaseBundle(
  String signtoolPath,
  String releaseDir,
) async {
  final targets = Directory(releaseDir)
      .listSync(recursive: true)
      .whereType<File>()
      .where((file) {
        final lowerPath = file.path.toLowerCase();
        return lowerPath.endsWith('.exe') || lowerPath.endsWith('.dll');
      })
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  if (targets.isEmpty) {
    _warn('No Windows executables or DLLs were found to sign in $releaseDir');
    return;
  }

  for (final file in targets) {
    await _signWindowsFile(signtoolPath, file.path);
  }
}

String _artifactTimestamp() {
  final now = DateTime.now();
  String twoDigits(int value) => value.toString().padLeft(2, '0');

  return '${now.year}${twoDigits(now.month)}${twoDigits(now.day)}-'
      '${twoDigits(now.hour)}${twoDigits(now.minute)}${twoDigits(now.second)}';
}

String _fallbackArtifactPath(String requestedPath) {
  final requestedFile = File(requestedPath);
  final fileName = requestedFile.uri.pathSegments.last;
  final dotIndex = fileName.lastIndexOf('.');
  final nameStem = dotIndex <= 0 ? fileName : fileName.substring(0, dotIndex);
  final extension = dotIndex <= 0 ? '' : fileName.substring(dotIndex);
  final timestamp = _artifactTimestamp();

  var attempt = 0;
  while (true) {
    final suffix = attempt == 0 ? '' : '-${attempt + 1}';
    final candidateName = '$nameStem-$timestamp$suffix$extension';
    final candidatePath =
        '${requestedFile.parent.path}${Platform.pathSeparator}$candidateName';
    if (!File(candidatePath).existsSync()) {
      return candidatePath;
    }
    attempt++;
  }
}

bool _androidNativeAssetsManifestContainsSqlite3() {
  const manifestPaths = [
    'build/app/intermediates/flutter/release/flutter_assets/NativeAssetsManifest.json',
    'build/app/intermediates/assets/release/mergeReleaseAssets/flutter_assets/NativeAssetsManifest.json',
  ];
  const requiredEntries = [
    'android_arm',
    'android_arm64',
    'package:sqlite3/src/ffi/libsqlite3.g.dart',
    'libsqlite3.so',
  ];

  for (final manifestPath in manifestPaths) {
    final manifestFile = File(manifestPath);
    if (!manifestFile.existsSync()) {
      continue;
    }

    final content = manifestFile.readAsStringSync();
    if (requiredEntries.every(content.contains)) {
      return true;
    }
  }

  return false;
}

String? _androidAbiForTarget(String target) {
  switch (target) {
    case 'android_arm':
      return 'armeabi-v7a';
    case 'android_arm64':
      return 'arm64-v8a';
    case 'android_x64':
      return 'x86_64';
    case 'android_x86':
      return 'x86';
  }
  return null;
}

Map<String, String> _latestAndroidSqliteCodeAssetsByAbi() {
  final flutterBuildDir = Directory('.dart_tool/flutter_build');
  if (!flutterBuildDir.existsSync()) {
    return const {};
  }

  final buildResults = flutterBuildDir
      .listSync()
      .whereType<Directory>()
      .map((directory) => File('${directory.path}/dart_build_result.json'))
      .where((file) => file.existsSync())
      .toList()
    ..sort(
      (a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()),
    );

  for (final resultFile in buildResults) {
    final decoded = jsonDecode(resultFile.readAsStringSync());
    if (decoded is! Map<String, dynamic>) {
      continue;
    }

    final codeAssets = decoded['code_assets'];
    if (codeAssets is! List) {
      continue;
    }

    final assetsByAbi = <String, String>{};
    for (final entry in codeAssets) {
      if (entry is! Map<String, dynamic>) {
        continue;
      }

      final target = entry['target'];
      if (target is! String) {
        continue;
      }

      final abi = _androidAbiForTarget(target);
      if (abi == null) {
        continue;
      }

      final asset = entry['asset'];
      if (asset is! Map<String, dynamic>) {
        continue;
      }

      final encoding = asset['encoding'];
      if (encoding is! Map<String, dynamic>) {
        continue;
      }

      if (encoding['id'] != _androidSqliteAssetId) {
        continue;
      }

      final file = encoding['file'];
      if (file is! String || file.isEmpty) {
        continue;
      }

      assetsByAbi[abi] = file;
    }

    if (assetsByAbi.isNotEmpty) {
      return assetsByAbi;
    }
  }

  return const {};
}

bool _stageAndroidSqliteJniLibsFromFlutterBuild() {
  final assetsByAbi = _latestAndroidSqliteCodeAssetsByAbi();
  if (assetsByAbi.isEmpty) {
    return false;
  }

  _deleteDirectoryIfExists(_androidGeneratedJniLibsDir);

  var copiedCount = 0;
  for (final entry in assetsByAbi.entries) {
    final source = File(entry.value);
    if (!source.existsSync()) {
      _warn('Expected sqlite3 native library not found: ${source.path}');
      continue;
    }

    final destination = File(
      '$_androidGeneratedJniLibsDir/${entry.key}/libsqlite3.so',
    );
    destination.parent.createSync(recursive: true);
    source.copySync(destination.path);
    copiedCount++;
  }

  return copiedCount > 0;
}

bool _androidNativeLibsContainSqlite3() {
  const nativeLibDirectories = [
    'build/app/intermediates/merged_native_libs/release/mergeReleaseNativeLibs/out/lib',
    'build/app/intermediates/stripped_native_libs/release/stripReleaseDebugSymbols/out/lib',
  ];

  for (final directoryPath in nativeLibDirectories) {
    final directory = Directory(directoryPath);
    if (!directory.existsSync()) {
      continue;
    }

    final hasSqlite3 = directory
        .listSync(recursive: true)
        .whereType<File>()
        .any((file) => file.uri.pathSegments.last == 'libsqlite3.so');
    if (hasSqlite3) {
      return true;
    }
  }

  return false;
}

void _resetAndroidNativeAssetOutputs() {
  // Flutter stores regenerated Android native-asset manifests under the app
  // intermediates tree, not under the top-level build/flutter_assets folder.
  // Clean those locations so mixed desktop -> Android builds never reuse a
  // stale host manifest or merged asset bundle.
  for (final path in [
    'build/flutter_assets',
    'build/app/intermediates/flutter',
    'build/app/intermediates/assets',
    'build/app/intermediates/merged_native_libs',
    'build/app/intermediates/stripped_native_libs',
  ]) {
    _deleteDirectoryIfExists(path);
  }
}

bool _copyArtifact(String from, String to, String label) {
  final source = File(from);
  if (!source.existsSync()) {
    _warn('Expected artifact not found: $from');
    return false;
  }

  final destination = File(to);
  try {
    destination.parent.createSync(recursive: true);
    if (destination.existsSync()) {
      destination.deleteSync();
    }
    source.copySync(to);
    _record(label, to);
    return true;
  } catch (e) {
    final fallbackPath = _fallbackArtifactPath(to);
    try {
      source.copySync(fallbackPath);
      _warn(
        'Could not replace $to for $label: $e\n'
        'Copied the new artifact to $fallbackPath instead.',
      );
      _record(label, fallbackPath);
      return true;
    } catch (fallbackError) {
      _warn('Could not copy $label to $to: $e');
      _warn('Could not copy $label to fallback path $fallbackPath: $fallbackError');
      return false;
    }
  }
}

/// Streams stdout/stderr live and returns the exit code.
Future<int> _exec(
  String exe,
  List<String> args, {
  String? cwd,
  bool failOnError = true,
}) async {
  _log('$exe ${args.join(' ')}');
  final proc = await Process.start(
    exe,
    args,
    workingDirectory: cwd ?? Directory.current.path,
    runInShell: Platform.isWindows,
  );
  proc.stdout.transform(systemEncoding.decoder).listen(stdout.write);
  proc.stderr.transform(systemEncoding.decoder).listen(stderr.write);
  final code = await proc.exitCode;
  if (failOnError && code != 0) {
    _err('"$exe ${args.join(' ')}" exited with code $code');
    exit(code);
  }
  return code;
}

Future<void> _cleanFlutterBuild() async {
  _header('Clean Flutter Build');
  await _exec('flutter', ['clean']);
}

Future<void> _prepareFlutterBuild() async {
  await _cleanFlutterBuild();
  _header('Prepare Dependencies');
  await _exec('flutter', ['pub', 'get']);
}

Future<bool> _isCommandAvailable(String command) async {
  final result = await Process.run('command', [
    '-v',
    command,
  ], runInShell: true);
  return result.exitCode == 0;
}

/// Recursively copy a directory tree using pure Dart (no external cp).
void _copyDir(Directory src, Directory dst) {
  dst.createSync(recursive: true);
  for (final entity in src.listSync()) {
    final name = entity.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
    if (entity is Directory) {
      _copyDir(entity, Directory('${dst.path}/$name'));
    } else if (entity is File) {
      entity.copySync('${dst.path}/$name');
    }
  }
}

/// Calculate the total byte-size of a directory tree.
int _dirSize(Directory dir) {
  int total = 0;
  for (final e in dir.listSync(recursive: true)) {
    if (e is File) total += e.lengthSync();
  }
  return total;
}

// ─────────────────────────────────────────────────────────────────────────────
// WINDOWS BUILDS
// ─────────────────────────────────────────────────────────────────────────────

Future<void> _buildWindows(String version) async {
  _header('Windows Build  v$version');

  // 1. flutter build windows
  // Legacy theme files keep arbitrary Material icons (see theme_icons.dart).
  await _exec('flutter', [
    'build',
    'windows',
    '--release',
    '--no-tree-shake-icons',
  ]);
  _ensureDist();

  final releaseDir =
      '${Directory.current.path}\\build\\windows\\x64\\runner\\Release';
  final distAbs = '${Directory.current.path}\\dist';

  String? windowsSignTool;
  if (_windowsCodeSigningConfigured()) {
    windowsSignTool = await _resolveWindowsSignTool();
    if (windowsSignTool == null) {
      _warn(
        'Windows signing is configured, but signtool.exe was not found. '
        'Install the Windows SDK or set UNIKM_WINDOWS_SIGNTOOL.',
      );
    } else {
      await _signWindowsReleaseBundle(windowsSignTool, releaseDir);
    }
  } else {
    _warn(
      'Windows signing is not configured. Set UNIKM_WINDOWS_SIGN_PFX or '
      'UNIKM_WINDOWS_SIGN_THUMBPRINT to sign the portable build and installer.',
    );
  }

  // 2. Portable ZIP (via PowerShell — always available on Win10+)
  final zipPath = '$distAbs\\UniKM_Windows_Portable_v$version.zip';
  _log('Creating portable ZIP…');
  await _exec('powershell', [
    '-NonInteractive',
    '-Command',
    'if (Test-Path "$zipPath") { Remove-Item "$zipPath" }; '
        'Compress-Archive -Path "$releaseDir\\*" -DestinationPath "$zipPath"',
  ]);
  _record('Windows Portable ZIP', 'dist\\UniKM_Windows_Portable_v$version.zip');

  // 3. Inno Setup installer
  const isccDefault = r'C:\Program Files (x86)\Inno Setup 6\ISCC.exe';
  String? isccPath;

  if (File(isccDefault).existsSync()) {
    isccPath = isccDefault;
  } else {
    final result = await Process.run('where', ['ISCC.exe'], runInShell: true);
    if (result.exitCode == 0) {
      isccPath = (result.stdout as String).trim().split('\n').first.trim();
    }
  }

  if (isccPath != null) {
    _log('Inno Setup found at $isccPath');
    await _exec(isccPath, ['installer.iss']);
    if (windowsSignTool != null) {
      await _signWindowsFile(
        windowsSignTool,
        'dist\\UniKM-Setup.exe',
        label: 'UniKM-Setup.exe',
      );
    }
    _record('Windows Installer (Inno Setup)', 'dist\\UniKM-Setup.exe');
  } else {
    _warn(
      'Inno Setup (ISCC.exe) not found — skipping installer.\n'
      '  Install from: https://jrsoftware.org/isinfo.php',
    );
  }

  _warn(
    'Windows installer builds now register a UniKM inbound app rule for both '
    'Private and Public profiles. Portable Release builds can use the Device '
    'Sync dialog\'s Grant Firewall Access action if the Windows Security '
    'prompt was dismissed.',
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// LINUX BUILDS
// ─────────────────────────────────────────────────────────────────────────────

Future<void> _buildLinux(String version) async {
  _header('Linux Build  v$version');

  // 1. flutter build linux
  // Legacy theme files keep arbitrary Material icons (see theme_icons.dart).
  await _exec('flutter', [
    'build',
    'linux',
    '--release',
    '--no-tree-shake-icons',
  ]);
  _ensureDist();

  const bundlePath = 'build/linux/x64/release/bundle';
  // Reject host-specific ISA requirements before producing any packages.
  await _exec('bash', ['tools/check_linux_isa.sh', bundlePath]);
  final bundleDir = Directory(bundlePath);
  final distAbs = '${Directory.current.path}/dist';

  // 2. Portable tar.gz
  final tarPath = '$distAbs/UniKM_Linux_Portable_v$version.tar.gz';
  _log('Creating portable tar.gz…');
  await _exec('tar', ['czf', tarPath, '-C', bundleDir.path, '.']);
  _record(
    'Linux Portable tar.gz',
    'dist/UniKM_Linux_Portable_v$version.tar.gz',
  );

  // 3. .deb (Debian / Ubuntu)
  if (kEnableDeb) {
    await _buildDeb(version, bundleDir, distAbs);
  } else {
    _warn('Skipping .deb package by toggle (kEnableDeb=false).');
  }

  // 4. .pkg.tar.zst (Arch Linux / SteamOS)
  if (kEnableArchPkg) {
    await _buildArchPkg(version, bundleDir, distAbs);
  } else {
    _warn('Skipping .pkg.tar.zst package by toggle (kEnableArchPkg=false).');
  }

  // 5. Flatpak
  if (kEnableFlatpak) {
    await _buildFlatpak(version, bundleDir, distAbs);
  } else {
    _warn('Skipping Flatpak by toggle (kEnableFlatpak=false).');
  }

  // 6. Snap
  if (kEnableSnap) {
    await _buildSnap(version, bundleDir, distAbs);
  } else {
    _warn('Skipping Snap by toggle (kEnableSnap=false).');
  }
}

// ── .deb package ─────────────────────────────────────────────────────────────

Future<void> _buildDeb(
  String version,
  Directory bundleDir,
  String distAbs,
) async {
  _log('Building .deb package (Debian/Ubuntu)…');

  final tmp = Directory('/tmp/unikm_deb_build');
  if (tmp.existsSync()) tmp.deleteSync(recursive: true);

  // /DEBIAN/control
  final debian = Directory('${tmp.path}/DEBIAN')..createSync(recursive: true);

  // /usr/lib/unikm/ — bundle lives here
  final libDir = Directory('${tmp.path}/usr/lib/unikm');
  _copyDir(bundleDir, libDir);

  // /usr/bin/unikm — thin wrapper so `unikm` works from any terminal
  final binDir = Directory('${tmp.path}/usr/bin')..createSync(recursive: true);
  File(
    '${binDir.path}/unikm',
  ).writeAsStringSync('#!/bin/sh\nexec /usr/lib/unikm/unikm "\$@"\n');
  await _exec('chmod', ['+x', '${binDir.path}/unikm']);

  // .desktop entry
  final shareApps = Directory('${tmp.path}/usr/share/applications')
    ..createSync(recursive: true);
  File(
    '${shareApps.path}/unikm.desktop',
  ).writeAsStringSync(_desktopEntry(version));

  // AppStream metadata for software centers like GNOME Software / Discover.
  final metainfoDir = Directory('${tmp.path}/usr/share/metainfo')
    ..createSync(recursive: true);
  File(
    '${metainfoDir.path}/com.abelsniffel.UniKM.appdata.xml',
  ).writeAsStringSync(_appstreamMetadata(version));

  // Installed size in KB (required by dpkg)
  final installedKB = (_dirSize(tmp) / 1024).ceil();

  File(
    '${debian.path}/control',
  ).writeAsStringSync(_debControl(version, installedKB));
  await _exec('chmod', ['755', debian.path]);
  await _exec('chmod', ['644', '${debian.path}/control']);

  final debOut = '$distAbs/UniKM.deb';
  int? code;
  try {
    code = await _exec('dpkg-deb', [
      '--build',
      '--root-owner-group',
      tmp.path,
      debOut,
    ], failOnError: false);
  } on ProcessException {
      code = -1;
  }

  tmp.deleteSync(recursive: true);

  if (code == 0) {
    _record('Linux .deb Package (Debian/Ubuntu)', 'dist/UniKM.deb');
  } else {
    if (File(debOut).existsSync()) {
      File(debOut).deleteSync();
    }
    _warn(
      'dpkg-deb not found or failed — skipping .deb.\n'
      '  Install via: sudo apt install dpkg',
    );
  }
}

String _debControl(String version, int installedKB) =>
    '''
Package: unikm
Version: $version
Section: utils
Priority: optional
Architecture: amd64
Installed-Size: $installedKB
Depends: libgtk-3-0, libglib2.0-0, libstdc++6
Maintainer: AbelSniffel <abelsniffel@users.noreply.github.com>
Description: UniKM (Universal Key Manager)
 UniKM is the universal key manager for game activation keys.
''';

// ── .pkg.tar.zst  (Arch Linux / SteamOS) ────────────────────────────────────
//
// Install on target system with:   sudo pacman -U UniKM_linux_x86_64_vX.Y.Z.pkg.tar.zst
// On SteamOS (Steam Deck):
//   1. Switch to Desktop Mode
//   2. Open Konsole and run the above command (may need `sudo steamos-readonly disable` first)
//   OR simply extract the portable .tar.gz anywhere and run the binary directly.

Future<void> _buildArchPkg(
  String version,
  Directory bundleDir,
  String distAbs,
) async {
  _log('Building .pkg.tar.zst package (Arch Linux / SteamOS)…');

  final tmp = Directory('/tmp/unikm_arch_build');
  if (tmp.existsSync()) tmp.deleteSync(recursive: true);

  // Mirror filesystem layout from / so pacman unpacks correctly
  final libDir = Directory('${tmp.path}/usr/lib/unikm');
  _copyDir(bundleDir, libDir);

  final binDir = Directory('${tmp.path}/usr/bin')..createSync(recursive: true);
  File(
    '${binDir.path}/unikm',
  ).writeAsStringSync('#!/bin/sh\nexec /usr/lib/unikm/unikm "\$@"\n');
  await _exec('chmod', ['+x', '${binDir.path}/unikm']);

  final shareApps = Directory('${tmp.path}/usr/share/applications')
    ..createSync(recursive: true);
  File(
    '${shareApps.path}/unikm.desktop',
  ).writeAsStringSync(_desktopEntry(version));

  final metainfoDir = Directory('${tmp.path}/usr/share/metainfo')
    ..createSync(recursive: true);
  File(
    '${metainfoDir.path}/com.abelsniffel.UniKM.appdata.xml',
  ).writeAsStringSync(_appstreamMetadata(version));

  // .PKGINFO — required metadata file read by pacman
  final epoch = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
  final totalBytes = _dirSize(tmp);
  File(
    '${tmp.path}/.PKGINFO',
  ).writeAsStringSync(_pkgInfo(version, epoch, totalBytes));

  // Pack with zstd.  Try `tar --use-compress-program=zstd` first (most distros),
  // then fall back to piping through `zstd` manually.
  final pkgOut = '$distAbs/UniKM.pkg.tar.zst';
  if (File(pkgOut).existsSync()) File(pkgOut).deleteSync();

  var code = await _exec(
    'tar',
    ['--use-compress-program=zstd', '-cf', pkgOut, '.'],
    cwd: tmp.path,
    failOnError: false,
  );

  if (code != 0) {
    // Fallback: tar to stdout and pipe through zstd
    _log('Trying fallback: tar | zstd…');
    try {
      final tarProc = await Process.start('tar', [
        '-c',
        '.',
      ], workingDirectory: tmp.path);
      final zstdProc = await Process.start('zstd', ['-o', pkgOut]);
      await tarProc.stdout.pipe(zstdProc.stdin);
      await tarProc.exitCode;
      code = await zstdProc.exitCode;
    } on ProcessException catch (_) {
      code = -1;
      _warn('Could not run zstd command. Is zstd installed on your system?');
    }
  }

  tmp.deleteSync(recursive: true);

  if (code == 0) {
    _record('Linux .pkg.tar.zst (Arch/SteamOS)', 'dist/UniKM.pkg.tar.zst');
  } else {
    if (File(pkgOut).existsSync()) {
      File(pkgOut).deleteSync();
    }
    _warn(
      'Could not build .pkg.tar.zst — zstd may not be installed.\n'
      '  Install via: sudo pacman -S zstd  (or equivalent)',
    );
  }
}

Future<void> _buildFlatpak(
  String version,
  Directory bundleDir,
  String distAbs,
) async {
  _log('Building Flatpak package (Linux)...');

  if (!await _isCommandAvailable('flatpak-builder')) {
    _warn(
      'flatpak-builder not found — skipping Flatpak.\n  Install via: sudo apt install flatpak-builder',
    );
    return;
  }

  final tmp = Directory('/tmp/unikm_flatpak_build');
  if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  tmp.createSync(recursive: true);

  final stateDir = Directory('${tmp.path}/state')..createSync(recursive: true);

  final manifest = File('${tmp.path}/com.abelsniffel.UniKM.json');
  manifest.writeAsStringSync(_flatpakManifest(version, bundleDir.path));

  final repoDir = Directory('${tmp.path}/repo');
  final buildDir = Directory('${tmp.path}/build');
  repoDir.createSync(recursive: true);
  buildDir.createSync(recursive: true);

  var code = await _exec('flatpak-builder', [
    '--force-clean',
    '--state-dir=${stateDir.path}',
    '--repo=${repoDir.path}',
    buildDir.path,
    manifest.path,
  ], failOnError: false);

  if (code == 0) {
    final flatpakOut = '$distAbs/UniKM.flatpak';
    if (File(flatpakOut).existsSync()) File(flatpakOut).deleteSync();
    code = await _exec('flatpak', [
      'build-bundle',
      repoDir.path,
      flatpakOut,
      'com.abelsniffel.UniKM',
      version,
    ], failOnError: false);

    if (code == 0) {
      _record('Linux Flatpak', flatpakOut);
    } else {
      if (File(flatpakOut).existsSync()) File(flatpakOut).deleteSync();
      _warn('flatpak build-bundle failed — flatpak not produced.');
    }
  } else {
    _warn('flatpak-builder failed; skipping Flatpak artifact.');
  }

  tmp.deleteSync(recursive: true);
}

String _flatpakManifest(String version, String sourcePath) =>
    '''{
  "app-id": "com.abelsniffel.UniKM",
  "runtime": "org.freedesktop.Platform",
  "runtime-version": "22.08",
  "sdk": "org.freedesktop.Sdk",
  "command": "unikm",
  "finish-args": [
    "--socket=x11",
    "--socket=wayland",
    "--share=network",
    "--device=all"
  ],
  "modules": [
    {
      "name": "unikm",
      "buildsystem": "simple",
      "build-commands": [
        "mkdir -p /app",
        "cp -a $sourcePath/. /app/"
      ],
      "sources": []
    }
  ]
}
''';

Future<void> _buildSnap(
  String version,
  Directory bundleDir,
  String distAbs,
) async {
  _log('Building Snap package (Linux)...');

  if (!await _isCommandAvailable('snapcraft')) {
    _warn(
      'snapcraft not found — skipping Snap.\n  Install via: sudo apt install snapcraft',
    );
    return;
  }

  final tmp = Directory('/tmp/unikm_snap_build');
  if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  tmp.createSync(recursive: true);

  final prime = Directory('${tmp.path}/prime');
  prime.createSync(recursive: true);
  _copyDir(bundleDir, Directory('${prime.path}/usr/lib/unikm'));
  final bin = Directory('${prime.path}/usr/bin')..createSync(recursive: true);
  File(
    '${bin.path}/unikm',
  ).writeAsStringSync('#!/bin/sh\nexec /usr/lib/unikm/unikm "\$@"\n');
  await _exec('chmod', ['+x', '${bin.path}/unikm']);

  final primeMeta = Directory('${prime.path}/meta')
    ..createSync(recursive: true);
  File('${primeMeta.path}/snap.yaml').writeAsStringSync(_snapMetadata(version));

  final snapOut = '$distAbs/UniKM.snap';
  if (File(snapOut).existsSync()) File(snapOut).deleteSync();

  final code = await _exec('snapcraft', [
    'pack',
    prime.path,
    '--output',
    snapOut,
  ], failOnError: false);

  if (code == 0) {
    _record('Linux Snap', snapOut);
  } else {
    if (File(snapOut).existsSync()) File(snapOut).deleteSync();
    _warn('snapcraft pack failed — Snap not produced.');
  }

  tmp.deleteSync(recursive: true);
}

String _snapMetadata(String version) =>
    '''name: unikm
version: '$version'
summary: UniKM
description: |
  UniKM is the universal key manager for game activation keys.
base: core20
confinement: classic
apps:
  unikm:
    command: usr/bin/unikm
parts:
  unikm:
    plugin: dump
    source: .
''';

String _pkgInfo(String version, String epoch, int bytes) =>
    '''
pkgname = unikm
pkgver = $version-1
pkgdesc = Universal Key Manager for managing game activation keys
url = https://github.com/AbelSniffel/UniKM
builddate = $epoch
packager = AbelSniffel
size = $bytes
arch = x86_64
depend = gtk3
depend = glib2
depend = libstdc++
''';

// ── Shared helpers ────────────────────────────────────────────────────────────

String _desktopEntry(String version) =>
    '''[Desktop Entry]
Name=UniKM
Version=$version
Comment=Universal Key Manager for managing game activation keys
Exec=/usr/bin/unikm %U
Icon=unikm
Terminal=false
Type=Application
Categories=Utility;Game;
StartupWMClass=unikm
''';

String _appstreamMetadata(String version) =>
    '''<?xml version="1.0" encoding="UTF-8"?>
<component type="desktop">
  <id>com.abelsniffel.UniKM</id>
  <name>UniKM</name>
  <summary>Universal Key Manager</summary>
  <description>UniKM is the universal key manager for game activation keys.</description>
  <metadata_license>CC0-1.0</metadata_license>
  <project_license>GPL-3.0+</project_license>
  <url type="homepage">https://github.com/AbelSniffel/UniKM</url>
  <launchable type="desktop-id">unikm.desktop</launchable>
  <release>
    <version>$version</version>
    <date>${DateTime.now().toIso8601String()}</date>
  </release>
</component>
''';

// ─────────────────────────────────────────────────────────────────────────────
// ANDROID BUILDS
// ─────────────────────────────────────────────────────────────────────────────

/// The CPU types `flutter build apk --split-per-abi` makes an APK for. The
/// updater finds a phone's APK by these names in the file name.
const _androidApkAbis = ['arm64-v8a', 'armeabi-v7a', 'x86_64'];

Future<int> _buildApk({required bool combined}) => _exec('flutter', [
  'build',
  'apk',
  '--release',
  '--no-tree-shake-icons',
  if (!combined) '--split-per-abi',
], failOnError: false);

void _deleteStaleApks() {
  _deleteFileIfExists('build/app/outputs/flutter-apk/app-release.apk');
  for (final abi in _androidApkAbis) {
    _deleteFileIfExists('build/app/outputs/flutter-apk/app-$abi-release.apk');
  }
}

Future<void> _buildAndroid({required bool combined}) async {
  _header(combined ? 'Android Build (combined APK)' : 'Android Build');
  _ensureDist();

  if (_androidReleaseSigningConfigured()) {
    _ok('Android release signing is configured.');
  } else {
    _warn(
      'Android release signing is not configured. Configure android/key.properties '
      'or the UNIKM_ANDROID_* environment variables to avoid debug-signed APK/AAB artifacts.',
    );
  }

  // Mixed desktop + Android runs can leave stale native-asset intermediates
  // behind, so force Android to regenerate its own sqlite3 bundle.
  _resetAndroidNativeAssetOutputs();
  _deleteDirectoryIfExists(_androidGeneratedJniLibsDir);
  _deleteStaleApks();
  _deleteFileIfExists('build/app/outputs/bundle/release/app-release.aab');

  if (_stageAndroidSqliteJniLibsFromFlutterBuild()) {
    _ok('Staged sqlite3 Android native libraries from previous Flutter build outputs.');
  }

  // APK
  var code = await _buildApk(combined: combined);
  if (code != 0) {
    _warn('Android APK build failed; dist artifact was not refreshed.');
    return;
  }

  if (!_androidNativeAssetsManifestContainsSqlite3()) {
    _warn(
      'Android native-assets manifest did not contain sqlite3 entries after the APK build. '
      'Aborting artifact copy so a broken APK is not published.',
    );
    return;
  }

  _ok('Verified Android native-assets manifest contains sqlite3.');

  if (!_androidNativeLibsContainSqlite3()) {
    _warn(
      'Android build regenerated the sqlite3 native-assets manifest, but the release native-lib merge '
      'still omitted libsqlite3.so. Staging sqlite3 as generated jniLibs and rebuilding once.',
    );

    if (!_stageAndroidSqliteJniLibsFromFlutterBuild()) {
      _warn(
        'Could not locate Android sqlite3 code assets to stage into jniLibs. '
        'Aborting artifact copy so a broken APK is not published.',
      );
      return;
    }

    _resetAndroidNativeAssetOutputs();
    _deleteStaleApks();

    code = await _buildApk(combined: combined);
    if (code != 0) {
      _warn('Android APK rebuild failed after staging sqlite3 jniLibs.');
      return;
    }

    if (!_androidNativeAssetsManifestContainsSqlite3()) {
      _warn(
        'Android native-assets manifest lost sqlite3 entries after rebuilding with generated jniLibs. '
        'Aborting artifact copy so a broken APK is not published.',
      );
      return;
    }
  }

  if (!_androidNativeLibsContainSqlite3()) {
    _warn(
      'Android native libraries still do not contain libsqlite3.so after rebuilding. '
      'Aborting artifact copy so a broken APK is not published.',
    );
    return;
  }

  _ok('Verified Android native libraries include sqlite3.');

  // Leave no APK of the other kind in dist/ to be uploaded by mistake.
  _deleteFileIfExists('dist/UniKM-release.apk');
  for (final abi in _androidApkAbis) {
    _deleteFileIfExists('dist/UniKM-release-$abi.apk');
  }
  if (combined) {
    _copyArtifact(
      'build/app/outputs/flutter-apk/app-release.apk',
      'dist/UniKM-release.apk',
      'Android APK (all CPU types)',
    );
  } else {
    for (final abi in _androidApkAbis) {
      _copyArtifact(
        'build/app/outputs/flutter-apk/app-$abi-release.apk',
        'dist/UniKM-release-$abi.apk',
        'Android APK ($abi)',
      );
    }
  }

  if (kEnableAab) {
    // AppBundle
    code = await _exec('flutter', [
      'build',
      'appbundle',
      '--release',
      '--no-tree-shake-icons',
    ], failOnError: false);
    if (code != 0) {
      _warn('Android AppBundle build failed; dist artifact was not refreshed.');
      return;
    }

    if (!_androidNativeAssetsManifestContainsSqlite3()) {
      _warn(
        'Android native-assets manifest did not contain sqlite3 entries after the AppBundle build. '
        'Aborting artifact copy so a broken AAB is not published.',
      );
      return;
    }

    _ok('Verified Android native-assets manifest contains sqlite3 for the AppBundle.');

    final aabSrc = File('build/app/outputs/bundle/release/app-release.aab');
    if (aabSrc.existsSync()) {
      _copyArtifact(aabSrc.path, 'dist/UniKM-release.aab', 'Android AppBundle');
    }
  } else {
    _warn('Skipping Android AppBundle build by toggle (kEnableAab=false).');
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// SUMMARY
// ─────────────────────────────────────────────────────────────────────────────

void _printSummary() {
  _header('Build Complete — Artifacts');
  if (_artifacts.isEmpty) {
    _warn('No artifacts were recorded.');
    return;
  }

  const labelW = 44;
  const sizeW = 10;

  print(
    '$_bold'
    '${'Artifact'.padRight(labelW)}'
    '${'Size'.padLeft(sizeW)}'
    '  Path'
    '$_r',
  );
  print('─' * 80);

  for (final a in _artifacts) {
    final f = File(a.path);
    final size = f.existsSync() ? _fmtSize(f.lengthSync()) : '???';
    print(
      '$_green${a.label.padRight(labelW)}$_r'
      '${size.padLeft(sizeW)}  '
      '$_dim${a.path}$_r',
    );
  }
  print('');
}

// ─────────────────────────────────────────────────────────────────────────────
// ENTRY POINT
// ─────────────────────────────────────────────────────────────────────────────

Future<void> main(List<String> args) async {
  final version = _readVersion();
  final os = Platform.operatingSystem;

  print(
    '\n$_bold${_cyan}UniKM — Universal Build Script$_r\n'
    '  Version : $version\n'
    '  Host OS : $os\n'
    '  Work dir: ${Directory.current.path}\n',
  );

  if (!File('pubspec.yaml').existsSync()) {
    _err(
      'pubspec.yaml not found.\n'
      'Run this script from the project root:\n'
      '  dart run tools/build.dart',
    );
    exit(1);
  }

  final wantWindows = args.contains('--windows');
  final wantLinux = args.contains('--linux');
  final wantAndroid = args.contains('--android');
  final wantAll = args.isEmpty || args.contains('--all');
  final keepBuild = args.contains('--keep-build');
  final combinedApk = args.contains('--combined');

  if (wantWindows && wantLinux) {
    _err('Cannot use --windows and --linux together. Pick one target.');
    exit(1);
  }

  if (wantWindows && !Platform.isWindows) {
    _err('Cannot target Windows build on $os host.');
    exit(1);
  }

  if (wantLinux && !Platform.isLinux) {
    _err('Cannot target Linux build on $os host.');
    exit(1);
  }

  final knownFlags = {
    '--windows',
    '--linux',
    '--android',
    '--all',
    '--keep-build',
    '--combined',
  };
  final unrecognizedFlags = args.where(
    (arg) => arg.startsWith('-') && !knownFlags.contains(arg),
  );

  if (unrecognizedFlags.isNotEmpty &&
      !wantWindows &&
      !wantLinux &&
      !wantAndroid &&
      !wantAll) {
    _warn('Unrecognized flags, defaulting to all builds: $args');
  }

  if (wantAll || wantWindows) {
    await _prepareFlutterBuild();
    if (Platform.isWindows) {
      await _buildWindows(version);
    }
  }

  if (wantAll || wantLinux) {
    if (!wantAll && !wantWindows) {
      await _prepareFlutterBuild();
    }
    if (Platform.isLinux) {
      await _buildLinux(version);
    } else if (wantLinux) {
      _warn('Cannot build Linux artifacts on $os host.');
    }
  }

  if (wantAll || wantAndroid) {
    await _prepareFlutterBuild();
    await _buildAndroid(combined: combinedApk);
  }

  _printSummary();

  if (keepBuild) {
    _log('Keeping build directory by request (--keep-build).');
  } else if (kDeleteBuildFolder) {
    _cleanupBuildDirectory();
  } else {
    _log('Keeping build directory by config (kDeleteBuildFolder=false).');
  }
}

/// Remove temporary build output once all artifacts are prepared.
void _cleanupBuildDirectory() {
  final buildDir = Directory('build');
  if (!buildDir.existsSync()) {
    _log('No build directory to clean.');
    return;
  }

  try {
    buildDir.deleteSync(recursive: true);
    _ok('Deleted build directory after successful build.');
  } catch (e) {
    _warn('Could not delete build directory: $e');
  }
}
