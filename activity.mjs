import {mkdirSync} from 'node:fs'
import {join} from 'node:path'
import {DatabaseSync} from 'node:sqlite'

export const activityOutcomes = ['running', 'ok', 'failed', 'unknown']
const pageSize = 50

export function openActivity(localAppData) {
  const directory = join(localAppData, 'HyperPanel')
  mkdirSync(directory, {recursive:true})
  const db = new DatabaseSync(join(directory, 'activity.sqlite'))
  db.exec(`
    PRAGMA journal_mode = WAL;
    PRAGMA busy_timeout = 1500;
    CREATE TABLE IF NOT EXISTS operations (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      started INTEGER NOT NULL,
      finished INTEGER,
      action TEXT NOT NULL,
      vm TEXT,
      name TEXT,
      outcome TEXT NOT NULL
    ) STRICT;
    CREATE INDEX IF NOT EXISTS operations_vm ON operations(vm, id);
    UPDATE operations SET outcome = 'unknown' WHERE outcome = 'running';
  `)
  const insert = db.prepare(`
    INSERT INTO operations(started, action, vm, name, outcome)
    VALUES (?, ?, ?, ?, 'running')
  `)
  const finish = db.prepare(`
    UPDATE operations SET finished = ?, outcome = ?, vm = COALESCE(?, vm), name = COALESCE(?, name)
    WHERE id = ?
  `)
  const prune = db.prepare(`
    DELETE FROM operations WHERE outcome <> 'running' AND id < (
      SELECT id FROM operations ORDER BY id DESC LIMIT 1 OFFSET 4999
    )
  `)
  return {
    begin: ({action, vm, name}) => insert.run(Date.now(), action, vm ?? null, name ?? null).lastInsertRowid,
    finish(id, outcome, {vm, name} = {}) {
      finish.run(Date.now(), outcome, vm ?? null, name ?? null, id)
      prune.run()
    },
    list({before, vm, outcome}) {
      const filters = []
      const args = []
      if (before) { filters.push('id < ?'); args.push(before) }
      if (vm) { filters.push('vm = ?'); args.push(vm) }
      if (outcome) { filters.push('outcome = ?'); args.push(outcome) }
      const query = 'SELECT * FROM operations ' + (filters.length ? 'WHERE ' + filters.join(' AND ') : '') +
        ' ORDER BY id DESC LIMIT ?'
      const rows = db.prepare(query).all(...args, pageSize + 1)
      const entries = rows.slice(0,pageSize)
      return {entries, next:rows.length > pageSize ? entries.at(-1).id : null}
    }
  }
}
