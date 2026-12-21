import 'package:native/native.dart' as rust;

abstract interface class WifiSsidHost {
  Future<String?> getSsid();

  Future<rust.WifiSsidPermission> checkPermission();

  Future<rust.WifiSsidPermission> requestPermission();
}
