@TestOn('vm')
library;

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:test/test.dart';

import '../generated/todos.dart';

void main() {
  late TodoDb db;

  setUp(() {
    db = TodoDb(NativeDatabase.memory());
  });

  tearDown(() => db.close());

  Future<TodoEntry> insertAndRead() async {
    final id = await db
        .into(db.todosTable)
        .insert(
          TodosTableCompanion.insert(
            title: const Value('title'),
            content: 'content',
          ),
        );

    return await (db.select(
      db.todosTable,
    )..where((t) => t.id.equalsValue(RowId(id)))).getSingle();
  }

  test('replaceOptimistic writes when the row is unchanged', () async {
    final row = await insertAndRead();

    final replaced = await db
        .update(db.todosTable)
        .replaceOptimistic(row, row.copyWith(content: 'updated'));

    expect(replaced, isTrue);
    final stored = await db.select(db.todosTable).getSingle();
    expect(stored.content, 'updated');
  });

  test('replaceOptimistic detects a concurrent modification', () async {
    // Two users read the same row.
    final readByFirstUser = await insertAndRead();
    final readBySecondUser = await db.select(db.todosTable).getSingle();

    // The first user commits their change.
    final firstWrite = await db
        .update(db.todosTable)
        .replaceOptimistic(
          readByFirstUser,
          readByFirstUser.copyWith(content: 'written by first user'),
        );
    expect(firstWrite, isTrue);

    // The second user now tries to commit a change based on the stale row.
    // This must not silently overwrite the first user's change.
    final secondWrite = await db
        .update(db.todosTable)
        .replaceOptimistic(
          readBySecondUser,
          readBySecondUser.copyWith(content: 'written by second user'),
        );
    expect(secondWrite, isFalse);

    // The first user's change is still intact.
    final stored = await db.select(db.todosTable).getSingle();
    expect(stored.content, 'written by first user');
  });

  test('replaceOptimistic detects a concurrent delete', () async {
    final row = await insertAndRead();

    await db.todosTable.deleteOne(row);

    final replaced = await db
        .update(db.todosTable)
        .replaceOptimistic(row, row.copyWith(content: 'updated'));
    expect(replaced, isFalse);
  });

  test('replaceOptimistic considers null values equal', () async {
    final row = await insertAndRead();
    expect(row.targetDate, isNull);
    expect(row.category, isNull);

    // A row with null fields read before should still match when no
    // concurrent modification happened.
    final replaced = await db
        .update(db.todosTable)
        .replaceOptimistic(row, row.copyWith(title: const Value('new title')));
    expect(replaced, isTrue);
  });

  test('replaceOptimistic with a companion only checks set fields', () async {
    final row = await insertAndRead();

    // Change a field that is not part of the optimistic check.
    await (db.update(db.todosTable)..where((t) => t.id.equalsValue(row.id)))
        .write(const TodosTableCompanion(title: Value('changed')));

    // The companion only checks `content`, which is unchanged, so the write
    // succeeds.
    final replaced = await db
        .update(db.todosTable)
        .replaceOptimistic(
          TodosTableCompanion(id: Value(row.id), content: Value(row.content)),
          row.copyWith(content: 'updated'),
        );
    expect(replaced, isTrue);
  });
}
