import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:volume_controller/volume_controller.dart';

/// Pure-Dart abstraction for system/window screen brightness and audio volume.
abstract interface class PlatformMediaControlBridge {
  Future<double?> getBrightness();
  Future<bool> setBrightness(double value);
  Future<void> resetBrightness();
  Future<double?> getVolume();
  Future<void> setVolume(double value);
}

/// Creates the active platform's [PlatformMediaControlBridge].
PlatformMediaControlBridge createPlatformMediaControlBridge() {
  if (kIsWeb) {
    return NoopMediaControlBridge();
  }
  if (Platform.isWindows || Platform.isAndroid) {
    return LiveMediaControlBridge();
  }
  return NoopMediaControlBridge();
}

/// Deterministic no-op bridge used in headless unit and widget tests.
class NoopMediaControlBridge implements PlatformMediaControlBridge {
  NoopMediaControlBridge({this.brightnessSupported = true});

  final bool brightnessSupported;

  @override
  Future<double?> getBrightness() async => null;

  @override
  Future<bool> setBrightness(double value) async => brightnessSupported;

  @override
  Future<void> resetBrightness() async {}

  @override
  Future<double?> getVolume() async => null;

  @override
  Future<void> setVolume(double value) async {}
}

/// Live bridge wrapping `screen_brightness` and `volume_controller`.
///
/// Safely catches [MissingPluginException], [PlatformException], and unsupported
/// hardware errors (e.g. desktop external monitors without DDC/CI support).
class LiveMediaControlBridge implements PlatformMediaControlBridge {
  LiveMediaControlBridge({
    ScreenBrightness? brightnessPlugin,
    VolumeController? volumePlugin,
  }) : _brightness = brightnessPlugin,
       _volume = volumePlugin;

  ScreenBrightness? _brightness;
  VolumeController? _volume;

  ScreenBrightness get _brightnessClient =>
      _brightness ??= ScreenBrightness.instance;

  VolumeController get _volumeClient =>
      _volume ??= (VolumeController.instance..showSystemUI = false);

  @override
  Future<double?> getBrightness() async {
    try {
      final value = await _brightnessClient.application;
      if (value >= 0.0) {
        return value.clamp(0.0, 1.0);
      }
    } catch (_) {
      // Fall back to system screen brightness when application brightness throws.
    }
    try {
      final systemValue = await _brightnessClient.system;
      return systemValue.clamp(0.0, 1.0);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> setBrightness(double value) async {
    final clamped = value.clamp(0.0, 1.0);
    try {
      await _brightnessClient.setApplicationScreenBrightness(clamped);
      return true;
    } on MissingPluginException {
      // Unsupported in headless environments.
      return false;
    } on PlatformException {
      // Desktop monitors without DDC/CI or WMI backlight reject brightness writes.
      return false;
    } on UnimplementedError {
      return false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> resetBrightness() async {
    try {
      await _brightnessClient.resetApplicationScreenBrightness();
    } on MissingPluginException {
      // Unsupported in headless environments.
    } on PlatformException {
      // Desktop monitors without DDC/CI may reject brightness reset.
    } catch (_) {}
  }

  @override
  Future<double?> getVolume() async {
    try {
      final value = await _volumeClient.getVolume();
      return value.clamp(0.0, 1.0);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> setVolume(double value) async {
    final clamped = value.clamp(0.0, 1.0);
    try {
      await _volumeClient.setVolume(clamped);
    } on MissingPluginException {
      // Unsupported in headless environments.
    } on PlatformException {
      // Ignore audio session rejection when no output device exists.
    } catch (_) {}
  }
}
