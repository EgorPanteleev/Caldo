import 'dart:io';

import 'package:caldo/db/database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/test_db.dart';

void main() {
  late Directory directory;

  setUpAll(initTestDatabase);
  tearDownAll(() => expect(directory.existsSync(), isFalse));

  test('the suite fixture retires the app and auxiliary databases', () async {
    final path = await databaseFactory.getDatabasesPath();
    directory = Directory(path);
    await AppDatabase.instance.database;
    final auxiliary = await databaseFactory.openDatabase('$path/auxiliary.db');
    await auxiliary.close();

    expect(await File('$path/caldo.db').exists(), isTrue);
    expect(await File('$path/auxiliary.db').exists(), isTrue);
  });
}
