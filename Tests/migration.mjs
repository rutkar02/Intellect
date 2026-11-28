// Run with PGLITE_MODULE pointing to @electric-sql/pglite/dist/index.js in a temporary npm install.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';

const modulePath = process.env.PGLITE_MODULE;
const { PGlite } = await import(modulePath ? pathToFileURL(modulePath) : '@electric-sql/pglite');
const db = new PGlite();
const alice = '00000000-0000-0000-0000-000000000001';
const bob = '00000000-0000-0000-0000-000000000002';
const migration = await readFile(new URL('../supabase/migrations/202611280001_intellect.sql', import.meta.url), 'utf8');

try {
  await db.exec(`
    create role anon;
    create role authenticated;
    create schema auth;
    create table auth.users (id uuid primary key);
    insert into auth.users values ('${alice}'), ('${bob}');
    create function auth.uid() returns uuid language sql stable as
      $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
    grant usage on schema auth to anon, authenticated;
  `);
  await db.exec(migration);
  await db.exec(migration);
  async function login(role, id = '') {
    await db.exec('reset role');
    await db.query("select set_config('request.jwt.claim.sub', $1, false)", [id]);
    await db.exec('set role ' + role);
  }
  const read = async () => (await db.query('select record, revision from public.intellect_records order by revision')).rows;
  const push = async (...entries) => db.query('select public.intellect_push($1::jsonb)', [JSON.stringify(entries)]);
  const writer = '00000000-0000-0000-0000-00000000000a';
  const winner = '00000000-0000-0000-0000-00000000000b';
  const key = 'article:example';
  const make = (version, w = writer, deleted = false) => ({
    key, version, writer: w, deleted,
    ...(deleted ? {} : {payload: {article: { title: 'Example' }}})
  });

  await login('anon');
  await assert.rejects(read, /permission denied/);
  await assert.rejects(() => push(make(1)), /permission denied/);
  await login('authenticated');
  await assert.rejects(() => push(make(1)), /Authentication required/);

  await login('authenticated', alice);
  await assert.rejects(() => db.query('delete from public.intellect_records'), /permission denied/);
  await push(make(1));
  const original = await read();
  assert.equal(original.length, 1);
  await push(make(1));
  assert.deepEqual(await read(), original);
  await push(make(1, winner));
  const tie = await read();
  assert.equal(tie[0].record.writer, winner);
  assert.ok(Number(tie[0].revision) > Number(original[0].revision));
  await push(make(1, writer, true));
  const deleted = await read();
  assert.equal(deleted[0].record.deleted, true);
  await push(make(999, winner));
  assert.deepEqual(await read(), deleted);

  await assert.rejects(() => push({ ...make(1), key: 'settings' }, { ...make(1), key: 'invalid' }), /Invalid record/);
  assert.equal((await read()).length, 1, 'failed batches must roll back');
  await login('authenticated', bob);
  assert.deepEqual(await read(), []);
  await push(make(12));
  const bobRows = await read();
  assert.equal(bobRows.length, 1);
  assert.equal(bobRows[0].record.version, 12);
  await login('authenticated', alice);
  assert.deepEqual(await read(), deleted);
  console.log('Migration checks passed (transactions, roles, RLS, retry, conflict, tombstone).');
} finally {
  await db.close();
}
