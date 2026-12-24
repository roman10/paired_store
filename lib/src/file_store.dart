import 'dart:typed_data';

/// The files a host shares: a folder, memory in tests, or a client's view of
/// its host's store. Paths are relative to the store's root and use `/`.
///
/// Implementations must publish a write atomically: a reader sees either
/// the whole new file or none of it (write a temporary name, then rename).
abstract interface class FileStore {
  /// Names of the files and folders directly inside [folder] (`''` is the
  /// root). Empty when the folder does not exist.
  Future<List<String>> list(String folder);

  /// The file's bytes, or null when it does not exist.
  Future<Uint8List?> read(String path);

  /// Creates or replaces the file, creating its folders.
  Future<void> write(String path, Uint8List bytes);

  /// Removes the file; a missing file is not an error.
  Future<void> delete(String path);
}

/// An error that means the whole store is out of reach (folder gone, host
/// away or access revoked), as opposed to one file failing. A loop over many
/// files stops on it instead of trying every file.
abstract interface class FileStoreGone implements Exception {}

/// What a paired device asks a host to do with a path.
enum FileOperation { list, read, write, delete }

/// Whether the paired device [peerId] may do [operation] at [path], which is
/// already a store path (see [isStorePath]). A device that pairs again gets a
/// new ID.
typedef LanPathRule =
    bool Function(String peerId, FileOperation operation, String path);

/// One segment of a store path: plain names only, none of them hidden.
final storePathSegment = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$');

/// Whether [path] is made of plain names, separated by `/`, so that no store
/// can be led outside its folder.
bool isStorePath(String path, {bool allowRoot = false}) {
  if (path.isEmpty) return allowRoot;
  return path.split('/').every(storePathSegment.hasMatch);
}

/// Throws [ArgumentError] unless [path] is a store path.
void checkStorePath(String path, {bool allowRoot = false}) {
  if (!isStorePath(path, allowRoot: allowRoot)) {
    throw ArgumentError.value(path, 'path', 'Not a store path');
  }
}
