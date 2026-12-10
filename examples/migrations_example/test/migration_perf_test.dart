@TestOn('vm')
library;

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:migrations_example/database.dart';
import 'package:test/test.dart';

import 'drift/default/generated/schema.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('migrating 100k rows from v1 to v11', () async {
    final verifier = SchemaVerifier(GeneratedHelper());
    final schema = await verifier.schemaAt(1);
    final raw = schema.rawDatabase;

    raw.execute('BEGIN');
    final stmt = raw.prepare('INSERT INTO users (id) VALUES (?)');
    for (var i = 1; i <= 100000; i++) {
      stmt.execute([i]);
    }
    stmt.close();
    raw.execute('COMMIT');

    final sw = Stopwatch()..start();
    final db = Database(schema.newConnection());
    await verifier.migrateAndValidate(db, 11);
    final elapsed = sw.elapsedMilliseconds;

    final count = await db
        .customSelect('SELECT COUNT(*) AS c FROM users')
        .map((r) => r.read<int>('c'))
        .getSingle();
    expect(count, 100000);

    final status = File('/proc/self/status').readAsStringSync();
    final hwm =
        int.parse(RegExp(r'VmHWM:\s+(\d+) kB').firstMatch(status)!.group(1)!);
    // ignore: avoid_print
    print('migration v1->v11 with 100k rows: ${elapsed}ms, '
        'peak RSS: ${hwm ~/ 1024}MB');
    expect(elapsed, lessThan(6000));
    await db.close();
  }, timeout: const Timeout(Duration(minutes: 2)));
}
