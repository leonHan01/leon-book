export function receiptWriter(journal, workspaceID) {
  const finish = journal.prepare('UPDATE mobile_operations SET response = ? WHERE workspace = ? AND id = ?');
  // Keep the operation ID and fingerprint indefinitely. A client can be offline
  // longer than the receipt window. NULL makes an old retry require manual review.
  const compactReceipts = journal.prepare(`
    UPDATE mobile_operations SET response = NULL
    WHERE workspace = ? AND response IS NOT NULL
      AND rowid < COALESCE((
        SELECT rowid FROM mobile_operations
        WHERE workspace = ? AND response IS NOT NULL
        ORDER BY rowid DESC LIMIT 1 OFFSET 1999
      ), -1)
  `);
  compactReceipts.run(workspaceID, workspaceID);
  return (id, result) => {
    finish.run(JSON.stringify(result), workspaceID, id);
    compactReceipts.run(workspaceID, workspaceID);
  };
}
