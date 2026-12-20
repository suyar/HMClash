part of 'picker.dart';

final class _HarmonyPicker extends Picker {
  _HarmonyPicker() : super._();

  @override
  Future<PlatformFile?> pickerFile() async {
    final path = await HarmonyHost.channel.invokeMethod<String>('pickFile');
    return path == null
        ? null
        : harmonyImport(File(path), await HarmonyHost.directory('temp'));
  }

  @override
  Future<Uri?> saveFile(String fileName, Uint8List bytes) =>
      _export(fileName, (file) => file.writeAsBytes(bytes, flush: true));

  @override
  Future<Uri?> saveFileWithPath(String fileName, String localPath) =>
      _export(fileName, (file) => File(localPath).rename(file.path));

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

  @override
  Future<String?> pickerConfigQRCode() async {
    final code = await HarmonyHost.channel.invokeMethod<String>('scan');
    if (code == null) return null;
    final url = profileUrlFromQrCodes([code]);
    if (url == null) {
      throw MessageException(currentAppLocalizations.pleaseUploadValidQrcode);
    }
    return url;
  }
}

extension HarmonyPickerFiles on Picker {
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
    if (this is! _HarmonyPicker) return null;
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
