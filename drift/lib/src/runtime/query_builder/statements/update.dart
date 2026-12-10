part of '../query_builder.dart';

/// Represents an `UPDATE` statement in sql.
class UpdateStatement<T extends Table, D> extends Query<T, D>
    with SingleTableQueryMixin<T, D> {
  /// Used internally by drift, construct an update statement
  UpdateStatement(super.database, TableInfo<T, D> super.table);

  late Map<String, Expression> _updatedFields;

  @override
  void writeStartPart(GenerationContext ctx) {
    // TODO support the OR (ROLLBACK / ABORT / REPLACE / FAIL / IGNORE...) thing

    ctx.buffer.write('UPDATE ${table.tableWithAlias} SET ');

    writeInsertable(ctx, _updatedFields);
  }

  Future<int> _performQuery() async {
    final ctx = constructQuery();
    final rows = await database.withCurrentExecutor((e) async {
      return await e.runUpdate(ctx.sql, ctx.boundVariables);
    });

    if (rows > 0) {
      database.notifyUpdates({
        TableUpdate.onTable(_sourceTable, kind: UpdateKind.update),
      });
    }

    return rows;
  }

  /// Writes all non-null fields from [entity] into the columns of all rows
  /// that match the [where] clause. Warning: That also means that, when you're
  /// not setting a where clause explicitly, this method will update all rows in
  /// the [table].
  ///
  /// The fields that are null on the [entity] object will not be changed by
  /// this operation, they will be ignored.
  ///
  /// When [dontExecute] is true (defaults to false), the query will __NOT__ be
  /// run, but all the validations are still in place. This is mainly used
  /// internally by drift.
  ///
  /// Returns the amount of rows that have been affected by this operation.
  ///
  /// See also: [replace], which does not require [where] statements and
  /// supports setting fields back to null.
  Future<int> write(
    Insertable<D> entity, {
    @Deprecated('Only used internally') bool dontExecute = false,
  }) async {
    if (!_prepareWrite(entity)) {
      // nothing to update, we're done
      return 0;
    }

    if (dontExecute) return -1;
    return await _performQuery();
  }

  bool _prepareWrite(Insertable<D> entity) {
    _sourceTable.validateIntegrity(entity).throwIfInvalid(entity);
    _updatedFields = entity.toColumns(true);

    return _updatedFields.isNotEmpty;
  }

  /// Applies the updates from [entity] to all rows matching the applied `where`
  /// clause and returns affected rows _after the update_.
  ///
  /// For more details on writing entries, see [write].
  /// Note that this requires sqlite 3.35 or later.
  Future<List<D>> writeReturning(Insertable<D> entity) async {
    writeReturningClause = true;
    if (!_prepareWrite(entity)) {
      return const [];
    }

    final ctx = constructQuery();
    final rows = await database.withCurrentExecutor((e) {
      return e.runSelect(ctx.sql, ctx.boundVariables);
    });

    if (rows.isNotEmpty) {
      database.notifyUpdates({
        TableUpdate.onTable(_sourceTable, kind: UpdateKind.update),
      });
    }

    return rows.mapAsyncAndAwait(table.map);
  }

  /// Replaces the old version of [entity] that is stored in the database with
  /// the fields of the [entity] provided here. This implicitly applies a
  /// [where] clause to rows with the same primary key as [entity], so that only
  /// the row representing outdated data will be replaced.
  ///
  /// If [entity] has absent values (set to null on the [DataClass] or
  /// explicitly to absent on the [UpdateCompanion]), and a default value for
  /// the field exists, that default value will be used. Otherwise, the field
  /// will be reset to null. This behavior is different to [write], which simply
  /// ignores such fields without changing them in the database.
  ///
  /// When [dontExecute] is true (defaults to false), the query will __NOT__ be
  /// run, but all the validations are still in place. This is mainly used
  /// internally by drift.
  ///
  /// Returns true if a row was affected by this operation.
  ///
  /// See also:
  ///  - [write], which doesn't apply a [where] statement itself and ignores
  ///    null values in the entity.
  ///  - [InsertStatement.insert] with the `orReplace` parameter, which behaves
  ///  similar to this method but creates a new row if none exists.
  Future<bool> replace(
    Insertable<D> entity, {
    @Deprecated('Only used internally') bool dontExecute = false,
  }) async {
    _prepareReplace(entity);

    if (dontExecute) return false;
    final updatedRows = await _performQuery();
    return updatedRows != 0;
  }

  void _prepareReplace(Insertable<D> entity) {
    // We don't turn nulls to absent values here (as opposed to a regular
    // update, where only non-null fields will be written).
    final columns = entity.toColumns(false);
    _sourceTable
        .validateIntegrity(entity, isInserting: true)
        .throwIfInvalid(entity);
    assert(
      whereExpr == null,
      'When using replace on an update statement, you may not use where(...)'
      'as well. The where clause will be determined automatically',
    );

    whereSamePrimaryKey(entity);

    // copying to work around type issues - Map<String, Variable> extends
    // Map<String, Expression> but crashes when adding anything that is not
    // a Variable.
    _updatedFields = columns is Map<String, Variable>
        ? Map<String, Expression>.of(columns)
        : columns;

    final primaryKeys = _sourceTable.$primaryKey.map((c) => c.$name);

    // entityToSql doesn't include absent values, so we might have to apply the
    // default value here
    for (final column in table.$columns) {
      // if a default value exists and no value is set, apply the default
      if (column.defaultValue != null &&
          !_updatedFields.containsKey(column.$name)) {
        _updatedFields[column.$name] = column.defaultValue!;
      }
    }

    // Don't update the primary key
    _updatedFields.removeWhere((key, _) => primaryKeys.contains(key));
  }

  /// Replaces the old version of [entity] like [replace] does, but performs
  /// an optimistic concurrency check to avoid silently overwriting a
  /// concurrent modification: The row is only updated if every column set on
  /// [expected] still holds that value in the database.
  ///
  /// Typically, [expected] is the row as it was read before making changes
  /// and [entity] is the updated row to write. If another writer has
  /// modified or deleted the row in the meantime, the values in the database
  /// no longer match [expected] and this method returns `false` without
  /// writing anything. This makes the conflict apparent to the caller, which
  /// can then re-read the row and merge or retry, instead of silently
  /// overwriting the other writer's change (a "lost update").
  ///
  /// Like [replace], this implicitly applies a [where] clause matching the
  /// primary key of [entity], so you may not add your own [where] clause.
  /// Columns that are absent on [expected] (for instance when it is a
  /// companion with only some fields set) are not part of the concurrency
  /// check.
  ///
  /// Returns `true` if the row was replaced, or `false` if a concurrent
  /// modification was detected.
  Future<bool> replaceOptimistic(
    Insertable<D> expected,
    Insertable<D> entity,
  ) async {
    _prepareReplace(entity);

    // _prepareReplace applied a where clause matching the primary key of
    // [entity]. Additionally require all columns set on [expected] to still
    // hold those values, so that the update only goes through if the row
    // hasn't been changed since it was read.
    final primaryKeys = _sourceTable.$primaryKey.map((c) => c.$name).toSet();
    Expression<bool>? guard;

    expected.toColumns(false).forEach((columnName, value) {
      if (primaryKeys.contains(columnName)) return;

      final column = _sourceTable.columnsByName[columnName];
      if (column == null) return;

      // An `IS` comparison considers two NULL values equal, matching the
      // semantics of comparing data classes in Dart.
      final comparison = column.isExp(value);
      guard = guard == null ? comparison : guard! & comparison;
    });

    final currentGuard = guard;
    if (currentGuard != null) {
      whereExpr = Where(whereExpr!.predicate & currentGuard);
    }

    final updatedRows = await _performQuery();
    return updatedRows != 0;
  }

  /// Write column names and values from the map
  @internal
  void writeInsertable(
    GenerationContext ctx,
    Map<String, Expression> insertable,
  ) {
    var first = true;
    insertable.forEach((columnName, variable) {
      if (!first) {
        ctx.buffer.write(', ');
      } else {
        first = false;
      }

      ctx.buffer
        ..write(ctx.identifier(columnName))
        ..write(' = ');

      variable.writeInto(ctx);
    });
  }
}

@internal
extension InternalUpdateStatement<T extends Table, D> on UpdateStatement<T, D> {
  bool prepareWrite(Insertable<D> entity) => _prepareWrite(entity);

  void prepareReplace(Insertable<D> entity) => _prepareReplace(entity);
}
