import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// Keeps what's on screen out of screenshots, screen recordings and the
// recent-apps preview, e.g. while a view-once photo is showing.
// Android blocks them (FLAG_SECURE, MainActivity.kt); iOS can't block
// screenshots, so they come out black (ScreenShield in AppDelegate.swift).
const _channel = MethodChannel('synk/screen_shield');

Future<void> setScreenShield(bool on) async {
  try {
    await _channel.invokeMethod<void>('set', on);
  } on MissingPluginException {
    // Tests, web and desktop: nothing to do.
  } catch (error) {
    debugPrint('SYNK: screen shield failed: $error');
  }
}
