@TestOn('vm')
library;

import 'package:drift/drift.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:migrations_example/database.dart';
import 'package:test/test.dart';

import 'drift/default/generated/schema.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late SchemaVerifier verifier;

  setUpAll(() {
    verifier = SchemaVerifier(GeneratedHelper());
  });

  for (var v = 1; v <= 10; v++) {
    test('data survives upgrade from v$v to v11', () async {
      final schema = await verifier.schemaAt(v);
      final raw = schema.rawDatabase;

      // Seed users (columns depend on the version).
      final hasName = v >= 2;
      final hasNextUser = v >= 5;
      final hasBirthday = v >= 6;
      for (var i = 1; i <= 3; i++) {
        final cols = <String>['id'];
        final vals = <Object?>[i];
        if (hasName) {
          cols.add('name');
          vals.add('user$i');
        }
        if (hasNextUser) {
          cols.add('next_user');
          vals.add(null);
        }
        if (hasBirthday) {
          cols.add('birthday');
          vals.add(978307200000 + i); // millis since epoch
        }
        raw.execute(
          'INSERT INTO users (${cols.join(',')}) VALUES (${List.filled(cols.length, '?').join(',')})',
          vals,
        );
      }
      if (v >= 3) {
        raw.execute(
            "INSERT INTO groups (id, title, deleted, owner) VALUES (1, 'g1', 0, 1)");
        raw.execute(
            "INSERT INTO groups (id, title, deleted, owner) VALUES (2, 'g2', 1, 1)");
      }
      if (v >= 7) {
        raw.execute(
            "INSERT INTO notes (title, content, search_terms) VALUES ('t', 'c', 's')");
      }

      // Migrate to v11.
      final db = Database(schema.newConnection());
      await verifier.migrateAndValidate(db, 11);

      final users =
          await db.customSelect('SELECT * FROM users ORDER BY id').get();
      expect(users, hasLength(3));
      for (var i = 1; i <= 3; i++) {
        final row = users[i - 1];
        expect(row.read<int>('id'), i);
        expect(row.read<String>('name'), hasName ? 'user$i' : anything,
            reason: 'name lost from v$v');
        if (hasName) expect(row.read<String>('name'), 'user$i');
        if (hasBirthday) {
          expect(row.read<int>('birthday'), 978307200000 + i,
              reason: 'birthday lost from v$v');
        }
      }

      if (v >= 3) {
        final groups =
            await db.customSelect('SELECT * FROM "groups" ORDER BY id').get();
        expect(groups, hasLength(2));
        expect(groups[0].read<String>('title'), 'g1');
        expect(groups[1].read<String>('title'), 'g2');
        expect(groups[1].read<bool>('deleted'), isTrue,
            reason: 'deleted flag lost from v$v');
      }
      if (v >= 7) {
        final notes = await db.customSelect('SELECT * FROM notes').get();
        expect(notes, hasLength(1));
      }
      await db.close();
    });
  }
}
