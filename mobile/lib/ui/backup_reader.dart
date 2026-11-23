import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../data/mileage_models.dart';

/// Enforce the import limit before buffering a picked document. Native size
/// metadata is only a preflight: unknown or incorrect sizes still hit the
/// streaming limit, and throwing cancels the remaining stream subscription.
Future<Uint8List> readBackupFile(
  PlatformFile file, {
  int maxBytes = maximumBackupBytes,
}) async {
  if (maxBytes < 1 || maxBytes > maximumBackupBytes) {
    throw ArgumentError.value(maxBytes, 'maxBytes');
  }
  final knownLength = file.lengthSync();
  void rejectOversize() => throw const MileageException(
    'This backup is too large to import safely. Choose a backup of 100 MiB or less.',
  );
  if (knownLength != null && knownLength > maxBytes) rejectOversize();
  final builder = BytesBuilder(copy: false);
  var length = 0;
  // Do not call length() for an unknown size: some providers discover it by
  // reading the document. Read it once through the bounded stream instead.
  await for (final chunk in file.readAsByteStream()) {
    if (chunk.length > maxBytes - length) rejectOversize();
    length += chunk.length;
    builder.add(chunk);
  }
  return builder.takeBytes();
}
