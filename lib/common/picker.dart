import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

class Picker {
  Future<PlatformFile?> pickerFile() async {
    if (system.isHarmony) {
      final path = await HarmonyHost.channel.invokeMethod<String>('pickFile');
      return path == null ? null : _HarmonyFile(File(path));
    }
    return FilePicker.pickFile(initialDirectory: await appPath.downloadDirPath);
  }

  Future<Uri?> saveFile(String fileName, Uint8List bytes) async {
    if (system.isHarmony) {
      final temp = await HarmonyHost.directory('temp');
      final staging = await temp.createTemp('export-');
      try {
        final source = File('${staging.path}/data');
        await source.writeAsBytes(bytes, flush: true);
        final uri = await HarmonyHost.channel.invokeMethod<String>('saveFile', [
          fileName,
          source.path,
        ]);
        return uri == null ? null : Uri.parse(uri);
      } finally {
        await staging.delete(recursive: true);
      }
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

  Future<Uri?> saveFileWithPath(String fileName, String localPath) async {
    final localFile = File(localPath);
    if (!await localFile.exists()) {
      await localFile.create(recursive: true);
    }
    final bytes = await localFile.readAsBytes();
    if (system.isHarmony) {
      final result = await saveFile(fileName, bytes);
      await localFile.safeDelete();
      return result;
    }
    final uri = await FilePicker.saveFile(
      fileName: fileName,
      initialDirectory: await appPath.downloadDirPath,
      bytes: bytes,
    );
    await localFile.safeDelete();
    return uri;
  }

  Future<String?> pickerConfigQRCode() async {
    if (system.isHarmony) {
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
  Future<Uint8List> readBytes() {
    return readAsBytes();
  }
}

final picker = Picker();
