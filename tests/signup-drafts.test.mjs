import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import { PGlite } from '@electric-sql/pglite'
import { pgcrypto } from '@electric-sql/pglite/contrib/pgcrypto'

const migration = name => readFileSync(new URL('../supabase/migrations/' + name, import.meta.url), 'utf8')

test('signup draft access in isolated PostgreSQL', async t => {
  const db = new PGlite({ extensions: { pgcrypto } })
  t.after(() => db.close())
  // Simulate only Supabase's identity boundary. No network, real users or cron.
  await db.exec(`
    create role anon;
    create role authenticated;
    create schema extensions;
    create schema auth;
    create table auth.users (
      id uuid primary key, email text, email_confirmed_at timestamptz,
      deleted_at timestamptz, raw_user_meta_data jsonb
    );
    create function auth.uid() returns uuid language sql as $$
      select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
    $$;
  `)
  await db.exec(migration('202610010001_signup_drafts.sql')
    .replace('create extension if not exists pg_cron;', '').split('do $$')[0])
  await db.exec(migration('20261218130028_verified_signup_drafts.sql'))

  const owner = crypto.randomUUID()
  const other = crypto.randomUUID()
  const email = 'owner@example.test'
  const payload = { answers: { topics: ['example'] }, customerDetails: { email } }
  async function request(user, sql, params = []) {
    await db.query("select set_config('request.jwt.claim.sub', $1, false)", [user ?? ''])
    await db.exec(user ? 'set role authenticated' : 'set role anon')
    try {
      return (await db.query(sql, params)).rows[0]?.result
    } finally {
      await db.exec('reset role')
    }
  }
  const begin = () => request(null, 'select begin_signup_draft($1,$2) as result', [email, payload])
  const token = await begin()
  const consume = user => request(user, 'select consume_signup_draft($1) as result', [token])
  await db.query(`insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data)
    values ($1,'other@example.test',null,$3), ($2,$4,null,$3)`,
    [other, owner, { signup_draft_token: token }, email])
  await db.query('update auth.users set email_confirmed_at = now() where id = $1', [other])
  await t.test('anonymous link holder denied', () => assert.rejects(consume(null), { code: '42501' }))
  await t.test('direct table reads denied', async () => {
    for (const user of [null, owner]) {
      await assert.rejects(request(user, 'select payload from signup_drafts'), { code: '42501' })
    }
  })
  await t.test('unverified owner denied', async () => assert.equal(await consume(owner), null))
  await t.test('another verified account denied', async () => assert.equal(await consume(other), null))
  await db.query('update auth.users set email_confirmed_at = now() where id = $1', [owner])
  await t.test('expired link denied', async () => {
    await db.exec("update signup_drafts set expires_at = now() - interval '1 minute'")
    assert.equal(await consume(owner), null)
    await db.exec("update signup_drafts set expires_at = now() + interval '1 minute'")
  })
  await t.test('verified owner receives original payload', async () => assert.deepEqual(await consume(owner), payload))
  await t.test('replay denied', async () => assert.equal(await consume(owner), null))
  await t.test('metadata edits cannot bind a new draft', async () => {
    const second = await begin()
    await db.query('update auth.users set raw_user_meta_data = $1 where id = $2', [{ signup_draft_token: second }, owner])
    assert.equal(await request(owner, 'select consume_signup_draft($1) as result', [second]), null)
  })
})
