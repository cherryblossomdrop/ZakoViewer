import 'dart:ffi';
import 'dart:io';

bool _sqliteInitialized = false;

/// Ensures the SQLite native library is loaded once per process.
///
/// `package:sqlite3` 3.x bundles SQLite via Dart native assets hooks, while
/// this idempotent guard also verifies/preloads `sqlite3.dll` (with fallback to
/// `winsqlite3.dll` in System32) when running on Windows.
void ensureSqliteInitialized() {
  if (_sqliteInitialized) return;
  if (Platform.isWindows) {
    try {
      DynamicLibrary.open('sqlite3.dll');
    } on ArgumentError {
      try {
        DynamicLibrary.open('winsqlite3.dll');
      } on ArgumentError {
        // Native assets hook or bundled app binary will resolve symbols lazily.
      }
    }
  }
  _sqliteInitialized = true;
}
