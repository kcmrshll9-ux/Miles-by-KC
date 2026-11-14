import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miles_by_kc/data/mileage_models.dart';
import 'package:miles_by_kc/ui/backup_reader.dart';

final class PickedBackupFake extends PlatformFile {
  PickedBackupFake(this.chunks, {this.knownLength});
  final List<List<int>> chunks;
  final int? knownLength;
  int chunksRead = 0;
  bool streamClosed = false;
  bool streamOpened = false;

  @override
  String get name => 'test-backup.json';
  @override
  Uri get uri => Uri.file(name);
  @override
  XFile get xFile => throw UnimplementedError();
  @override
  int? lengthSync() => knownLength;
  @override
  Future<int?> length() async => throw StateError('Do not buffer to find size');
  @override
  Future<Uint8List> readAsBytes() async =>
      throw StateError('Do not buffer the whole file');
  @override
  Stream<Uint8List> readAsByteStream() async* {
    streamOpened = true;
    try {
      for (final chunk in chunks) {
        chunksRead++;
        yield Uint8List.fromList(chunk);
      }
    } finally {
      streamClosed = true;
    }
  }
}

void main() {
  test(
    'known oversized backup is rejected before opening its stream',
    () async {
      final file = PickedBackupFake([
        [1],
      ], knownLength: maximumBackupBytes + 1);
      await expectLater(readBackupFile(file), throwsA(isA<MileageException>()));
      expect(file.streamOpened, isFalse);
      expect(file.chunksRead, 0);
    },
  );

  test(
    'unknown size is capped while streaming and the unread tail is canceled',
    () async {
      final file = PickedBackupFake([
        [1, 2, 3],
        [4, 5, 6],
        [7, 8, 9],
        [10],
      ]);
      await expectLater(
        readBackupFile(file, maxBytes: 8),
        throwsA(isA<MileageException>()),
      );
      expect(file.chunksRead, 3);
      expect(file.streamClosed, isTrue);
    },
  );

  test('underreported size cannot bypass the streaming cap', () async {
    final file = PickedBackupFake([
      [1, 2],
      [3, 4, 5],
      [6],
    ], knownLength: 1);
    await expectLater(
      readBackupFile(file, maxBytes: 4),
      throwsA(isA<MileageException>()),
    );
    expect(file.chunksRead, 2);
    expect(file.streamClosed, isTrue);
  });

  test(
    'document exactly at the size limit is returned without modification',
    () async {
      final file = PickedBackupFake([
        [123, 34],
        [97, 34, 58, 49],
        [125],
      ], knownLength: 7);
      final bytes = await readBackupFile(file, maxBytes: 7);
      expect(bytes, [123, 34, 97, 34, 58, 49, 125]);
      expect(file.streamClosed, isTrue);
    },
  );
}
