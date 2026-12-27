import test from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { receiptWriter } from '../server/receipts.js';

test('repeated short sessions bound receipts without forgetting old IDs or touching another workspace', t => {
  const db = new DatabaseSync(':memory:');
  t.after(() => db.close());
  db.exec(`
    CREATE TABLE mobile_operations(workspace TEXT, id TEXT, fingerprint TEXT, response TEXT, PRIMARY KEY(workspace, id));
    INSERT INTO mobile_operations VALUES('other','1','other','{}');
    WITH RECURSIVE ids(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM ids WHERE n<2001)
    INSERT INTO mobile_operations SELECT 'one',n,'original','{}' FROM ids;
  `);
  const count = db.prepare("SELECT count(*) AS n FROM mobile_operations WHERE workspace='one' AND response IS NOT NULL");
  for (let i = 2002; i <= 2005; i++) {
    const finish = receiptWriter(db, 'one');
    assert.equal(count.get().n, 2000);
    db.prepare("INSERT INTO mobile_operations VALUES('one',?,'new',NULL)").run(String(i));
    finish(String(i), { result: i });
    assert.equal(count.get().n, 2000);
  }
  assert.equal(db.prepare("SELECT response FROM mobile_operations WHERE workspace='other'").get().response, '{}');
  const old = db.prepare("SELECT fingerprint, response FROM mobile_operations WHERE workspace='one' AND id='1'").get();
  assert.equal(old.fingerprint, 'original');
  assert.equal(old.response, null);
});
