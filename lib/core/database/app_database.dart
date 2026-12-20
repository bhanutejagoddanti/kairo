import 'package:sqflite/sqflite.dart';

/// SQLite is the single source of truth.
///
/// Conventions:
///  * TEXT UUID primary keys.
///  * All timestamps are INTEGER UTC epoch milliseconds.
///  * Foreign keys are enforced (PRAGMA foreign_keys = ON in onConfigure).
///  * Schema changes go in [_migrations]; index i upgrades version i -> i+1.
class AppDatabase {
  AppDatabase._(this.db);
  final Database db;

  static const fileName = 'kairo.db';

  static Future<AppDatabase> open({String? path, DatabaseFactory? factory}) async {
    final f = factory ?? databaseFactory;
    final p = path ?? '${await f.getDatabasesPath()}/$fileName';
    final db = await f.openDatabase(
      p,
      options: OpenDatabaseOptions(
        version: _migrations.length,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
        onCreate: (db, version) async {
          for (var i = 0; i < version; i++) {
            await _migrations[i](db);
          }
        },
        onUpgrade: (db, from, to) async {
          for (var i = from; i < to; i++) {
            await _migrations[i](db);
          }
        },
      ),
    );
    return AppDatabase._(db);
  }

  Future<void> close() => db.close();

  static final List<Future<void> Function(Database)> _migrations = [
    _v1,
    _v2,
  ];

  static Future<void> _v1(Database db) async {
    final b = db.batch();
    b.execute('''
      CREATE TABLE tasks (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        description TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL DEFAULT 'pending'
          CHECK (status IN ('pending','in_progress','done','cancelled')),
        priority INTEGER NOT NULL DEFAULT 1 CHECK (priority BETWEEN 0 AND 3),
        due_at INTEGER,
        estimated_minutes INTEGER CHECK (estimated_minutes IS NULL OR estimated_minutes > 0),
        actual_minutes INTEGER NOT NULL DEFAULT 0,
        started_at INTEGER,
        category TEXT,
        source TEXT NOT NULL DEFAULT 'manual',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        completed_at INTEGER
      )''');
    b.execute('CREATE INDEX idx_tasks_status_due ON tasks(status, due_at)');
    b.execute('CREATE INDEX idx_tasks_completed ON tasks(completed_at)');

    b.execute('''
      CREATE TABLE subtasks (
        id TEXT PRIMARY KEY,
        task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        title TEXT NOT NULL,
        done INTEGER NOT NULL DEFAULT 0,
        position INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
      )''');
    b.execute('CREATE INDEX idx_subtasks_task ON subtasks(task_id, position)');

    b.execute('''
      CREATE TABLE task_dependencies (
        task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        depends_on_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        PRIMARY KEY (task_id, depends_on_id),
        CHECK (task_id <> depends_on_id)
      )''');
    b.execute('CREATE INDEX idx_deps_on ON task_dependencies(depends_on_id)');

    // Schedule rows are never overwritten: a move marks the old row
    // 'superseded' and inserts a new one, which gives full schedule history.
    b.execute('''
      CREATE TABLE schedules (
        id TEXT PRIMARY KEY,
        task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        start_at INTEGER NOT NULL,
        end_at INTEGER NOT NULL,
        locked INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'active'
          CHECK (status IN ('active','superseded','missed','done')),
        reason TEXT,
        created_at INTEGER NOT NULL,
        CHECK (end_at > start_at)
      )''');
    b.execute('CREATE INDEX idx_sched_task ON schedules(task_id, status)');
    b.execute('CREATE INDEX idx_sched_time ON schedules(status, start_at)');

    b.execute('''
      CREATE TABLE availability (
        id TEXT PRIMARY KEY,
        weekday INTEGER NOT NULL CHECK (weekday BETWEEN 1 AND 7),
        start_minute INTEGER NOT NULL CHECK (start_minute BETWEEN 0 AND 1440),
        end_minute INTEGER NOT NULL CHECK (end_minute BETWEEN 0 AND 1440),
        CHECK (end_minute > start_minute)
      )''');
    b.execute('CREATE INDEX idx_avail_day ON availability(weekday)');

    b.execute('''
      CREATE TABLE conversations (
        id TEXT PRIMARY KEY,
        role TEXT NOT NULL,
        content TEXT NOT NULL,
        meta TEXT,
        created_at INTEGER NOT NULL
      )''');
    b.execute('CREATE INDEX idx_conv_time ON conversations(created_at)');

    b.execute('''
      CREATE TABLE preferences (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )''');

    b.execute('''
      CREATE TABLE reminders (
        id TEXT PRIMARY KEY,
        task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        schedule_id TEXT REFERENCES schedules(id) ON DELETE SET NULL,
        kind TEXT NOT NULL CHECK (kind IN ('deadline','start','overdue')),
        fire_at INTEGER NOT NULL,
        notification_id INTEGER NOT NULL,
        created_at INTEGER NOT NULL
      )''');
    b.execute('CREATE INDEX idx_rem_task ON reminders(task_id)');
    b.execute('CREATE INDEX idx_rem_fire ON reminders(fire_at)');

    b.execute('''
      CREATE TABLE activity_logs (
        id TEXT PRIMARY KEY,
        task_id TEXT,
        action TEXT NOT NULL,
        detail TEXT,
        created_at INTEGER NOT NULL
      )''');
    b.execute('CREATE INDEX idx_act_time ON activity_logs(created_at, action)');
    await b.commit(noResult: true);
  }

  /// v2: default weekly availability (Mon–Fri 9–12, 13–18; Sat 10–13) and
  /// default preferences. Kept as a migration so it is also a working example
  /// of the upgrade path.
  static Future<void> _v2(Database db) async {
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final b = db.batch();
    var n = 0;
    String id() => '00000000-0000-4000-8000-${(n++).toString().padLeft(12, '0')}';
    for (var d = 1; d <= 5; d++) {
      b.insert('availability', {'id': id(), 'weekday': d, 'start_minute': 9 * 60, 'end_minute': 12 * 60});
      b.insert('availability', {'id': id(), 'weekday': d, 'start_minute': 13 * 60, 'end_minute': 18 * 60});
    }
    b.insert('availability', {'id': id(), 'weekday': 6, 'start_minute': 10 * 60, 'end_minute': 13 * 60});
    const defaults = {
      'break_minutes': '10',
      'auto_schedule': '1',
      'reminder_lead_minutes': '15',
      'voice_reply': '1',
      'theme_mode': 'system',
      'ai_model': 'gemini-flash-latest',
      'ai_fallback_models': 'gemini-3.5-flash-lite,gemini-flash-lite-latest',
      'ai_live_model': 'gemini-3.8-live',
      'ai_mode': 'auto',
      'daily_summary_hour': '20',
      'onboarded': '0',
    };
    defaults.forEach((k, v) => b.insert('preferences', {'key': k, 'value': v}, conflictAlgorithm: ConflictAlgorithm.ignore));
    b.insert('activity_logs', {'id': id(), 'action': 'db_created', 'created_at': now});
    await b.commit(noResult: true);
  }
}
