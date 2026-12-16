import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:path/path.dart' as p;

import 'app_localizations.dart';
import 'exception.dart';
import 'file.dart';
import 'link.dart';
import 'path.dart';
import 'system.dart';

class Picker {
  Picker({bool? isHarmony}) : _isHarmony = isHarmony ?? system.isHarmony;

  final bool _isHarmony;

  static final _importDirectory = RegExp(
    r'^import-[a-fA-F0-9]{8}-(?:[a-fA-F0-9]{4}-){3}[a-fA-F0-9]{12}$',
  );

  PlatformFile harmonyImport(File copy, Directory temp) {
    if (!p.equals(copy.parent.parent.path, temp.path) ||
        !_importDirectory.hasMatch(p.basename(copy.parent.path)) ||
        p.normalize(copy.path) != copy.path) {
      throw const FormatException();
    }
    return _HarmonyFile(copy);
  }

  Future<Uint8List?> harmonyBundleFile() async {
    if (!_isHarmony) return null;
    final path = await HarmonyHost.channel.invokeMethod<String>(
      'pickBundleFile',
    );
    if (path == null) return null;
    return consumeHarmonyBundleCopy(File(path));
  }

  Future<Uint8List> consumeHarmonyBundleCopy(File file) async {
    if (!RegExp(
      r'/import-[a-fA-F0-9-]{36}/applications\.txt$',
    ).hasMatch(file.uri.path)) {
      throw const FormatException();
    }
    try {
      if (await file.length() > 512 * 1024) throw const FormatException();
      return await file.readAsBytes();
    } finally {
      await file.safeDelete();
      await file.parent.safeDelete();
    }
  }

  Future<PlatformFile?> pickerFile() async {
    if (_isHarmony) {
      final path = await HarmonyHost.channel.invokeMethod<String>('pickFile');
      return path == null
          ? null
          : harmonyImport(File(path), await HarmonyHost.directory('temp'));
    }
    return FilePicker.pickFile(initialDirectory: await appPath.downloadDirPath);
  }

  Future<Uri?> saveFile(String fileName, Uint8List bytes) async {
    if (_isHarmony) {
      return _export(fileName, (file) => file.writeAsBytes(bytes, flush: true));
    }
    final uri = await FilePicker.saveFile(
      fileName: fileName,
      initialDirectory: await appPath.downloadDirPath,
      bytes: bytes,
    );
    if (!system.isAndroid && uri != null && uri.scheme == 'file') {
      final file = File(uri.toFilePath());
      await file.safeWriteAsBytes(bytes);
    }
    return uri;
  }

  Future<Uri?> _export(
    String fileName,
    Future<File> Function(File) stage,
  ) async {
    final temp = await HarmonyHost.directory('temp');
    final staging = await temp.createTemp('export-');
    try {
      final source = await stage(File(p.join(staging.path, 'data')));
      final uri = await HarmonyHost.channel.invokeMethod<String>('saveFile', [
        fileName,
        source.path,
      ]);
      return uri == null ? null : Uri.parse(uri);
    } finally {
      await staging.delete(recursive: true);
    }
  }

  Future<Uri?> saveFileWithPath(String fileName, String localPath) async {
    final localFile = File(localPath);
    if (_isHarmony) {
      return _export(fileName, (file) => localFile.rename(file.path));
    }
    if (!await localFile.exists()) {
      await localFile.create(recursive: true);
    }
    final bytes = await localFile.readAsBytes();
    final uri = await FilePicker.saveFile(
      fileName: fileName,
      initialDirectory: await appPath.downloadDirPath,
      bytes: bytes,
    );
    await localFile.safeDelete();
    return uri;
  }

  Future<String?> pickerConfigQRCode() async {
    if (_isHarmony) {
      final code = await HarmonyHost.channel.invokeMethod<String>('scan');
      if (code == null) return null;
      final url = profileUrlFromQrCodes([code]);
      if (url == null) {
        throw MessageException(currentAppLocalizations.pleaseUploadValidQrcode);
      }
      return url;
    }
    final xFile = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (xFile == null) {
      return null;
    }
    // Not through a throwaway MobileScannerController: disposing one clears
    // the platform scan window of a scanner page that is still open.
    final capture = await MobileScannerPlatform.instance.analyzeImage(
      xFile.path,
      formats: const [BarcodeFormat.qrCode],
    );
    final url = profileUrlFromQrCodes(
      capture?.barcodes.map((barcode) => barcode.rawValue) ?? const [],
    );
    if (url == null) {
      throw MessageException(currentAppLocalizations.pleaseUploadValidQrcode);
    }
    return url;
  }
}

final class _HarmonyFile extends PlatformFile {
  _HarmonyFile(this.file);

  final File file;

  @override
  Uri get uri => file.uri;

  @override
  String get name => uri.pathSegments.last;

  @override
  XFile get xFile => XFile(file.path);

  @override
  int? lengthSync() => null;

  @override
  Future<int> length() => file.length();

  @override
  Future<Uint8List> readAsBytes() => file.readAsBytes();

  @override
  Stream<Uint8List> readAsByteStream() => file.openRead().cast<Uint8List>();
}

extension PlatformFileExt on PlatformFile {
  Future<void> releaseImport() async {
    if (this case _HarmonyFile(:final file)) {
      await file.safeDelete();
      await file.parent.safeDelete();
    }
  }

  Future<Uint8List> readBytes() async {
    try {
      return await readAsBytes();
    } finally {
      await releaseImport();
    }
  }
}

final picker = Picker();
