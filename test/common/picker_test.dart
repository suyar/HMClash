import 'dart:io';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:fl_clash/common/picker.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

base class _LocalPlatformFile extends PlatformFile {
  _LocalPlatformFile(this._file);

  final File _file;

  @override
  String get name => _file.uri.pathSegments.last;

  @override
  Uri get uri => _file.uri;

  @override
  XFile get xFile => XFile(_file.path);

  @override
  int? lengthSync() => null;

  @override
  Future<int?> length() => _file.length();

  @override
  Future<Uint8List> readAsBytes() => _file.readAsBytes();

  @override
  Stream<Uint8List> readAsByteStream() =>
      _file.openRead().map(Uint8List.fromList);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Harmony export cleans up after save, cancel and failure', () async {
    final root = await Directory.systemTemp.createTemp('hmclash_export_');
    addTearDown(() => root.delete(recursive: true));
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final export = Picker(isHarmony: true);
    final input = File(p.join(root.path, 'backup.zip'));
    final bytes = Uint8List(1024 * 1024)..last = 42;
    const uri = 'file:///test/backup.zip';
    var saves = 0;
    messenger.setMockMethodCallHandler(HarmonyHost.channel, (call) async {
      if (call.method == 'environment') return {'temp': root.path};
      expect(call.method, 'saveFile');
      final args = call.arguments as List;
      expect(args.first, 'backup.zip');
      final data = File(args.last as String);
      expect(
        p.relative(data.path, from: root.path).replaceAll('\\', '/'),
        matches(r'^export-[a-zA-Z0-9_-]+/data$'),
      );
      expect(await input.exists(), isFalse);
      expect(await data.length(), bytes.length);
      expect((await data.readAsBytes()).last, 42);
      return switch (++saves) {
        1 => uri,
        2 => null,
        _ => throw PlatformException(code: 'write_failed'),
      };
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(HarmonyHost.channel, null),
    );
    Future<Uri?> save() async {
      await input.writeAsBytes(bytes);
      return export.saveFileWithPath('backup.zip', input.path);
    }

    expect(await save(), Uri.parse(uri));
    expect(await root.list().isEmpty, isTrue);
    expect(await save(), isNull);
    expect(await root.list().isEmpty, isTrue);
    await expectLater(save(), throwsA(isA<PlatformException>()));
    expect(saves, 3);
    expect(await root.list().isEmpty, isTrue);
  });

  group('Harmony bundle list copy', () {
    late Directory directory;
    late File copy;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('hmclash_picker_');
      final staging = await Directory(
        p.join(directory.path, 'import-00000000-0000-4000-8000-000000000001'),
      ).create();
      copy = File(p.join(staging.path, 'applications.txt'));
    });

    tearDown(() => directory.delete(recursive: true));

    test('reads the limit and removes its staging directory', () async {
      final bytes = Uint8List(512 * 1024)..last = 42;
      await copy.writeAsBytes(bytes);
      final data = await Picker().consumeHarmonyBundleCopy(copy);
      expect(data.length, bytes.length);
      expect(data.last, 42);
      expect(await copy.parent.exists(), isFalse);
    });

    test('removes an oversized copy without loading it', () async {
      await copy.writeAsBytes(Uint8List(512 * 1024 + 1));
      await expectLater(
        Picker().consumeHarmonyBundleCopy(copy),
        throwsFormatException,
      );
      expect(await copy.parent.exists(), isFalse);
    });

    test('leaves a file outside the staging directory untouched', () async {
      final source = File('${directory.path}/applications.txt');
      await source.writeAsString('com.example.app');
      await expectLater(
        Picker().consumeHarmonyBundleCopy(source),
        throwsFormatException,
      );
      expect(await source.readAsString(), 'com.example.app');
    });

    test('a profile import consumes just its sandbox copy', () async {
      final path = File(p.join(copy.parent.path, 'profile.yaml'));
      final original = File(p.join(directory.path, 'profile.yaml'));
      await original.writeAsString('rules: []');
      await original.copy(path.path);
      final picked = Picker().harmonyImport(path, directory);
      expect(await picked.readBytes(), await original.readAsBytes());
      expect(picked.name, 'profile.yaml');
      expect(await path.parent.exists(), isFalse);
      expect(
        () => Picker().harmonyImport(original, directory),
        throwsFormatException,
      );
      expect(await original.exists(), isTrue);
    });

    test('a missing import still releases its empty directory', () async {
      final path = File(p.join(copy.parent.path, 'gone.yaml'));
      final picked = Picker().harmonyImport(path, directory);
      await expectLater(
        picked.readBytes(),
        throwsA(isA<FileSystemException>()),
      );
      expect(await path.parent.exists(), isFalse);
    });

    test('a backup stays available until the restore finishes', () async {
      final path = File(p.join(copy.parent.path, 'saved.zip'));
      await path.writeAsString('fixture');
      final picked = Picker().harmonyImport(path, directory);
      expect(await File(picked.path!).readAsString(), 'fixture');
      await picked.releaseImport();
      await picked.releaseImport();
      expect(await path.parent.exists(), isFalse);
    });
  });

  group('PlatformFileExt.readBytes', () {
    test('loads bytes from the picked file path', () async {
      final directory = await Directory.systemTemp.createTemp(
        'fl_clash_picker_test_',
      );
      addTearDown(() => directory.delete(recursive: true));

      final file = File('${directory.path}/profile.yaml');
      await file.writeAsString('mixed-port: 7890');

      final platformFile = _LocalPlatformFile(file);

      final bytes = await platformFile.readBytes();

      expect(String.fromCharCodes(bytes), 'mixed-port: 7890');
      expect(await file.exists(), isTrue);
    });
  });
}
